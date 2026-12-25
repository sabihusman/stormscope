import type { AlertsUnknown } from './alertsKnown'

/**
 * What was closed on the Now screen (the iOS app's NowDismissals). Each piece stays closed only while what it
 * said still holds:
 *  - an alert, until NWS ends it or issues an update (an update gets a new id, so it shows again);
 *  - the alert status row and the summary line, until what they would say changes (a new alert, an alert ending,
 *    a new place, a different summary or a new day).
 */
export interface NowClosed {
  alerts: string[]
  statusKey: string | null
  summaryKey: string | null
}

export const NOTHING_CLOSED: NowClosed = { alerts: [], statusKey: null, summaryKey: null }
const KEY = 'stormscope.nowClosed'

export function readNowClosed(): NowClosed {
  try {
    const v = JSON.parse(localStorage.getItem(KEY) ?? 'null') as Partial<NowClosed> | null
    return { alerts: Array.isArray(v?.alerts) ? v.alerts.filter((x) => typeof x === 'string') : [], statusKey: typeof v?.statusKey === 'string' ? v.statusKey : null, summaryKey: typeof v?.summaryKey === 'string' ? v.summaryKey : null }
  } catch {
    return NOTHING_CLOSED
  }
}

export function writeNowClosed(c: NowClosed) {
  try {
    localStorage.setItem(KEY, JSON.stringify(c))
  } catch {
    /* private mode: closed for this visit only */
  }
}

/** The status row's identity: "none" (with the place) when there are no alerts, else the set of alert ids. */
export function statusKey(place: string, ids: string[]): string {
  return ids.length ? `alerts|${[...ids].sort().join(',')}` : `none|${place}`
}

/** The summary line's identity: the alert set when it is about alerts, else its kind for this place today. */
export function summaryKey(kind: 'alerts' | 'rainingNow' | 'rainLater' | 'allClear' | `dry-${AlertsUnknown}`, place: string, ids: string[], day: string): string {
  return kind === 'alerts' ? statusKey(place, ids) : `${kind}|${place}|${day}`
}

/** Hidden ids that are no longer active are forgotten, so the stored list never grows. */
export function pruneClosed(c: NowClosed, activeIds: string[]): NowClosed {
  const kept = c.alerts.filter((id) => activeIds.includes(id))
  return kept.length === c.alerts.length ? c : { ...c, alerts: kept }
}
