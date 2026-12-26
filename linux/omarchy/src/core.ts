// Shared model for the /tmp RAM disk: config, measurements, eviction.

import { statfsSync, readdirSync, lstatSync, readlinkSync, rmSync, readFileSync, writeFileSync, mkdirSync, renameSync } from "node:fs"
import { dirname, join } from "node:path"
import { homedir } from "node:os"
import { parseConfig, type Backing, type Config } from "./settings"

export type { Backing, Config }

export const ROOT = process.env.RAMDISK_ROOT ?? "/tmp"
const HOME = homedir()
const UID = process.getuid!()

export const paths = {
  config: join(HOME, ".config/ramdisk/config.json"),
  status: join(process.env.XDG_RUNTIME_DIR ?? `/run/user/${UID}`, "ramdisk/status.json"),
  helper: "/usr/local/lib/ramdisk/ramdisk-mount",
  cli: join(HOME, ".local/bin/ramdisk"),
}

// ---- config ---------------------------------------------------------------

export function readConfig(): Config {
  let text = ""
  try { text = readFileSync(paths.config, "utf8") } catch {}
  return parseConfig(text)
}

export function writeConfig(patch: Partial<Config>): Config {
  const next = { ...readConfig(), ...patch }
  writeAtomic(paths.config, JSON.stringify(next, null, 2) + "\n")
  return next
}

export function writeAtomic(path: string, data: string) {
  mkdirSync(dirname(path), { recursive: true })
  const tmp = `${path}.${process.pid}.tmp`
  writeFileSync(tmp, data)
  renameSync(tmp, path)
}

// ---- mount ----------------------------------------------------------------

export type Usage = { size: number; used: number; avail: number; pct: number }

export function usage(): Usage {
  const s = statfsSync(ROOT)
  const size = s.blocks * s.bsize
  const used = size - s.bfree * s.bsize
  return { size, used, avail: s.bavail * s.bsize, pct: size ? Math.round((used / size) * 1000) / 10 : 0 }
}

/** Where /tmp lives now, from the mount table. */
export function currentBacking(): Backing {
  const line = readFileSync("/proc/self/mounts", "utf8").split("\n").find((l) => l.split(" ")[1] === "/tmp")
  return line?.split(" ")[2] === "tmpfs" ? "ram" : "ssd"
}

/** Where /tmp will live after the next boot: tmp.mount masked means on disk. */
export function nextBacking(): Backing {
  try {
    return readlinkSync("/etc/systemd/system/tmp.mount") === "/dev/null" ? "ssd" : "ram"
  } catch {
    return "ram"
  }
}

export function memory() {
  const info: Record<string, number> = {}
  for (const line of readFileSync("/proc/meminfo", "utf8").split("\n")) {
    const m = line.match(/^(\w+):\s+(\d+)/)
    if (m) info[m[1]] = Number(m[2]) * 1024
  }
  return { total: info.MemTotal ?? 0, used: (info.MemTotal ?? 0) - (info.MemAvailable ?? 0) }
}

// ---- entries ----------------------------------------------------------------

// Sockets, locks and live session state: never evicted, never counted as clearable.
const PROTECTED = [
  /^\.(X11|ICE|XIM|font|Test)-unix$/, /^\.X\d+-lock$/, /^tmux-\d+$/, /^systemd-private-/, /^ssh-/,
  /^\.mount_/, /^claude-\d+$/, /^snap-private-tmp$/, /^pulse-/, /^dbus-/, /^\.org\.chromium\./, /^hsperfdata_/,
]

export type Entry = {
  name: string
  bytes: number
  lastUsed: number // newest file read/write inside the entry, ms since epoch
  evictable: boolean
}

/** Top-level entries any of our processes hold open (fd or cwd). */
function entriesInUse(): Set<string> {
  const used = new Set<string>()
  const prefix = ROOT + "/"
  for (const pid of readdirSync("/proc")) {
    if (!/^\d+$/.test(pid)) continue
    const targets: string[] = []
    try { targets.push(readlinkSync(`/proc/${pid}/cwd`)) } catch {}
    try {
      for (const fd of readdirSync(`/proc/${pid}/fd`)) {
        try { targets.push(readlinkSync(`/proc/${pid}/fd/${fd}`)) } catch {}
      }
    } catch {}
    for (const t of targets) if (t.startsWith(prefix)) used.add(t.slice(prefix.length).split("/")[0])
  }
  return used
}

/** Allocated bytes and last use of one entry. /tmp is strictatime, so file atimes are real reads;
 *  directory atimes are skipped because walking them bumps it. */
function measure(path: string) {
  let bytes = 0
  let lastUsed = 0
  let budget = 200_000
  const stack = [path]
  while (stack.length && budget-- > 0) {
    const p = stack.pop()!
    let st
    try { st = lstatSync(p) } catch { continue }
    bytes += st.blocks * 512
    lastUsed = Math.max(lastUsed, st.mtimeMs, st.isDirectory() ? 0 : st.atimeMs)
    if (st.isDirectory()) {
      try { for (const child of readdirSync(p)) stack.push(join(p, child)) } catch {}
    }
  }
  return { bytes, lastUsed }
}

/** Our own entries in /tmp, largest first. Other users' entries can't be read or removed. */
export function scan(config: Config): Entry[] {
  const inUse = entriesInUse()
  const minAge = config.minAgeMinutes * 60_000
  const now = Date.now()
  const entries: Entry[] = []
  for (const name of readdirSync(ROOT)) {
    let st
    try { st = lstatSync(join(ROOT, name)) } catch { continue }
    if (st.uid !== UID) continue
    const isProtected = PROTECTED.some((r) => r.test(name))
    const m = isProtected ? { bytes: 0, lastUsed: st.mtimeMs } : measure(join(ROOT, name))
    entries.push({ name, ...m, evictable: !isProtected && !inUse.has(name) && now - m.lastUsed >= minAge })
  }
  return entries.sort((a, b) => b.bytes - a.bytes)
}

/** Evictable entries, least recently used first. */
function candidates(config: Config) {
  return scan(config).filter((e) => e.evictable).sort((a, b) => a.lastUsed - b.lastUsed)
}

/** Take entries in order until they cover `excess` bytes. An entry that `take` fails on does not count. */
export function takeUntil(entries: Entry[], excess: number, take: (e: Entry) => boolean = () => true): Entry[] {
  const taken: Entry[] = []
  for (const e of entries) {
    if (excess <= 0) break
    if (!take(e)) continue
    taken.push(e)
    excess -= e.bytes
  }
  return taken
}

function excessOver(u: Usage, targetPct: number) {
  return u.used - (u.size * targetPct) / 100
}

/** What `evict` would remove now. */
export function preview(config: Config, targetPct: number): Entry[] {
  const excess = excessOver(usage(), targetPct)
  return excess > 0 ? takeUntil(candidates(config), excess) : []
}

/** Remove the least recently used evictable entries until usage is at or below `targetPct`. */
export function evict(config: Config, targetPct: number) {
  const excess = excessOver(usage(), targetPct)
  const removed = excess <= 0 ? [] : takeUntil(candidates(config), excess, (e) => {
    try {
      rmSync(join(ROOT, e.name), { recursive: true, force: true })
      return true
    } catch {
      return false
    }
  })
  return { removed, freed: removed.reduce((s, e) => s + e.bytes, 0), after: usage() }
}

// ---- helpers ----------------------------------------------------------------

export function human(bytes: number) {
  const units = ["B", "KB", "MB", "GB", "TB"]
  let i = 0
  let v = bytes
  while (v >= 1024 && i < units.length - 1) { v /= 1024; i++ }
  return `${v >= 10 || i === 0 ? Math.round(v) : v.toFixed(1)} ${units[i]}`
}

export function notify(headline: string, body: string, actions: [label: string, argv: string[]][] = []) {
  const argv = ["omarchy-notification-send", "--app-name", "RAM Disk", "-g", "\u{F035B}", headline, body]
  for (const [label, cmd] of actions) argv.push("--action", label, ...cmd)
  // Bun throws when the command does not exist, such as in a shell without the Omarchy tools.
  try { Bun.spawn(argv, { stdout: "ignore", stderr: "ignore" }) } catch {}
}

/** Run the root-owned mount helper (allowed passwordless by /etc/sudoers.d/ramdisk). */
export function helper(...args: string[]) {
  const p = Bun.spawnSync(["sudo", "-n", paths.helper, ...args], { stderr: "pipe" })
  if (p.exitCode !== 0) throw new Error(p.stderr.toString().trim() || `ramdisk-mount ${args.join(" ")} failed`)
}

/** RAM disk size in GiB that the next mount of /tmp gets, from the systemd drop-in. */
export function configuredSizeGiB(): number {
  try {
    const m = readFileSync("/etc/systemd/system/tmp.mount.d/ramdisk.conf", "utf8").match(/size=(\d+)G/)
    return m ? Number(m[1]) : 0
  } catch {
    return 0
  }
}

/** Evict down to `targetPct` and tell the user what happened. */
export function clearAndReport(config: Config, targetPct: number, reason: "auto" | "manual") {
  const before = usage()
  const r = evict(config, targetPct)
  const n = r.removed.length
  if (n) {
    notify(
      `Freed ${human(r.freed)} in /tmp`,
      `${reason === "auto" ? "Auto-cleared" : "Cleared"} the ${n} least recently used item${n === 1 ? "" : "s"}: ${Math.round(before.pct)}% → ${Math.round(r.after.pct)}% full.`,
    )
  } else {
    notify(`Nothing to clear in /tmp`, "Everything left is in use or was touched in the last few minutes.")
  }
  return r
}
