#!/usr/bin/env bun
// ramdisk — control the RAM-backed /tmp. Run `ramdisk help` for the commands.

import { readFileSync, writeFileSync } from "node:fs"
import { homedir } from "node:os"
import { join } from "node:path"
import {
  ROOT, readConfig, writeConfig, clearAndReport, preview, helper, human, scan, usage,
  currentBacking, nextBacking, configuredSizeGiB,
} from "../src/core"
import { runDaemon } from "../src/daemon"
import { SETTINGS, UsageError, change, checkArgs, setting, type Settings } from "../src/settings"
import { buildStatus } from "../src/status"
import { overview, settingsView, watchLive } from "../src/dashboard"
import { GOOD, Terminal, detect } from "../src/terminal"
import manifest from "../manifest.json"

const screen = detect()
const terminal = screen && new Terminal(screen)

const HELP = `ramdisk: control the RAM-backed /tmp.

  ramdisk                               see the disk in a terminal
  ramdisk -w                            the live view, with keys to clear and open
  ramdisk status [--json|--text|-w]     the same screen in a terminal, JSON when piped
  ramdisk config [--json]               show the settings
  ramdisk config get <setting>          print one setting
  ramdisk config set <setting> <value>  change one setting (also: ramdisk set <setting> <value>)
  ramdisk clear [--all] [--dry-run]     remove least recently used items down to the target
                                        (--all: everything unused, --dry-run: only list the items)
  ramdisk path                          print the path of the RAM disk (also: ramdisk tmp)
  ramdisk open                          open /tmp in the file manager
  ramdisk daemon                        the monitor, run by ramdisk.service
  ramdisk version                       print the plugin version
  ramdisk help                          show this list

Settings:
${Object.entries(SETTINGS).map(([key, s]) => `  ${key.padEnd(12)}${s.help}`).join("\n")}

Exit codes: 0 success, 1 failure, 64 incorrect arguments.`

/** Ask the running monitor to publish fresh state now. */
function refresh() {
  try {
    Bun.spawnSync(["systemctl", "--user", "kill", "--signal=USR1", "ramdisk.service"], { stderr: "ignore" })
  } catch {}
}

function readSettings(): Settings {
  return { ...readConfig(), sizeGiB: configuredSizeGiB() || null, backing: nextBacking() }
}

/** Open /tmp in the file manager. Folio's column view always starts at /, so the parent folders
 *  (bin, sys, usr, …) would sit to the left; list view shows only what is inside /tmp. Folio keeps
 *  one view setting for every window, so this switches Folio to list view. */
function openTmp() {
  const handler = Bun.spawnSync(["xdg-mime", "query", "default", "inode/directory"]).stdout.toString().trim()
  if (handler !== "folio.desktop") {
    Bun.spawn(["xdg-open", "/tmp"], { stdout: "ignore", stderr: "ignore" }).unref()
    return
  }
  const conf = join(homedir(), ".config/folio/folio.conf")
  let text = ""
  try { text = readFileSync(conf, "utf8") } catch {}
  const next = /^viewMode=.*$/m.test(text) ? text.replace(/^viewMode=.*$/m, "viewMode=list")
    : /^\[General\]$/m.test(text) ? text.replace(/^\[General\]$/m, "[General]\nviewMode=list")
    : `[General]\nviewMode=list\n${text}`
  if (next !== text) writeFileSync(conf, next)
  Bun.spawn(["folio", "/tmp"], { stdout: "ignore", stderr: "ignore" }).unref()
}

function set(key: string | undefined, value: string | undefined) {
  const patch = change(readSettings(), key, value)
  if (patch.sizeGiB != null) {
    // The helper stores the size before it resizes the mount, so a size that cannot fit must stop here.
    const used = currentBacking() === "ram" ? usage().used : 0
    if (used > patch.sizeGiB * 2 ** 30) throw new Error(`/tmp holds ${human(used)}; clear it first`)
    helper("size", String(patch.sizeGiB))
    refresh()
  } else if (patch.backing) {
    helper("backing", patch.backing)
    refresh()
  } else {
    writeConfig(patch)
  }
  const now = readSettings()
  console.log(`${key} = ${setting(key).text(now)}`)
  if (patch.backing && patch.backing !== currentBacking()) {
    console.log(`/tmp moves to ${patch.backing === "ram" ? "RAM" : "the SSD"} at the next restart.`)
  }
}

function config(args: string[]) {
  const [action, key, value] = args
  switch (action) {
    case "get":
      checkArgs(args, [], 2)
      console.log(setting(key).text(readSettings()))
      break
    case "set":
      checkArgs(args, [], 3)
      set(key, value)
      break
    case undefined:
    case "--json": {
      checkArgs(args, ["--json"])
      const settings = readSettings()
      if (action) console.log(JSON.stringify(settings, null, 2))
      else if (terminal) console.log(settingsView(terminal, settings).join("\n"))
      else for (const [name, s] of Object.entries(SETTINGS)) console.log(name.padEnd(12) + s.text(settings))
      break
    }
    default:
      throw new UsageError("config accepts get or set")
  }
}

/** The live view between two scans: fresh totals, with the items of the last scan. */
function live() {
  if (!terminal) throw new UsageError("the live view needs a terminal")
  let entries: ReturnType<typeof scan> = []
  return watchLive((rescan) => {
    const config = readConfig()
    if (rescan) entries = scan(config)
    return buildStatus(config, entries)
  }, (action) => {
    if (action === "open") {
      openTmp()
      return "Opened /tmp"
    }
    const config = readConfig()
    const { freed } = clearAndReport(config, action === "clear-all" ? 0 : config.target, "manual")
    refresh()
    return freed ? `Freed ${human(freed)}` : "Nothing to clear"
  })
}

function status(args: string[]) {
  checkArgs(args, ["--json", "--text", "-w", "--watch"])
  if (args.length > 1) throw new UsageError("choose one of --json, --text and -w")
  if (args[0] === "-w" || args[0] === "--watch") return live()
  // Measured here and not read from the monitor's file, which stays behind when the monitor stops.
  const config = readConfig()
  const s = buildStatus(config, scan(config))
  if (terminal && !args.length) return console.log(overview(terminal, s).join("\n"))
  if (args[0] !== "--text") {
    console.log(JSON.stringify(s))
    return
  }
  console.log(s.backing === "ram" ? `/tmp  ${human(s.used)} of ${human(s.size)} used (${Math.round(s.pct)}%), in RAM` : `/tmp  ${human(s.used)}, on the SSD`)
  if (s.nextBacking !== s.backing) console.log(`Moves to ${s.nextBacking === "ram" ? "RAM" : "the SSD"} at the next restart`)
  console.log(`Clearable  ${human(s.clearable)}`)
  for (const e of s.entries) console.log(`  ${human(e.bytes).padEnd(8)} ${e.name}`)
  console.log(`Memory  ${human(s.memory.used)} of ${human(s.memory.total)} used`)
}

function clear(args: string[]) {
  checkArgs(args, ["--all", "--dry-run"])
  const config = readConfig()
  const target = args.includes("--all") ? 0 : config.target
  if (args.includes("--dry-run")) {
    const items = preview(config, target)
    for (const e of items) console.log(`${human(e.bytes).padEnd(8)} ${e.name}`)
    console.log(`Would free ${human(items.reduce((s, e) => s + e.bytes, 0))}`)
    return
  }
  console.log(`${terminal ? terminal.paint("✓", GOOD) + " " : ""}Freed ${human(clearAndReport(config, target, "manual").freed)}`)
  refresh()
}

function main([command, ...args]: string[]) {
  if (command === undefined && terminal) return status([])
  if (["-w", "--watch", "--json", "--text"].includes(command)) return status([command, ...args])
  if (command === undefined || ["help", "--help", "-h"].includes(command) || args.some((a) => a === "--help" || a === "-h")) {
    console.log(HELP)
    return
  }
  switch (command) {
    case "version":
    case "--version": checkArgs(args); return console.log(manifest.version)
    case "daemon": checkArgs(args); return runDaemon()
    case "status": return status(args)
    case "config": return config(args)
    case "set": return config(["set", ...args])
    case "clear": return clear(args)
    case "path":
    case "tmp": checkArgs(args); return console.log(ROOT)
    case "open": checkArgs(args); return openTmp()
    case "mount":
    case "eject":
      throw new UsageError("Linux mounts /tmp at boot. Use: ramdisk config set backing ram|ssd")
    default:
      throw new UsageError(`there is no command ${command}. Run: ramdisk help`)
  }
}

// The bar shows stderr as its error text, so an error is one line.
try {
  await main(process.argv.slice(2))
} catch (error) {
  console.error(`ramdisk: ${error instanceof Error ? error.message : error}`)
  process.exit(error instanceof UsageError ? 64 : 1)
}
