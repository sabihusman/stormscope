// Wind in words ("12 mph from NW", the sixteen-point compass), shared by the Now card, the station page and the map.
import { U, type Units } from './units'
import type { StationObs } from '../types'

export function windLabel(o: StationObs, units: Units): string {
  if (o.windSpeedMs == null) return '—'
  if (o.windSpeedMs < 0.3 && !(o.windGustMs && o.windGustMs > 1)) return 'Calm'
  const dir = o.windDirDeg == null ? '' : ` from ${compass(o.windDirDeg)}`
  const gust = o.windGustMs != null && o.windGustMs > (o.windSpeedMs ?? 0) ? `, gusts ${U.speedNumber(o.windGustMs, units).toFixed(0)}` : ''
  return `${U.speedNumber(o.windSpeedMs, units).toFixed(0)}${gust} ${U.speedUnit(units)}${dir}`
}
export function compass(deg: number): string {
  const d = ['N', 'NNE', 'NE', 'ENE', 'E', 'ESE', 'SE', 'SSE', 'S', 'SSW', 'SW', 'WSW', 'W', 'WNW', 'NW', 'NNW']
  return d[Math.round(deg / 22.5) % 16]
}
