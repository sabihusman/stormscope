// What the app says about a river gauge, away from the map layer that draws the dots: the Now tile, the Rivers
// page, the legend and the help read these without loading the map library.
import { FLOOD_CATEGORY_LABELS } from './colors'
import { timeAgo } from './time'
import { U, type Units } from './units'
import { setLayer, store } from '../state/store'
import type { RiverGauge } from '../types'

export const RISK_COLORS: Record<RiverGauge['riskLevel'], string> = {
  normal: '#22c55e',
  elevated: '#facc15',
  high: '#f97316',
  flooding: '#ef4444',
  unknown: '#94a3b8',
}
/** The word shown beside each dot colour in the map key and the layers panel. */
export const RISK_LABELS: Record<RiverGauge['riskLevel'], string> = { normal: 'normal', elevated: 'elevated', high: 'high', flooding: 'flooding', unknown: 'no data' }
export const RISK_ORDER = Object.keys(RISK_COLORS) as RiverGauge['riskLevel'][]

/** A gauge's selection: it carries the gauge id, so the chip and the sheet redraw from the current list (one source). */
export function gaugeSelection(g: RiverGauge, units: Units, fetchedAt?: number) {
  return {
    kind: 'gauge' as const,
    gaugeId: g.id,
    lngLat: g.lngLat,
    title: g.name,
    lines: gaugeLines(g, units),
    source: g.sources.join(' + '),
    updated: fetchedAt,
  }
}
/**
 * Open a gauge's detail: the Map screen, the gauge layer on, and the bottom sheet at half for that gauge — from its
 * marker or from a list row (Home tile, Rivers page), with no chip or toast in between. From a list the map also
 * centres the gauge above the sheet.
 */
export function openGauge(g: RiverGauge, fromList: boolean) {
  const s = store.get()
  if (!s.layers.rivers) setLayer('rivers', true)
  store.set({
    screen: 'map',
    pickerOpen: false,
    selection: gaugeSelection(g, s.units, s.rivers.freshness?.fetchedAt),
    sheet: 'half',
    ...(fromList ? { selectionFlyNonce: s.selectionFlyNonce + 1 } : {}),
  })
}
export const gaugeLines = (g: RiverGauge, units: Units) => [`${FLOOD_CATEGORY_LABELS[g.floodCategory] ?? g.floodCategory} · risk: ${g.riskLevel}`, ...describeGauge(g, units)]

export function describeGauge(g: RiverGauge, units: Units): string[] {
  const lines: string[] = []
  if (g.stage)
    lines.push(
      g.stage.basis === 'elevation'
        ? `Water level ${U.stage(g.stage.value, g.stage.unit, units)} above sea level · ${timeAgo(g.stage.time)} (elevation-based gauge — not comparable with river stages)`
        : `Stage ${U.stage(g.stage.value, g.stage.unit, units)} · ${timeAgo(g.stage.time)}`,
    )
  if (g.flow) lines.push(`Flow ${U.flow(g.flow.value, g.flow.unit, units)} · ${timeAgo(g.flow.time)}${g.flow.source ? ` · ${g.flow.source}` : ''}`)
  if (g.categories?.minor) {
    const c = g.categories
    const t = (v?: number) => (v == null ? '—' : U.stageThreshold(v, c.unit, units))
    lines.push(`Flood stages (${U.stageUnit(units)}): action ${t(c.action)} · minor ${t(c.minor)} · moderate ${t(c.moderate)} · major ${t(c.major)}`)
  }
  if (g.forecast)
    lines.push(`Forecast ${U.stage(g.forecast.value, g.forecast.unit, units)} (${FLOOD_CATEGORY_LABELS[g.forecast.floodCategory] ?? g.forecast.floodCategory})`)
  if (g.flowRatio != null) lines.push(`Flow is ${g.flowRatio.toFixed(1)}× the 10-day median`)
  if (!lines.length) lines.push('No recent readings')
  return lines
}
