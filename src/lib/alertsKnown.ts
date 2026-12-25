import type { AlertsData, Resource } from '../types'

/** Why the official alerts for the place are not known. */
export type AlertsUnknown =
  /** The first check has not answered yet, or the last answer is old and a new one is on its way. */
  | 'checking'
  /** The last check failed, or there is no connection to check with. */
  | 'failed'
  /** NWS covers US territory only. */
  | 'outsideUS'

export type AlertsKnown = { count: number } | { unknown: AlertsUnknown }

/**
 * What is known about the place's official alerts. "None" counts only when NWS answered, for a place it covers, and
 * that answer still holds: a check that failed, is out of date or could not be made is never an all-clear. Alerts
 * already found stay known whatever happened since. Stricter than the iPhone app's NowLogic.known,
 * which still counts an earlier "none" after a later check failed.
 */
export function alertsKnown(r: Resource<AlertsData>, now: number, online: boolean, maxAgeMs: number): AlertsKnown {
  const count = r.data?.alerts.length ?? 0
  if (count > 0) return { count }
  if (r.data?.coverage === 'outside-us') return { unknown: 'outsideUS' }
  if (r.error || !online) return { unknown: 'failed' }
  if (!r.data) return { unknown: 'checking' }
  const old = r.stale || now - (r.freshness?.fetchedAt ?? 0) > maxAgeMs
  return old ? { unknown: 'checking' } : { count: 0 }
}
