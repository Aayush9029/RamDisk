import { expect, test } from "bun:test"
import { handleKey, overview, type Status } from "../src/dashboard"
import { Terminal, cells, graph } from "../src/terminal"

const GB = 2 ** 30
const status: Status = {
  autoClear: false, threshold: 90, target: 70, minAgeMinutes: 10, backing: "ram", nextBacking: "ram", sizeGiB: 16,
  size: 16 * GB, used: 4 * GB, avail: 12 * GB, pct: 25, memory: { total: 94 * GB, used: 23 * GB },
  entries: [{ name: "build\x1b[2J", bytes: 3 * GB, evictable: true }, { name: "claude-log", bytes: GB / 2, evictable: false }],
  otherBytes: GB / 2, clearable: 3 * GB, palette: [],
}

test.each([20, 44, 60, 80, 200])("every line fits a terminal of %p columns and file names cannot send escapes", (columns) => {
  const t = new Terminal({ depth: "none", columns, rows: 24 })
  const lines = overview(t, status, [0, GB, 4 * GB], true)
  for (const line of lines) expect([...line].length).toBeLessThanOrEqual(t.width + 2)
  expect(lines.join("")).not.toContain("\x1b")
})

test("a small part stays visible and the bar never overflows", () => {
  expect(cells([1, 16 * GB], 16 * GB, 40)).toEqual([1, 39])
  expect(cells([5], 0, 40)).toEqual([0])
  expect(graph([4, 4], 2, 1)).toEqual(["\u2800\u28ff"])
})

test("clearing needs a second key and any other key cancels it", () => {
  expect(handleKey("a", false)).toBeNull()
  expect(handleKey("c", false)).toEqual({ ask: true })
  expect(handleKey("a", true)).toEqual({ run: "clear-all" })
  expect(handleKey("\x1b", true)).toBeNull()
  expect(handleKey("\x03", true)).toBe("quit")
})
