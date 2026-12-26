// The settings as the CLI names, prints and validates them. No side effects, so the tests can run anywhere.

export type Backing = "ram" | "ssd"

export type Config = {
  autoClear: boolean // evict without asking when the threshold is crossed
  threshold: number // percent full that triggers a warning or auto-clear
  target: number // percent full that eviction brings usage back down to
  minAgeMinutes: number // entries touched more recently than this are never evicted
}

/** Config lives in the user's file; size and backing live in systemd and change through the root helper. */
export type Settings = Config & { sizeGiB: number | null; backing: Backing }

export const DEFAULT_CONFIG: Config = { autoClear: false, threshold: 90, target: 70, minAgeMinutes: 10 }

export class UsageError extends Error {}

const between = (value: unknown, min: number, max: number): value is number =>
  Number.isInteger(value) && (value as number) >= min && (value as number) <= max

/** Reads config.json text. A damaged or out-of-range field gets its default, because the monitor deletes files with these values. */
export function parseConfig(text: string): Config {
  let raw: Record<string, unknown> = {}
  try {
    const value = JSON.parse(text)
    if (value && typeof value === "object" && !Array.isArray(value)) raw = value
  } catch {}
  const config = {
    ...raw,
    autoClear: typeof raw.autoClear === "boolean" ? raw.autoClear : DEFAULT_CONFIG.autoClear,
    threshold: between(raw.threshold, 50, 99) ? raw.threshold : DEFAULT_CONFIG.threshold,
    target: between(raw.target, 10, 95) ? raw.target : DEFAULT_CONFIG.target,
    minAgeMinutes: between(raw.minAgeMinutes, 1, 1440) ? raw.minAgeMinutes : DEFAULT_CONFIG.minAgeMinutes,
  }
  if (config.target >= config.threshold) {
    config.target = Math.min(DEFAULT_CONFIG.target, config.threshold - 5)
    config.autoClear = false
  }
  return config
}

function whole(text: string, pattern: RegExp, min: number, max: number, message: string) {
  const n = Number(text.match(pattern)?.[1] ?? NaN)
  if (!between(n, min, max)) throw new UsageError(message)
  return n
}

type Setting = {
  help: string
  text: (s: Settings) => string
  parse: (text: string) => Partial<Settings>
}

export const SETTINGS: Record<string, Setting> = {
  "auto-clear": {
    help: "on or off: clear at the threshold instead of asking",
    text: (s) => (s.autoClear ? "on" : "off"),
    parse: (v) => {
      if (v !== "on" && v !== "off") throw new UsageError("auto-clear is on or off")
      return { autoClear: v === "on" }
    },
  },
  threshold: {
    help: "percent full that warns or auto-clears, 50 to 99",
    text: (s) => `${s.threshold}%`,
    parse: (v) => ({ threshold: whole(v, /^(\d+)%?$/, 50, 99, "threshold must be a whole number from 50 to 99") }),
  },
  target: {
    help: "percent full that a clear stops at, 10 to 95 and below the threshold",
    text: (s) => `${s.target}%`,
    parse: (v) => ({ target: whole(v, /^(\d+)%?$/, 10, 95, "target must be a whole number from 10 to 95") }),
  },
  "min-age": {
    help: "minutes since the last use before an item can be cleared, 1 to 1440",
    text: (s) => `${s.minAgeMinutes}m`,
    parse: (v) => ({ minAgeMinutes: whole(v, /^(\d+)m?$/, 1, 1440, "min-age must be a whole number of minutes from 1 to 1440") }),
  },
  size: {
    help: "RAM disk size in GiB, 1 to 64, applied live",
    text: (s) => (s.sizeGiB === null ? "system default" : `${s.sizeGiB}GB`),
    parse: (v) => ({ sizeGiB: whole(v, /^(\d+)(?:g|gb|gib)?$/i, 1, 64, "size must be a whole number of GiB from 1 to 64") }),
  },
  backing: {
    help: "ram or ssd: where /tmp lives from the next boot",
    text: (s) => s.backing,
    parse: (v) => {
      if (v !== "ram" && v !== "ssd") throw new UsageError("backing is ram or ssd")
      return { backing: v }
    },
  },
}

export function setting(key: string | undefined): Setting {
  if (key === undefined || !Object.hasOwn(SETTINGS, key)) {
    throw new UsageError(`the settings are ${Object.keys(SETTINGS).join(", ")}`)
  }
  return SETTINGS[key]
}

/** The change that `config set key value` makes, checked against the other settings. */
export function change(current: Settings, key: string | undefined, value: string | undefined): Partial<Settings> {
  const { parse } = setting(key)
  if (value === undefined) throw new UsageError(`${key} needs a value`)
  const patch = parse(value)
  const next = { ...current, ...patch }
  if (("threshold" in patch || "target" in patch) && next.target >= next.threshold) {
    throw new UsageError(`target (${next.target}%) must stay below threshold (${next.threshold}%)`)
  }
  return patch
}

/** Rejects unknown arguments, so a typing error never runs a command in its default form. */
export function checkArgs(args: string[], flags: string[] = [], values = 0) {
  const options = args.filter((a) => a.startsWith("-"))
  if (new Set(options).size !== options.length) throw new UsageError("an option was given twice")
  const unknown = args.find((a) => a.startsWith("-") && !flags.includes(a))
  if (unknown) throw new UsageError(`there is no option ${unknown}`)
  if (args.filter((a) => !a.startsWith("-")).length > values) throw new UsageError("too many arguments")
}
