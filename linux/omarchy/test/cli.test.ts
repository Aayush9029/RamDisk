import { expect, test } from "bun:test"
import { takeUntil, type Entry } from "../src/core"
import { DEFAULT_CONFIG, SETTINGS, UsageError, change, checkArgs, parseConfig, type Settings } from "../src/settings"

const settings: Settings = { ...DEFAULT_CONFIG, sizeGiB: 16, backing: "ram" }

test("each printed setting is accepted as input", () => {
  const other: Settings = { autoClear: true, threshold: 85, target: 60, minAgeMinutes: 30, sizeGiB: 24, backing: "ssd" }
  let copy = settings
  for (const [key, s] of Object.entries(SETTINGS)) copy = { ...copy, ...change(copy, key, s.text(other)) }
  expect(copy).toEqual(other)
})

test("the commands of the bar widget stay valid", () => {
  expect(change(settings, "size", "32")).toEqual({ sizeGiB: 32 })
  expect(change(settings, "threshold", "75")).toEqual({ threshold: 75 })
  expect(change(settings, "auto-clear", "on")).toEqual({ autoClear: true })
  expect(change(settings, "backing", "ssd")).toEqual({ backing: "ssd" })
})

test.each([
  ["size", "0"], ["size", "65"], ["size", "8; reboot"], ["size", ""], ["size", "1.5"], ["size", undefined],
  ["threshold", "100"], ["threshold", "70"], ["target", "90"], ["min-age", "0"], ["auto-clear", "yes"],
  ["backing", "disk"], ["toString", "1"], [undefined, undefined],
])("rejects %p = %p", (key, value) => {
  expect(() => change(settings, key, value)).toThrow(UsageError)
})

test("a damaged config file falls back to safe values and keeps other fields", () => {
  const invalid = parseConfig('{"autoClear":true,"threshold":60,"target":70}')
  expect(invalid.autoClear).toBe(false)
  expect(invalid.target).toBeLessThan(invalid.threshold)
  expect(parseConfig("{")).toEqual(DEFAULT_CONFIG)
  expect(parseConfig("[1]")).toEqual(DEFAULT_CONFIG)
  const config = parseConfig('{"autoClear":"yes","threshold":85,"target":-5,"minAgeMinutes":0,"later":1}')
  expect(config).toEqual({ ...DEFAULT_CONFIG, threshold: 85, later: 1 } as never)
})

test("a misspelled option is an error, not a plain clear", () => {
  expect(() => checkArgs(["--all", "--all"], ["--all"])).toThrow(UsageError)
  expect(() => checkArgs(["--dryrun"], ["--all", "--dry-run"])).toThrow(UsageError)
  expect(() => checkArgs(["all"], ["--all", "--dry-run"])).toThrow(UsageError)
  expect(() => checkArgs(["--all"], ["--all", "--dry-run"])).not.toThrow()
})

test("clearing stops at the target and does not count items it cannot remove", () => {
  const entries: Entry[] = ["a", "b", "c", "d"].map((name, i) => ({ name, bytes: 10, lastUsed: i, evictable: true }))
  expect(takeUntil(entries, 15).map((e) => e.name)).toEqual(["a", "b"])
  expect(takeUntil(entries, 15, (e) => e.name !== "a").map((e) => e.name)).toEqual(["b", "c"])
  expect(takeUntil(entries, 0)).toEqual([])
})
