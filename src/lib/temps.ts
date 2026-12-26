/**
 * How temperatures are written: one main scale, and the other one smaller beside it when the person wants both.
 * Data is stored in °C. The iPhone app's `TempStyle` (ios/StormScopeKit/…/Temperature.swift) is the same rule:
 * change both together.
 */
import { defaultUnits, type Units } from './units'

export type TempScale = 'fahrenheit' | 'celsius'

export interface TempStyle {
  main: TempScale
  /** Show the other scale too. */
  both: boolean
}

type Reading = number | null | undefined

export const SCALE_KEY = 'stormscope.tempScale'
export const BOTH_KEY = 'stormscope.tempBoth'

export const scaleOf = (u: Units): TempScale => (u === 'imperial' ? 'fahrenheit' : 'celsius')
export const otherScale = (s: TempScale): TempScale => (s === 'fahrenheit' ? 'celsius' : 'fahrenheit')
export const tempSymbol = (s: TempScale) => (s === 'fahrenheit' ? '°F' : '°C')
/** Pavement sensors report in °F; everything here takes °C. */
export const fToC = (f: number) => ((f - 32) * 5) / 9

/** The scale picked apart from the units, or null while the temperature follows them. */
export function savedScale(): TempScale | null {
  try {
    const scale = localStorage.getItem(SCALE_KEY)
    return scale === 'fahrenheit' || scale === 'celsius' ? scale : null
  } catch {
    return null
  }
}

export function savedTemps(): TempStyle {
  const main = savedScale() ?? scaleOf(defaultUnits())
  try {
    return { main, both: localStorage.getItem(BOTH_KEY) === '1' }
  } catch {
    return { main, both: false }
  }
}

/** The number alone; a value that rounds to zero has no minus sign ("0", never "-0"). */
function digits(c: number, s: TempScale, places = 0): string {
  const text = (s === 'fahrenheit' ? (c * 9) / 5 + 32 : c).toFixed(places)
  return Number(text) === 0 ? text.replace('-', '') : text
}

const bracket = (s: string | null) => (s ? ` (${s})` : '')

export const T = {
  /** "72 °F": the main scale alone (put `second` beside it). */
  big: (c: Reading, t: TempStyle, places = 0) => (c == null ? '—' : `${digits(c, t.main, places)} ${tempSymbol(t.main)}`),

  /** "22 °C": the other scale, or null when only one is wanted or there is no value. */
  second: (c: Reading, t: TempStyle, places = 0) => (!t.both || c == null ? null : `${digits(c, otherScale(t.main), places)} ${tempSymbol(otherScale(t.main))}`),

  /** "72 °F", or "72 °F (22 °C)" with both: for sentences and rows. */
  text: (c: Reading, t: TempStyle, places = 0) => T.big(c, t, places) + bracket(T.second(c, t, places)),

  /** Two temperatures on the other scale, "22° / 12 °C", or null when only one scale is wanted or a value is missing. */
  secondPair: (a: Reading, b: Reading, t: TempStyle, by = ' / ') => {
    if (!t.both || a == null || b == null) return null
    const other = otherScale(t.main)
    const [x, y] = [digits(a, other), digits(b, other)]
    return x === y ? `${x} ${tempSymbol(other)}` : `${x}°${by}${y} ${tempSymbol(other)}`
  },

  /** "54 °F to 60 °F": the main scale alone (put `secondPair` under it); one figure when the two ends read the same. */
  mainRange: (low: number, high: number, t: TempStyle) => {
    const [a, b] = [T.big(low, t), T.big(high, t)]
    return a === b ? a : `${a} to ${b}`
  },

  /** "°F", or "°F and °C". */
  name: (t: TempStyle) => (t.both ? `${tempSymbol(t.main)} and ${tempSymbol(otherScale(t.main))}` : tempSymbol(t.main)),
}
