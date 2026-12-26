// The status document that the monitor publishes and `ramdisk status` prints.

import { readFileSync } from "node:fs"
import { homedir } from "node:os"
import { join } from "node:path"
import { configuredSizeGiB, currentBacking, memory, nextBacking, usage, type Config, type Entry, type Usage } from "./core"

function palette(): string[] {
  try {
    const toml = readFileSync(join(homedir(), ".local/state/omarchy/current/theme/colors.toml"), "utf8")
    const colors = Object.fromEntries([...toml.matchAll(/^(\w+)\s*=\s*"(#[0-9a-fA-F]{6})"/gm)].map((m) => [m[1], m[2]]))
    return ["blue", "cyan", "green", "magenta", "orange", "yellow"].map((k) => colors[k]).filter(Boolean)
  } catch {
    return []
  }
}

export function buildStatus(config: Config, entries: Entry[], u: Usage = usage(), backing = currentBacking()) {
  const ours = entries.reduce((s, e) => s + e.bytes, 0)
  const top = entries.filter((e) => e.bytes > 0).slice(0, 5)
  // On the SSD /tmp shares the root filesystem, so report only what is in /tmp.
  const disk = backing === "ram" ? u : { size: 0, used: ours, avail: 0, pct: 0 }
  return {
    ...config,
    backing,
    nextBacking: nextBacking(),
    sizeGiB: configuredSizeGiB(),
    ...disk,
    memory: memory(),
    entries: top.map(({ name, bytes, evictable }) => ({ name, bytes, evictable })),
    otherBytes: Math.max(0, disk.used - top.reduce((s, e) => s + e.bytes, 0)),
    clearable: entries.filter((e) => e.evictable).reduce((s, e) => s + e.bytes, 0),
    palette: palette(),
  }
}
