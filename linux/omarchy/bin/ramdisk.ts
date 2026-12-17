#!/usr/bin/env bun
// ramdisk — control the RAM-backed /tmp.
//
//   ramdisk status                     current state as JSON (what the bar shows)
//   ramdisk clear [--all]              remove least recently used items down to the target (--all: everything unused)
//   ramdisk set auto-clear on|off      clear automatically at the threshold instead of asking
//   ramdisk set threshold <percent>    when to warn or auto-clear (50–99)
//   ramdisk set size <GiB>             RAM disk size, applied live (1–64)
//   ramdisk set backing ram|ssd        keep /tmp in RAM or on the SSD (applies at next boot)
//   ramdisk open                       open /tmp in the file manager
//   ramdisk daemon                     the monitor, run by ramdisk.service

import { readFileSync, writeFileSync } from "node:fs"
import { homedir } from "node:os"
import { join } from "node:path"
import { paths, readConfig, writeConfig, clearAndReport, helper } from "../src/core"
import { runDaemon } from "../src/daemon"

function fail(message: string): never {
  console.error(`ramdisk: ${message}`)
  process.exit(1)
}

/** Ask the running monitor to publish fresh state now. */
function refresh() {
  Bun.spawnSync(["systemctl", "--user", "kill", "--signal=USR1", "ramdisk.service"], { stderr: "ignore" })
}

function intArg(value: string | undefined, min: number, max: number, name: string) {
  const n = Number(value)
  if (!Number.isInteger(n) || n < min || n > max) fail(`${name} must be a whole number from ${min} to ${max}`)
  return n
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

const [command, ...args] = process.argv.slice(2)

switch (command) {
  case "daemon":
    runDaemon()
    break

  case "status":
    try {
      process.stdout.write(readFileSync(paths.status, "utf8"))
    } catch {
      fail("the monitor isn't running (systemctl --user start ramdisk.service)")
    }
    break

  case "clear": {
    const config = readConfig()
    clearAndReport(config, args.includes("--all") ? 0 : config.target, "manual")
    refresh()
    break
  }

  case "set": {
    const [key, value] = args
    switch (key) {
      case "auto-clear":
        if (value !== "on" && value !== "off") fail("auto-clear is on or off")
        writeConfig({ autoClear: value === "on" })
        break
      case "threshold":
        writeConfig({ threshold: intArg(value, 50, 99, "threshold") })
        break
      case "size":
        helper("size", String(intArg(value, 1, 64, "size")))
        refresh()
        break
      case "backing":
        if (value !== "ram" && value !== "ssd") fail("backing is ram or ssd")
        helper("backing", value)
        refresh()
        break
      default:
        fail("set auto-clear|threshold|size|backing <value>")
    }
    break
  }

  case "open":
    openTmp()
    break

  default:
    fail("usage: ramdisk status | clear [--all] | set <auto-clear|threshold|size|backing> <value> | open | daemon")
}
