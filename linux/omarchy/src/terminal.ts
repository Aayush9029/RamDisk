// Drawing on an interactive terminal, matched to Terminal.swift. Piped output never uses it, because scripts read that.

export type Depth = "none" | "palette" | "full"
export type Screen = { depth: Depth; columns: number; rows: number }

export const GOOD = 0x34d058, WARNING = 0xffb020, BAD = 0xff3b50, BLUE = 0x3d8bff
const EMPTY = 0x5b6270

export function detect(env = process.env, out = process.stdout): Screen | null {
  if (!out.isTTY || env.TERM === "dumb") return null
  const depth = env.NO_COLOR ? "none" : ["truecolor", "24bit"].includes(env.COLORTERM ?? "") ? "full" : "palette"
  return { depth, columns: out.columns || 80, rows: out.rows || 24 }
}

export class Terminal {
  constructor(readonly screen: Screen) {}

  /** The drawing width inside the two-space margins. */
  get width() { return Math.min(Math.max(this.screen.columns - 4, 36), 84) }

  paint(text: string, hex: number) {
    const rgb = [hex >> 16 & 255, hex >> 8 & 255, hex & 255]
    if (this.screen.depth === "none") return text
    if (this.screen.depth === "full") return `\x1b[38;2;${rgb.join(";")}m${text}\x1b[39m`
    const [r, g, b] = rgb.map((v) => Math.floor((v * 5 + 127) / 255))
    return `\x1b[38;5;${16 + 36 * r + 6 * g + b}m${text}\x1b[39m`
  }
  bold(text: string) { return this.screen.depth === "none" ? text : `\x1b[1m${text}\x1b[22m` }
  dim(text: string) { return this.screen.depth === "none" ? text : `\x1b[2m${text}\x1b[22m` }

  /** Without color, the empty part uses its own glyph. */
  bar(segments: { bytes: number; color: number }[], capacity: number, width: number) {
    const filled = cells(segments.map((s) => s.bytes), capacity, width)
    const rest = width - filled.reduce((a, b) => a + b, 0)
    return filled.map((n, i) => (n ? this.paint("⣿".repeat(n), segments[i].color) : "")).join("")
      + (this.screen.depth === "none" ? "⣀".repeat(rest) : this.dim(this.paint("⣿".repeat(rest), EMPTY)))
  }
}

/** Each part that is not empty gets at least one cell, and the total never exceeds the width. */
export function cells(parts: number[], capacity: number, width: number): number[] {
  if (capacity <= 0) return parts.map(() => 0)
  const out = parts.map((p) => (p <= 0 ? 0 : Math.max(1, Math.round(Math.min(1, p / capacity) * width))))
  while (out.reduce((a, b) => a + b, 0) > width) out[out.indexOf(Math.max(...out))]--
  return out
}

/** A dot graph from zero to the peak, newest value at the right edge. Each cell holds two values and four levels. */
export function graph(values: number[], width: number, height: number): string[] {
  const recent = values.slice(-width * 2)
  const peak = Math.max(...recent, 1)
  const levels = [
    ...Array(width * 2 - recent.length).fill(0),
    ...recent.map((v) => (v <= 0 ? 0 : Math.max(1, Math.round((v / peak) * height * 4)))),
  ]
  const left = [0, 0x40, 0x44, 0x46, 0x47], right = [0, 0x80, 0xa0, 0xb0, 0xb8]
  return Array.from({ length: height }, (_, row) => {
    const base = (height - 1 - row) * 4
    const level = (i: number) => Math.min(4, Math.max(0, levels[i] - base))
    return Array.from({ length: width }, (_, c) =>
      String.fromCodePoint(0x2800 + left[level(c * 2)] + right[level(c * 2 + 1)])).join("")
  })
}

/** File names can hold escape sequences, which must not reach the terminal. */
export const clean = (text: string) => text.replace(/[\x00-\x1f\x7f-\x9f]/g, "?")

export function fit(text: string, width: number) {
  if (width <= 0) return ""
  const chars = [...text]
  return chars.length > width ? chars.slice(0, width - 1).join("") + "…" : text + " ".repeat(width - chars.length)
}
export const fitRight = (text: string, width: number) => " ".repeat(Math.max(0, width - [...text].length)) + text
