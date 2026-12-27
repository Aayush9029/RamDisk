// The styled screens of the CLI, matched to Dashboard.swift.

import { human } from "./core"
import { SETTINGS, type Settings } from "./settings"
import type { buildStatus } from "./status"
import { BAD, BLUE, GOOD, Terminal, WARNING, clean, detect, fit, fitRight, graph } from "./terminal"

export type Status = ReturnType<typeof buildStatus>

const AGENTS: [RegExp, number][] = [
  [/claude/, 0xff8a24], [/codex/, 0x3d8bff], [/antigravity|gemini/, 0x14cfba], [/opencode/, 0x34d058], [/^t3/, 0xff2e93],
]
const COLORS = [0xa862ff, 0x1fd3ee, 0xffd426, 0x14cfba, 0xff2e93, 0x34d058, 0x3d8bff]
const OTHER = 0xa3acbb

/** An item keeps its color while the live view is open, also when the order changes. */
const assigned = new Map<string, number>()
function colorOf(name: string) {
  const agent = AGENTS.find(([pattern]) => pattern.test(name))
  if (agent) return agent[1]
  if (!assigned.has(name)) assigned.set(name, COLORS[assigned.size % COLORS.length])
  return assigned.get(name)!
}

export function percent(part: number, whole: number) {
  if (whole <= 0 || part <= 0) return "0%"
  const value = (part / whole) * 100
  return value < 1 ? "<1%" : `${Math.round(value)}%`
}

export function overview(t: Terminal, s: Status, history: number[] = [], live = false): string[] {
  const { width } = t
  const inRam = s.backing === "ram"
  const lines = ["", `${t.bold("RAM Disk")}  ${t.dim("/tmp")}  ${inRam ? t.paint("● in RAM", GOOD) : t.dim("○ on the SSD")}`, ""]

  const items = s.entries.map((e) => ({ name: clean(e.name), bytes: e.bytes, color: colorOf(e.name), note: e.evictable ? "unused" : "active" }))
  if (s.otherBytes > 0) items.push({ name: "Other", bytes: s.otherBytes, color: OTHER, note: "" })
  const bar = t.bar(items, inRam ? s.size : s.used, width)
  lines.push(bar, bar, bar)

  const used = human(s.used)
  const share = inRam ? ` used, ${percent(s.used, s.size)}` : " used"
  const free = inRam ? `${human(s.avail)} free of ${human(s.size)}` : ""
  lines.push(t.bold(used) + t.dim(share + fitRight(free, width - used.length - share.length)), "")

  const noteWidth = width >= 50 ? 9 : 0
  const nameWidth = width >= 70 ? 26 : 14
  const meter = width - nameWidth - 10 - noteWidth
  const largest = Math.max(...items.map((i) => i.bytes), 1)
  for (const item of items) {
    const filled = Math.max(1, Math.round((item.bytes / largest) * meter))
    lines.push(fit(item.name, nameWidth - 1) + " " + t.paint("━".repeat(filled), item.color) + " ".repeat(meter - filled)
      + fitRight(human(item.bytes), 10) + t.dim(fitRight(noteWidth ? item.note : "", noteWidth)))
  }

  if (history.some((v) => v > 0)) {
    const peak = Math.max(...history.slice(-(width - 13) * 2))
    const labels = [t.bold(fit("Disk use", 13)), t.dim(fit(`peak ${human(peak)}`, 13)), " ".repeat(13)]
    lines.push("", ...graph(history, width - 13, 3).map((row, i) => labels[i] + t.paint(row, BLUE)))
  }

  const load = s.memory.total ? s.memory.used / s.memory.total : 0
  lines.push("", t.bold(fit("Memory", 13))
    + t.bar([{ bytes: s.memory.used, color: load > 0.9 ? BAD : load > 0.75 ? WARNING : GOOD }], s.memory.total, width - 34)
    + t.dim(fitRight(`${human(s.memory.used)} of ${human(s.memory.total)}`, 21)))
  if (s.nextBacking !== s.backing) {
    lines.push("", `${t.paint("!", WARNING)} /tmp moves to ${s.nextBacking === "ram" ? "RAM" : "the SSD"} at the next restart.`)
  }
  if (!live) {
    lines.push("", s.clearable > 0 && inRam && s.pct >= s.target
      ? `${t.paint("→", BLUE)} ${human(s.clearable)} is unused.  ${t.bold("ramdisk clear")}`
      : t.dim("Live view: ramdisk -w"))
  }
  return [...lines, ""].map((l) => (l ? "  " + l : ""))
}

export function settingsView(t: Terminal, settings: Settings): string[] {
  return [
    ...Object.entries(SETTINGS).map(([name, s]) => {
      const value = s.text(settings), off = value === "off"
      return `  ${off ? t.dim("○") : t.paint("●", GOOD)} ${fit(name, 13)}${off ? t.dim(value) : t.bold(value)}`
    }),
    "", "  " + t.dim("Change one: ramdisk config set size 16GB"),
  ]
}

export type Action = "clear" | "clear-all" | "open"
export type KeyResult = { ask: true } | { run: Action } | "quit" | null

/** Clearing deletes files, so it needs a second key. */
export function handleKey(key: string, asking: boolean): KeyResult {
  if (key === "q" || key === "\x03" || key === "\x04") return "quit"
  if (asking) return key === "t" ? { run: "clear" } : key === "a" ? { run: "clear-all" } : null
  return key === "c" ? { ask: true } : key === "o" ? { run: "open" } : null
}

function footer(t: Terminal, s: Status, asking: boolean, message: string) {
  const keys = (items: [string, string][]) => items.map(([k, label]) => `${t.bold(k)} ${t.dim(label)}`).join("   ")
  if (asking) return "Delete unused items  " + keys([["t", `down to ${s.target}% full`], ["a", `all, ${human(s.clearable)}`], ["esc", "cancel"]])
  return message || keys([["c", "clear"], ["o", "open"], ["q", "quit"]])
}

/** Redraws the overview on the alternate screen until the user presses q or Control-C. */
export async function watchLive(load: (rescan: boolean) => Status, run: (action: Action) => string) {
  const input = process.stdin
  const keys: string[] = []
  let left = false
  const leave = () => {
    if (left) return
    left = true
    if (input.isTTY) input.setRawMode(false)
    process.stdout.write("\x1b[?25h\x1b[?1049l")
  }
  process.on("exit", leave)
  for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"] as const) process.on(signal, () => process.exit(0))
  if (input.isTTY) {
    input.setRawMode(true)
    // One key per read. An arrow key or a paste arrives as several bytes and counts as Escape.
    input.on("data", (data: Buffer) => keys.push(data.length === 1 ? data.toString("latin1") : "\x1b"))
  }
  process.stdout.write("\x1b[?1049h\x1b[?25l")

  let status = load(true)
  let history = [status.used]
  let asking = false, message = "", last = ""
  const draw = () => {
    const screen = detect()
    if (!screen) return
    const t = new Terminal(screen)
    const lines = overview(t, status, history, true).slice(0, Math.max(1, screen.rows - 1))
    const frame = [...lines, "  " + footer(t, status, asking, message)].join("\x1b[K\r\n")
    if (frame !== last) process.stdout.write(`\x1b[H${frame}\x1b[K\x1b[J`)
    last = frame
  }
  for (let tick = 1; ; tick++) {
    for (const key of keys.splice(0)) {
      const result = handleKey(key, asking)
      asking = false
      message = ""
      if (result === "quit") process.exit(0)
      if (result && "ask" in result) asking = true
      if (result && "run" in result) {
        message = result.run === "open" ? "Opening /tmp" : "Clearing"
        draw()
        await Bun.sleep(0)
        try { message = run(result.run) } catch (error) { message = `! ${error instanceof Error ? error.message : error}` }
        status = load(true)
      }
    }
    draw()
    await Bun.sleep(100)
    if (tick % 10) continue
    status = load(tick % 50 === 0)
    history = [...history, status.used].slice(-200)
  }
}
