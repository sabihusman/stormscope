/** Human "updated X ago" formatting. */
export function timeAgo(ts: number | null | undefined, now = Date.now()): string {
  if (!ts) return 'never'
  const s = Math.max(0, Math.round((now - ts) / 1000))
  if (s < 10) return 'just now'
  if (s < 60) return `${s}s ago`
  const m = Math.round(s / 60)
  if (m < 60) return `${m} min ago`
  const h = Math.round(m / 60)
  if (h < 48) return `${h} h ago`
  return `${Math.round(h / 24)} d ago`
}

/**
 * The age of a measurement where the minutes matter up to two hours ("65 min ago" rather than "1 h ago"; the
 * air-monitor rule counts a reading fresh for 2 h), then hours and days like `timeAgo`.
 */
export function readingAge(ts: number | null | undefined, now = Date.now()): string {
  if (!ts) return 'never'
  const m = Math.round(Math.max(0, now - ts) / 60_000)
  if (m < 1) return 'just now'
  if (m < 120) return `${m} min ago`
  return timeAgo(ts, now)
}

/** Short clock string in the user's locale, e.g. "14:35". */
export function clock(ts: number): string {
  return new Date(ts).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })
}

/** The calendar date (YYYY-MM-DD) of a moment in an IANA zone (the device's zone if the name is unknown or absent). */
function zoneDate(ts: number, timeZone?: string): string {
  try {
    return new Date(ts).toLocaleDateString('en-CA', { timeZone })
  } catch {
    return new Date(ts).toLocaleDateString('en-CA')
  }
}

/**
 * When an alert applies, in the place's time: "until 6:00 PM", "until Thu 6:00 AM" or, before it starts,
 * "from Wed 12:00 AM until Thu 6:00 AM". The day is left out only for today; from six days away it is the date
 * (a weekday alone would be ambiguous). An alert with no end time falls back to when its message expires.
 */
export function alertWhen(a: { onset?: number | null; ends?: number | null; expires?: number | null }, now = Date.now(), timeZone?: string, locale?: string): string | null {
  const fmt = (ts: number, o: Intl.DateTimeFormatOptions) => {
    try {
      return new Date(ts).toLocaleString(locale ?? [], { ...o, timeZone })
    } catch {
      return new Date(ts).toLocaleString(locale ?? [], o)
    }
  }
  const point = (ts: number) => {
    const time: Intl.DateTimeFormatOptions = { hour: 'numeric', minute: '2-digit' }
    if (zoneDate(ts, timeZone) === zoneDate(now, timeZone)) return fmt(ts, time)
    return Math.abs(ts - now) < 6 * 86_400_000 ? `${fmt(ts, { weekday: 'short' })} ${fmt(ts, time)}` : `${fmt(ts, { month: 'short', day: 'numeric' })}, ${fmt(ts, time)}`
  }
  const end = a.ends ?? a.expires
  const parts = [a.onset != null && a.onset > now ? `from ${point(a.onset)}` : null, end != null ? `until ${point(end)}` : null].filter(Boolean)
  return parts.length ? parts.join(' ') : null
}

/** "Tue 14:00" style label for hourly frames. */
export function dayClock(ts: number): string {
  const d = new Date(ts)
  return `${d.toLocaleDateString([], { weekday: 'short' })} ${d.toLocaleTimeString([], {
    hour: '2-digit',
    minute: '2-digit',
  })}`
}

/** Relative offset such as "+2 h 30 min" or "-10 min". */
export function relOffset(fromTs: number, toTs: number): string {
  const min = Math.round((toTs - fromTs) / 60000)
  const sign = min < 0 ? '−' : '+'
  const a = Math.abs(min)
  if (a < 60) return `${sign}${a} min`
  const h = Math.floor(a / 60)
  const m = a % 60
  return m ? `${sign}${h} h ${m} min` : `${sign}${h} h`
}

/** Playback label for a past frame: "25 min ago", "2 h 58 min ago", "3 h ago". */
export function agoLabel(ts: number, now: number): string {
  const m = Math.max(0, Math.round((now - ts) / 60000))
  if (m < 60) return `${m} min ago`
  const h = Math.floor(m / 60)
  const r = m % 60
  return r ? `${h} h ${r} min ago` : `${h} h ago`
}

export const MIN = 60_000
export const HOUR = 3_600_000
