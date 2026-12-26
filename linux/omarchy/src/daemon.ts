// The /tmp monitor. One long-running process (ramdisk.service) that:
//  - samples free space with statfs(2) every couple of seconds (one syscall; tmpfs emits no
//    event when it fills, and fanotify would need root),
//  - rescans the per-entry breakdown when inotify reports top-level changes in /tmp or usage moved,
//  - warns or auto-clears when usage crosses the threshold, re-arming once it drops back,
//  - publishes everything to $XDG_RUNTIME_DIR/ramdisk/status.json, which the bar widget watches.

import { watch, writeFileSync, mkdirSync } from "node:fs"
import { dirname, basename } from "node:path"
import {
  ROOT, paths, readConfig, usage, scan, human, notify, clearAndReport, currentBacking, type Config, type Entry,
} from "./core"
import { buildStatus } from "./status"

const TICK_MS = 2_000
const SCAN_MIN_INTERVAL_MS = 1_000
const SCAN_MAX_AGE_MS = 30_000
const REARM_MARGIN = 5 // percent below the threshold before warning again

let config: Config = readConfig()
let entries: Entry[] = []
let lastScanAt = 0
let lastScanUsed = -1
let entriesDirty = true
let armed = true
let published = ""

function rescanIfStale(used: number, size: number) {
  const now = Date.now()
  if (now - lastScanAt < SCAN_MIN_INTERVAL_MS) return
  const moved = Math.abs(used - lastScanUsed) > size * 0.005
  if (!entriesDirty && !moved && now - lastScanAt < SCAN_MAX_AGE_MS) return
  entries = scan(config)
  lastScanAt = now
  lastScanUsed = used
  entriesDirty = false
}

function checkThreshold(pct: number) {
  if (pct < config.threshold - REARM_MARGIN) armed = true
  if (pct < config.threshold || !armed) return
  armed = false
  if (config.autoClear) { clearAndReport(config, config.target, "auto"); entriesDirty = true; return }
  const u = usage()
  notify(`/tmp is ${Math.round(pct)}% full`, `${human(u.used)} of ${human(u.size)} used. Clear the least recently used items?`, [
    ["Clear now", [paths.cli, "clear"]],
    ["Always auto-clear", [paths.cli, "set", "auto-clear", "on"]],
  ])
}

function tick() {
  const backing = currentBacking()
  const u = usage()
  rescanIfStale(u.used, u.size)

  if (backing === "ram") checkThreshold(u.pct)

  const status = JSON.stringify(buildStatus(config, entries, u, backing))
  if (status !== published) {
    // Rewritten in place, not renamed over: the bar watches this inode. One small write, so a
    // reader sees the old or the new document; a torn read just fails to parse and waits for the next.
    writeFileSync(paths.status, status + "\n")
    published = status
  }
}

export function runDaemon() {
  mkdirSync(dirname(paths.config), { recursive: true })
  mkdirSync(dirname(paths.status), { recursive: true })
  // Top-level creates and deletes in /tmp mark the breakdown stale.
  watch(ROOT, () => { entriesDirty = true })

  // Settings changed from the bar or the CLI apply at once.
  watch(dirname(paths.config), (_event, file) => {
    if (file !== basename(paths.config)) return
    const prev = config
    config = readConfig()
    entriesDirty = true
    if (config.threshold !== prev.threshold) armed = true
    if (config.autoClear && !prev.autoClear && usage().pct >= config.threshold) clearAndReport(config, config.target, "auto")
    tick()
  })

  // `ramdisk clear` and other one-shot commands ask for an immediate refresh.
  process.on("SIGUSR1", () => { entriesDirty = true; tick() })

  tick()
  setInterval(tick, TICK_MS)
}
