// What the app says about an air-monitoring site, away from the map layer that draws the dots.
import { AIRNOW_CREDIT, isFresh, type MonitorParameter, type MonitorSite } from '../api/airnow'
import { aqiCategory } from './aqi'
import { haversine } from './geo'
import { clock, readingAge } from './time'
import { U } from './units'
import { store, type SelectionReading } from '../state/store'

export const STALE_STROKE = '#94a3b8'
/** Half the side of a dot's tap target: a 44 px square (fingertip size) centred on the dot. */
export const HIT_HALF_PX = 22

const PARAM_NAMES: Record<MonitorParameter, string> = { 'PM2.5': 'PM2.5', OZONE: 'ozone', PM10: 'PM10', NO2: 'NO₂', SO2: 'SO₂', CO: 'CO' }

/** The site's dot: the EPA colour of its worst reading under 2 h, or a grey outline when every reading is stale or missing. */
export function siteStyle(site: MonitorSite, now = Date.now()): { style: 'fresh' | 'stale'; color: string; aqi: number | null } {
  const fresh = site.readings.filter((r) => isFresh(r, now) && r.aqi != null)
  if (!fresh.length) return { style: 'stale', color: STALE_STROKE, aqi: null }
  const worst = fresh.reduce((a, b) => (b.aqi! > a.aqi! ? b : a), fresh[0])
  const cat = aqiCategory(worst.aqi)
  return { style: 'fresh', color: cat?.color ?? STALE_STROKE, aqi: worst.aqi }
}

/**
 * The tap card: what the site measures, each reading (AQI and category, raw value, the reading's local time
 * and age, stale past 2 h) as a text line and as a structured row for the sheet's colour badges, the
 * distance from the place, the agency.
 */
export function describeSite(site: MonitorSite, place: { lng: number; lat: number } | null, units: 'metric' | 'imperial', now = Date.now()): { lines: string[]; readings: SelectionReading[] } {
  const lines: string[] = []
  const readings: SelectionReading[] = []
  lines.push(`Measures: ${site.parameters.map((p) => PARAM_NAMES[p] ?? p).join(', ') || 'unknown'}`)
  for (const r of site.readings) {
    const cat = aqiCategory(r.aqi)
    const label = PARAM_NAMES[r.parameter] ?? r.parameter
    // A negative raw concentration is below the instrument's detection limit: say so instead of a number.
    const value = r.raw != null && r.raw < 0 ? 'below detection' : r.value != null ? `${r.value} ${r.unit}` : ''
    const stale = !isFresh(r, now)
    const line = `${label}: ${r.aqi != null ? `AQI ${Math.round(r.aqi)} ${cat?.name ?? ''}` : 'no AQI'}${value ? ` · ${value}` : ''} · ${clock(r.time)} · ${readingAge(r.time, now)}${stale ? ' (stale)' : ''}`
    lines.push(line)
    readings.push({ line, label, aqi: r.aqi, category: cat?.name ?? null, color: cat?.color ?? null, text: cat?.text ?? null, value, time: r.time, stale })
  }
  if (!site.readings.length) lines.push('No readings in the last report (offline)')
  if (place) lines.push(`${U.distance(haversine(place, site.lngLat), units)} from your place`)
  lines.push(`${site.agency}`)
  return { lines, readings }
}

/** The ring pulse on the dot that was opened: drawn by the map layer while it is mounted (it sets this), nothing otherwise. */
let pulse: ((lngLat: { lng: number; lat: number }) => void) | null = null
export function setMonitorPulse(fn: typeof pulse) {
  pulse = fn
}

/** Open a monitor's chip (the tap's result, or the chooser's pick): the station selection with its readings. */
export function openMonitor(site: MonitorSite) {
  pulse?.(site.lngLat)
  const s = store.get()
  const { lines, readings } = describeSite(site, s.place?.lngLat ?? null, s.units)
  store.set({
    dotChooser: null,
    selection: {
      kind: 'station',
      lngLat: site.lngLat,
      title: `${site.name} · air monitor`,
      lines,
      readings,
      source: AIRNOW_CREDIT,
      updated: s.monitors.freshness?.fetchedAt ?? undefined,
    },
  })
}
