/**
 * What a drive is like, in a few plain words (the iOS app's TripStory): the forecast at up to 120 points of the route
 * becomes a handful of stretches ("Fair", "Rain", "Snow"), and the stretches become one headline. Nothing worse than
 * what is shown is ever folded away: a short stretch only joins a neighbour that is at least as bad.
 */
import { NO_FORECAST, type Condition, type JourneySample, type Severity } from './journey'
import { evaluateHazards, type Hazard, type HazardReport } from './hazardEngine'
import { plainName } from './hazardNames'

/** A part of the drive with one kind of weather. */
export interface TripStretch {
  /** "Fair", "Rain", "Snow and possible ice"… */
  name: string
  condition: Condition
  /** The samples it covers (indices, both included). */
  first: number
  last: number
  /** ms */
  start: number
  end: number
  startDistM: number
  endDistM: number
  /** Short breaks of better weather were folded in. */
  onAndOff: boolean
  /** Other bad weather folded in ("Low visibility"), so it is still named. */
  also: string[]
}
const sev = (s: TripStretch) => s.condition.severity
const dur = (s: TripStretch) => s.end - s.start
/** "Rain, on and off". */
export const stretchTitle = (s: TripStretch) => (s.onAndOff ? `${s.name}, on and off` : s.name)

/** More stretches than this and the short ones are folded in harder. */
const MAX_STRETCHES = 4
const SNOW_CODES = new Set([71, 73, 75, 77, 85, 86])
const lower = (s: string) => s.charAt(0).toLowerCase() + s.slice(1)

/** A condition in one or two plain words. Snow near freezing is classed as possible ice; it is still named as snow. */
export function conditionName(c: Condition, s: JourneySample): string {
  switch (c.code) {
    case 'clear':
      return 'Fair'
    case 'rain':
      return 'Rain'
    case 'heavy-rain':
      return c.severity === 3 ? 'Very heavy rain' : 'Heavy rain'
    case 'snow':
      return 'Snow'
    case 'heavy-snow':
      return 'Heavy snow'
    case 'ice': {
      if (c.label.startsWith('Icy')) return 'Icy road'
      const snowing = (s.snowCm ?? 0) > 0 || (s.weatherCode != null && SNOW_CODES.has(s.weatherCode))
      return snowing ? 'Snow and possible ice' : 'Possible ice'
    }
    case 'fog':
      return c.severity === 2 ? 'Low visibility' : 'Fog'
    case 'wind':
      return c.severity === 2 ? 'Damaging gusts' : 'Strong gusts'
    case 'storm':
      return 'Thunderstorms'
    default:
      return c.label
  }
}

/** @param conditions the condition at each sample (the forecast merged with the road sensors). */
export function stretches(samples: JourneySample[], conditions: Condition[]): TripStretch[] {
  if (!samples.length || samples.length !== conditions.length) return []
  const out: TripStretch[] = []
  samples.forEach((s, i) => {
    const next = samples[i + 1] ?? s
    const n = conditionName(conditions[i], s)
    const p = out.at(-1)
    if (p?.name === n) {
      p.last = i
      p.end = next.eta
      p.endDistM = next.distM
    } else out.push({ name: n, condition: conditions[i], first: i, last: i, start: s.eta, end: next.eta, startDistM: s.distM, endDistM: next.distM, onAndOff: false, also: [] })
  })
  // Under a quarter of an hour always folds; up to half an hour when the list would still be long. Never more: a
  // longer break is real.
  for (const limit of [900_000, 1_200_000, 1_800_000]) {
    if (limit > 900_000 && out.length <= MAX_STRETCHES) break
    fold(out, limit)
  }
  return out
}

const joined = (a: TripStretch, b: TripStretch, keeping: TripStretch): TripStretch => ({ ...keeping, first: a.first, last: b.last, start: a.start, end: b.end, startDistM: a.startDistM, endDistM: b.endDistM })

/** The neighbour a stretch folds into: one at least as bad (the worse one, then the longer one); null when neither is. */
function neighbour(s: TripStretch[], i: number): number | null {
  const near = [i - 1, i + 1].filter((k) => k >= 0 && k < s.length && sev(s[k]) >= sev(s[i]))
  near.sort((a, b) => sev(s[b]) - sev(s[a]) || dur(s[b]) - dur(s[a]))
  return near[0] ?? null
}

/** The shortest stretch under `limit` that has a neighbour to fold into, and that neighbour. */
function nextFold(s: TripStretch[], limit: number): { from: number; to: number } | null {
  let pick: { from: number; to: number } | null = null
  s.forEach((x, i) => {
    if (dur(x) >= limit || (pick && dur(x) >= dur(s[pick.from]))) return
    const to = neighbour(s, i)
    if (to != null) pick = { from: i, to }
  })
  return pick
}

/** The stretches either side of a folded one may now be the same weather: one stretch, with a break in it. */
function mergeSame(s: TripStretch[], gone: TripStretch) {
  let k = 0
  while (k + 1 < s.length) {
    const [a, b] = [s[k], s[k + 1]]
    if (a.name === b.name) {
      const j = joined(a, b, a)
      j.onAndOff = a.onAndOff || b.onAndOff || sev(gone) < sev(j)
      j.also = [...a.also, ...b.also.filter((n) => !a.also.includes(n))]
      s.splice(k, 2, j)
    } else k++
  }
}

/** Joins every stretch shorter than `limit` to a neighbour at least as bad (the worse one, then the longer one). */
function fold(s: TripStretch[], limit: number) {
  for (let pick = nextFold(s, limit); pick; pick = nextFold(s, limit)) {
    const { from, to } = pick
    const gone = s[from]
    const kept = joined(s[Math.min(from, to)], s[Math.max(from, to)], s[to])
    const names = [...(sev(gone) > 0 ? [gone.name] : []), ...gone.also].filter((n) => n !== kept.name)
    kept.also = [...new Set([...kept.also, ...names])]
    s[to] = kept
    s.splice(from, 1)
    mergeSame(s, gone)
  }
}

/** To the nearest 5 minutes (the forecast is no finer): "40 min", "1 h 30 min", "2 h". */
export function storyDuration(ms: number): string {
  const m = Math.max(5, Math.round(ms / 300_000) * 5)
  if (m < 60) return `${m} min`
  return m % 60 === 0 ? `${m / 60} h` : `${Math.floor(m / 60)} h ${m % 60} min`
}

/** "Rain", "Rain and strong gusts", "Rain, fog and strong gusts". */
function list(names: string[]): string {
  const d = [...new Set(names)].map((n, i) => (i === 0 ? n : lower(n)))
  if (d.length < 2) return d[0] ?? ''
  // "Snow and possible ice" already has its "and".
  if (d.some((n) => n.includes(' and '))) return d.join(', ')
  return `${d.slice(0, -1).join(', ')} and ${d.at(-1)}`
}

/** The drive in one line, from its worst weather: "Snow for the last 1 h 30 min", "Fair all the way". */
export function headline(s: TripStretch[]): string | null {
  // A part with no forecast is always said, whatever the rest is like.
  const gaps = s.filter((x) => x.condition.code === NO_FORECAST.code)
  if (!gaps.length) return knownHeadline(s)
  const known = s.filter((x) => x.condition.code !== NO_FORECAST.code)
  if (!known.length) return 'No forecast for this drive'
  const missing = storyDuration(gaps.reduce((a, x) => a + dur(x), 0))
  if (known.every((x) => sev(x) === 0)) return `Fair where there is a forecast; none for ${missing} of the drive`
  const quiet = s.map((x) => (x.condition.code === NO_FORECAST.code ? { ...x, condition: { ...x.condition, severity: 0 as Severity } } : x))
  return `${knownHeadline(quiet)}; no forecast for ${missing} of the drive`
}

function knownHeadline(s: TripStretch[]): string | null {
  if (!s.length) return null
  const worst = Math.max(...s.map(sev))
  if (worst === 0) return 'Fair all the way'
  const bad = s.map((_, i) => i).filter((i) => sev(s[i]) === worst)
  const what = list(bad.map((i) => s[i].name))
  const total = bad.reduce((a, i) => a + dur(s[i]), 0)
  const lastBad = bad.at(-1) ?? 0
  const end = s.at(-1)?.end ?? s[0].end
  if (lastBad - bad[0] !== bad.length - 1) return `${what} on and off, about ${storyDuration(total)} in all`
  const what2 = bad.some((i) => s[i].onAndOff) ? `${what} on and off` : what
  if (total >= (end - s[0].start) * 0.95) return `${what2} the whole way`
  if (bad[0] === 0) return `${what2} for the first ${storyDuration(total)}`
  if (lastBad === s.length - 1) return total < 60_000 ? `${what} as you arrive` : `${what2} for the last ${storyDuration(total)}`
  return `${what2} for ${storyDuration(total)} on the way`
}

/**
 * The same drive in order: "Fair to Iowa City, rain to Davenport, then snow to Chicago." Only for 2 to 4 stretches;
 * one needs no story, and more is what the list is for.
 * @param town the town where stretch `i` ends, if known; otherwise its clock time is used.
 */
export function story(s: TripStretch[], town: (i: number) => string | null | undefined, clock: (ms: number) => string): string | null {
  if (s.length < 2 || s.length > 4) return null
  const parts = s.map((x, i) => {
    const t = town(i)
    return (i === 0 ? x.name : lower(x.name)) + (t ? ` to ${t}` : ` until ${clock(x.end)}`)
  })
  return `${parts.slice(0, -1).join(', ')}, then ${parts.at(-1)}.`
}

// ---- When to leave ----

/** The same drive at another departure time. */
export interface DepartureOption {
  departure: number
  arrival: number
  stretches: TripStretch[]
  /** NWS / SPC warnings, watches and advisories you would be inside (plain names, each once). */
  alerts: { name: string; severity: Severity }[]
  /** The worse of the weather and the alerts. */
  severity: Severity
  /** ms spent in the worst of it. */
  worstMs: number
}

/** How an alert compares with the weather itself. */
export function alertSeverity(h: { tier: Hazard['tier'] }): Severity {
  switch (h.tier) {
    case 'warning':
      return 3
    case 'watch':
      return 2
    case 'advisory':
      return 1
    default:
      return 0
  }
}

/**
 * Now, then 6 AM, 9 AM… 9 PM over the next 24 hours. For a departure on a later day, that day's times instead.
 * The chosen departure is always among them.
 */
export function departureCandidates(now: number, chosen: number | null): number[] {
  const later = chosen != null && chosen - now > 86_400_000
  const dayStart = (ms: number) => {
    const d = new Date(ms)
    d.setHours(0, 0, 0, 0)
    return d
  }
  const from = later ? dayStart(chosen).getTime() : now
  const out: number[] = later ? [] : [now]
  for (let d = 0; d <= 1; d++) {
    for (let h = 6; h <= 21; h += 3) {
      const t = dayStart(from)
      t.setDate(t.getDate() + d)
      t.setHours(h)
      const ahead = t.getTime() - from
      if (later ? d === 0 : ahead > 45 * 60_000 && ahead <= 86_400_000) out.push(t.getTime())
    }
  }
  if (chosen != null && !out.some((t) => Math.abs(t - chosen) < 60_000)) out.push(chosen)
  return out.sort((a, b) => a - b)
}

/** One departure: its stretches (forecast only: the road sensors are for now) and the alerts already found on the route. */
export function departureOption(samples: JourneySample[], departure: number, arrival: number, hazards: HazardReport | null): DepartureOption {
  const st = stretches(samples, samples.map((s) => s.condition))
  const hits = hazards ? evaluateHazards(samples, [...hazards.hits.map((h) => h.hazard), ...hazards.nearby.map((n) => n.hazard), ...hazards.unresolved], hazards.sources, { now: hazards.now }).hits.filter((h) => alertSeverity(h.hazard) > 0) : []
  const alert = Math.max(0, ...hits.map((h) => alertSeverity(h.hazard))) as Severity
  const alertMs = Math.max(0, ...hits.filter((h) => alertSeverity(h.hazard) === alert).map((h) => h.lastEta - h.firstEta))
  const severity = Math.max(alert, ...st.map(sev)) as Severity
  const weatherMs = st.filter((x) => sev(x) === severity).reduce((a, x) => a + dur(x), 0)
  // The alerts count towards the worst of it only when they are the worst of it.
  const inWorstAlert = alert === severity ? alertMs : 0
  const names = new Map<string, Severity>()
  for (const h of hits) names.set(plainName(h.hazard), alertSeverity(h.hazard))
  return { departure, arrival, stretches: st, alerts: [...names].map(([name, severity]) => ({ name, severity })), severity, worstMs: severity === 0 ? 0 : Math.max(weatherMs, inWorstAlert) }
}

/** How bad, then for how many quarter hours. A few minutes of rain or gusts is no reason to leave later. */
const rank = (o: DepartureOption): [number, number] => {
  // Part of it is not known: neither fair nor comparable with the others.
  if (!hasWholeForecast(o)) return [4, 0]
  return o.severity === 1 && o.worstMs < 900_000 ? [0, 0] : [o.severity, Math.round(o.worstMs / 900_000)]
}
/** False when some of the drive has no forecast. */
const hasWholeForecast = (o: DepartureOption) => !o.stretches.some((x) => x.condition.code === NO_FORECAST.code || x.also.includes(NO_FORECAST.label))
const alike = (a: DepartureOption, b: DepartureOption) => rank(a)[0] === rank(b)[0] && rank(a)[1] === rank(b)[1]

/** Milder first, the earlier among equals. */
const byRank = (a: DepartureOption, b: DepartureOption) => rank(a)[0] - rank(b)[0] || rank(a)[1] - rank(b)[1] || a.departure - b.departure

/** The mildest option, the earliest among equals (within a quarter of an hour of the worst weather). Only a whole forecast can be the best. */
export function bestDeparture(o: DepartureOption[]): DepartureOption | null {
  return o.filter(hasWholeForecast).sort(byRank)[0] ?? null
}

/** What the comparison says about the chosen departure: "Leaving Tue 1 PM avoids the snow". */
export function departureAdvice(o: DepartureOption[], chosen: number, clock: (ms: number) => string): string | null {
  const best = bestDeparture(o)
  const mine = [...o].sort((a, b) => Math.abs(a.departure - chosen) - Math.abs(b.departure - chosen))[0]
  if (o.length < 2) return null
  if (!hasWholeForecast(mine)) return 'Part of your drive has no forecast'
  if (!best) return null
  if (alike(best, mine)) {
    if (rank(mine)[0] === 0) return o.every((x) => rank(x)[0] === 0) ? 'Fair at every one of these times' : 'Your departure time looks fair'
    return o.every((x) => alike(x, mine)) ? 'About the same whenever you leave' : 'None of these times is better than yours'
  }
  const when = clock(best.departure)
  const names = new Set(best.stretches.flatMap((x) => [x.name, ...x.also]))
  const w = mine.stretches.filter((x) => sev(x) === mine.severity).sort((a, b) => dur(b) - dur(a))[0]
  if (w && best.severity < mine.severity && !names.has(w.name)) return `Leaving ${when} avoids the ${lower(w.name)}`
  const a = mine.alerts.find((x) => x.severity === mine.severity)
  if (a && !best.alerts.some((x) => x.name === a.name)) return `Leaving ${when} avoids the ${a.name}`
  return `Leaving ${when} means less bad weather`
}

/** "I-80 and I-88", from the main roads named in the directions. */
export function routeVia(summary: string): string | null {
  const roads: string[] = []
  for (const m of summary.matchAll(/\b(I|US)[ -]?(\d+)\b/g)) {
    const r = `${m[1]}-${m[2]}`
    if (!roads.includes(r)) roads.push(r)
  }
  return roads.length ? roads.slice(0, 2).join(' and ') : null
}
