import { useEffect, useReducer, useState } from 'react'
import { useNow, useWide } from '../hooks/useMisc'
import { clock, dayClock, timeAgo } from '../lib/time'
import { fToC, T, type TempStyle } from '../lib/temps'
import { U } from '../lib/units'
import { isCapped, SEVERITY_COLORS, type JourneySample, type Severity } from '../lib/journey'
import { go, selectRoute, setJourneyTo, store, useApp } from '../state/store'
import { groupHits, plainName, type HazardHit, type HazardReport, type SourceStatus } from '../lib/hazardEngine'
import { condText, effectiveCondition, type RoadReport, type RoadSample } from '../lib/roadIce'
import { alertSeverity, headline, routeVia, story, stretches as toStretches, stretchTitle, storyDuration, type TripStretch } from '../lib/tripStory'
import { nearestTown } from '../api/geocode'
import { shortName } from '../lib/placeLink'
import { PlaceSearch } from './PlaceSearch'
import { startPickOnMap } from '../state/store'
import { SaveTripButton, TripShortcuts } from './TripShortcuts'
import { CompareDialog, EditTripDialog } from './TripDialogs'

/** A clear sky at night is a moon, not a sun (M2); every other condition keeps its icon. */
const iconFor = (c: { code: string }, s: { isDay?: boolean }) => (c.code === 'clear' && s.isDay === false ? '🌙' : ICON[c.code])
const ICON: Record<string, string> = { clear: '☀️', rain: '🌧', 'heavy-rain': '⛈', snow: '🌨', 'heavy-snow': '❄️', ice: '🧊', fog: '🌫', wind: '💨', storm: '⛈', unknown: '❔' }
type AppUnits = ReturnType<typeof store.get>['units']
/** "Wed 6:53 PM". */
export const dayTime = (ms: number) => `${new Date(ms).toLocaleDateString([], { weekday: 'short' })} ${clock(ms)}`
const retryAll = () => store.set((x) => ({ refreshNonce: x.refreshNonce + 1 }))

/** The towns where the weather changes, by route vertex; asked one at a time, and the clock times stand in until they land. */
const townCache = new Map<string, string | null>()
function useTowns(points: { idx: number; lng: number; lat: number }[]): Record<number, string> {
  const [, landed] = useReducer((n: number) => n + 1, 0)
  const key = points.map((p) => `${p.lat.toFixed(3)},${p.lng.toFixed(3)}`).join('|')
  useEffect(() => {
    const ctrl = new AbortController()
    void (async () => {
      for (const p of points) {
        const k = `${p.lat.toFixed(3)},${p.lng.toFixed(3)}`
        if (townCache.has(k)) continue
        const name = await nearestTown(p, ctrl.signal)
        if (ctrl.signal.aborted) return
        townCache.set(k, name)
        landed()
      }
    })()
    return () => ctrl.abort()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key])
  const out: Record<number, string> = {}
  for (const p of points) {
    const name = townCache.get(`${p.lat.toFixed(3)},${p.lng.toFixed(3)}`)
    if (name) out[p.idx] = name
  }
  return out
}

/**
 * Trip: where to and when, then the answer first (the iOS app's Trip): one sentence about the drive, the alerts you
 * would drive into, the drive as a few stretches, the route, and how all of it was checked. Editing the trip and
 * comparing departure times open as dialogs, and closing one changes nothing.
 */
export function JourneyPanel() {
  const j = useApp((s) => s.journey)
  const place = useApp((s) => s.place)
  const placeLabel = useApp((s) => s.placeLabel)
  const units = useApp((s) => s.units)
  const temps = useApp((s) => s.temps)
  const replay = useApp((s) => s.replay)
  const closeNonce = useApp((s) => s.closePanelsNonce)
  const [dialog, setDialog] = useState<'edit' | 'compare' | null>(null)
  // A new destination, a new time, or Escape closes whichever dialog is open.
  useEffect(() => setDialog(null), [j.to, j.departure, closeNonce])

  const routes = j.routes.data?.routes ?? []
  const route = routes[j.selected]
  const w = j.weather.data
  const departure = j.departure ?? Date.now()
  // While the forecast for a new departure loads, the stops already shown keep their places but read the new times.
  const shift = w ? departure - w.departureMs : 0
  const road = j.road.data
  const roadByIdx = new Map<number, RoadSample>((road?.samples ?? []).map((r) => [r.idx, r]))
  const cond = (s: JourneySample) => effectiveCondition(s, roadByIdx.get(s.idx), temps)
  const st = w ? toStretches(w.samples, w.samples.map(cond)) : []
  const towns = useTowns(route && w ? st.slice(0, -1).map((x) => w.samples[Math.min(x.last + 1, w.samples.length - 1)]).map((s) => ({ idx: s.idx, lng: s.lngLat.lng, lat: s.lngLat.lat })) : [])

  if (!place)
    return (
      <div className="panel-empty">
        <p>Set your location first (allow location or search for a place) — the journey starts from there.</p>
      </div>
    )

  const from = placeLabel ?? place.name
  const leaving = j.departure == null ? 'Leaving now' : `Leaving ${dayTime(departure)}`
  /** The town where stretch `i` ends: the destination for the last one. */
  const townOf = (i: number): string | null => {
    if (!w || !route || !j.to) return null
    if (st[i].last >= w.samples.length - 1) return isCapped(route) ? null : shortName(j.to.name)
    return towns[w.samples[st[i].last + 1].idx] ?? null
  }
  // Two stretches that end by the same town would read "snow to Hampton, gusts to Hampton": the later one keeps its time.
  const townAtEnd = (i: number): string | null => (i > 0 && townOf(i) === townOf(i - 1) ? null : townOf(i))
  // What was loaded is for another departure (a new time was picked, and its forecast is loading or failed): neither
  // that weather nor its "no alerts" is shown as the answer. "Leave now" moving on with the clock is fine.
  const outdated = !!w && Math.abs(shift) > 15 * 60_000 && !(j.departure == null && shift > 0)
  const alerted = (j.hazards.data?.hits ?? []).some((h) => h.hazard.tier !== 'outlook')
  const alertsCard = w ? <AlertsCard r={j.hazards} road={road} weatherAt={w.fetchedAt} units={units} /> : null

  return (
    <div className="panel trip-panel">
      {replay && (
        <div className="replay-banner">
          <strong>Replay</strong> · {replay.label}
          <br />
          <small>Hazards come from archived NWS/SPC products; weather is ERA5 reanalysis, not a forecast.</small>
        </div>
      )}
      {route && isCapped(route) && (
        <div className="trip-cap-warning" role="alert">
          <strong>Over 24 h of driving ({fmtDur(route.durationS)}).</strong> The forecast covers the first 24 h only. Plan one driving day at a time.
        </div>
      )}
      {!j.to ? (
        <>
          <h3 className="trip-ask">Where are you driving?</h3>
          <div className="trip-from">
            <small className="muted">From</small>
            <strong>{from}</strong>
            <button className="btn small ghost" onClick={() => store.set({ pickerOpen: true })} aria-label="Change place">
              Change
            </button>
          </div>
          <div className="journey-search">
            <small className="muted">To</small>
            <PlaceSearch placeholder="Destination" autoFocus={false} onPick={(r) => setJourneyTo({ name: r.name, lngLat: r.lngLat, source: 'search' })} />
            <button className="btn small" onClick={startPickOnMap}>
              🗺 Pick the destination on the map
            </button>
            <TripShortcuts />
          </div>
        </>
      ) : (
        <div className="trip-card">
          <button type="button" className="trip-card-row" data-action="edit-trip" onClick={() => setDialog('edit')} aria-label={`${shortName(from)} to ${shortName(j.to.name)}. Edit the trip`}>
            <span aria-hidden="true">📍</span>
            <strong className="journey-dest">
              {shortName(from)} to {shortName(j.to.name)}
            </strong>
            <span className="link">Edit</span>
          </button>
          <button type="button" className="trip-card-row" data-action="compare-times" disabled={!route || !!replay} onClick={() => setDialog('compare')} aria-label={`${leaving}. Compare departure times`}>
            <span aria-hidden="true">🕒</span>
            <strong className="leave-line">{leaving}</strong>
            {!replay && <span className="link">Compare times</span>}
          </button>
        </div>
      )}

      {j.to && j.routes.error && !route && <RetryLine text={`Couldn't find a route: ${j.routes.error}`} onRetry={retryAll} />}
      {j.to && !route && !j.routes.error && <Waiting text="Finding the route…" />}
      {j.to && route && (!w || outdated) && (j.weather.error && j.weather.state !== 'loading' ? <RetryLine text={`Forecast unavailable: ${j.weather.error}`} onRetry={retryAll} /> : <Waiting text="Checking the weather along the way…" />)}
      {j.to && route && w && !outdated && (
        <>
          <VerdictCard st={st} route={route} departure={departure} alertSev={Math.max(0, ...(j.hazards.data?.hits ?? []).map((h) => alertSeverity(h.hazard))) as Severity} story={story(st, townAtEnd, (ms) => clock(ms + shift))} failed={j.weather.state === 'error'} updating={j.weather.state === 'loading' && Math.abs(shift) > 60_000} units={units} />
          {/* Alerts you would drive into come right under the answer; otherwise the drive does. */}
          {alerted && alertsCard}
          <StretchesCard st={st} samples={w.samples} cond={cond} shift={shift} from={shortName(from)} townAtEnd={townAtEnd} units={units} temps={temps} />
          {!alerted && alertsCard}
          <div className="trip-box route-card">
            <div className="route-summary">
              <div>
                <strong>
                  {U.distance(route.distanceM, units)} · {fmtDur(route.durationS)}
                </strong>
                {routeVia(route.summary) ? <span className="muted"> · via {routeVia(route.summary)}</span> : null}
                {j.routes.data?.fallbackReason ? (
                  <>
                    <br />
                    <small className="muted">{j.routes.data.fallbackReason}</small>
                  </>
                ) : null}
              </div>
              {routes.length > 1 && (
                <div className="segmented small" role="radiogroup" aria-label="Route alternative">
                  {routes.map((r, i) => (
                    <button key={i} role="radio" aria-checked={j.selected === i} className={j.selected === i ? 'on' : ''} onClick={() => selectRoute(i)}>
                      {i === 0 ? 'Fastest' : `Alt ${i}`} · {fmtDur(r.durationS)}
                    </button>
                  ))}
                </div>
              )}
            </div>
            <div className="route-actions">
              <RouteOnMap />
              <SaveTripButton />
            </div>
          </div>
          <details className="trip-checked">
            <summary>How this was checked</summary>
            <Checked j={j} cond={cond} shift={shift} roadByIdx={roadByIdx} units={units} temps={temps} replay={!!replay} />
          </details>
        </>
      )}
      {dialog === 'edit' && <EditTripDialog onClose={() => setDialog(null)} />}
      {dialog === 'compare' && route && <CompareDialog route={route} onClose={() => setDialog(null)} />}
    </div>
  )
}

export function Waiting({ text }: Readonly<{ text: string }>) {
  return (
    <output className="trip-box trip-waiting muted">
      <span className="spinner" aria-hidden="true" /> {text}
    </output>
  )
}

function RetryLine({ text, onRetry }: Readonly<{ text: string; onRetry: () => void }>) {
  return (
    <p className="trip-box err-text">
      {text}{' '}
      <button className="btn small" onClick={onRetry}>
        Retry
      </button>
    </p>
  )
}

/** The route's switch for the map, and the way there on a phone. */
function RouteOnMap() {
  const on = useApp((s) => s.routeOnMap)
  const wide = useWide()
  return (
    <>
      {!wide && (
        <button
          className="btn small"
          data-action="see-on-map"
          onClick={() => {
            store.set({ routeOnMap: true })
            go('map')
          }}
        >
          🗺 See it on the map ›
        </button>
      )}
      <button className={`btn small map-toggle ${on ? 'on' : ''}`} aria-pressed={on} data-toggle="route" onClick={() => store.set({ routeOnMap: !on })}>
        Route on map: {on ? 'On' : 'Off'}
      </button>
    </>
  )
}

/** The answer: one sentence about the drive, the same drive in order, and when you would arrive. */
function VerdictCard({ st, route, departure, alertSev, story, failed, updating, units }: Readonly<{ st: TripStretch[]; route: { durationS: number; distanceM: number }; departure: number; alertSev: Severity; story: string | null; failed: boolean; updating: boolean; units: AppUnits }>) {
  const head = headline(st)
  if (!head) return null
  const tint = Math.max(alertSev, ...st.map((x) => x.condition.severity))
  return (
    <div className={`trip-box verdict sev-${tint}`}>
      <h3 className="verdict-head">{head}</h3>
      {story && <p className="verdict-story">{story}</p>}
      <p className="verdict-arrive muted">
        Arrive {dayTime(departure + route.durationS * 1000)} · {fmtDur(route.durationS)} · {U.distance(route.distanceM, units)}
      </p>
      {failed && <RetryLine text="Couldn't update the forecast." onRetry={retryAll} />}
      {!failed && updating && <output className="muted trip-refreshing">Updating for the new time…</output>}
    </div>
  )
}

/** The drive as one coloured bar: each part as wide as the time it takes. */
export function DriveBar({ st }: Readonly<{ st: TripStretch[] }>) {
  return (
    <div className="drive-bar" aria-hidden="true">
      {st.map((x) => (
        <span key={x.first} style={{ flexGrow: Math.max(1, x.end - x.start), background: SEVERITY_COLORS[x.condition.severity] }} />
      ))}
    </div>
  )
}

/** "37 °F to 41 °F" (one value when they round to the same) and the other scale's "3° to 5 °C"; nothing without readings. */
function tempRange(readings: number[], temps: TempStyle): { main: string; second: string | null } {
  if (!readings.length) return { main: '', second: null }
  const lo = Math.min(...readings)
  const hi = Math.max(...readings)
  return { main: T.mainRange(lo, hi, temps), second: T.secondPair(lo, hi, temps, ' to ') }
}

/** The drive as a few stretches of one kind of weather each; a stretch opens to its numbers. */
function StretchesCard({ st, samples, cond, shift, from, townAtEnd, units, temps }: Readonly<{ st: TripStretch[]; samples: JourneySample[]; cond: (s: JourneySample) => ReturnType<typeof effectiveCondition>; shift: number; from: string; townAtEnd: (i: number) => string | null; units: AppUnits; temps: TempStyle }>) {
  return (
    <div className="trip-box stretches">
      <DriveBar st={st} />
      {st.map((x, i) => {
        const part = samples.slice(x.first, x.last + 1)
        const range = tempRange(part.map((s) => s.tempC).filter((t): t is number => t != null), temps)
        const gust = Math.max(0, ...part.map((s) => s.gustKmh ?? 0))
        const vis = Math.min(...part.map((s) => s.visibilityM ?? Infinity))
        const a = i === 0 ? from : townAtEnd(i - 1)
        const b = townAtEnd(i)
        // "Iowa City to Davenport", or the length of the stretch until the towns are known.
        const where = a && b ? `${a} to ${b}` : storyDuration(x.end - x.start)
        return (
          <details key={x.first} className={`stretch sev-${x.condition.severity}`}>
            <summary>
              <span className="strip-icon" aria-hidden="true">
                {iconFor(cond(samples[x.first]), samples[x.first])}
              </span>
              <span className="stretch-main">
                <strong>{stretchTitle(x)}</strong>
                <small className="muted">
                  {where}
                  {x.also.length ? ` · ${x.also.join(', ').toLowerCase()} at times` : ''}
                </small>
              </span>
              <span className="stretch-side">
                <span>{clock(x.start + shift)}</span>
                <small className="muted">{range.main}</small>
                {range.second && <small className="muted">{range.second}</small>}
              </span>
            </summary>
            <dl className="stretch-facts">
              <dt>Temperature</dt>
              <dd>{range.second ? `${range.main} (${range.second})` : range.main || '—'}</dd>
              <dt>Strongest gust</dt>
              <dd>{gust ? U.speed(gust / 3.6, units) : '—'}</dd>
              <dt>Lowest visibility</dt>
              <dd>{Number.isFinite(vis) ? U.distance(vis, units) : '—'}</dd>
              <dt>Where</dt>
              <dd>
                {U.distance(x.startDistM, units)} to {U.distance(x.endDistM, units)} into the trip, about {storyDuration(x.end - x.start)}
              </dd>
            </dl>
          </details>
        )
      })}
    </div>
  )
}

/** What could not be checked, in plain words. */
function unchecked(d: HazardReport, road: RoadReport | null): string[] {
  const out: string[] = []
  if (d.sources.warnings.state === 'unavailable') out.push('weather warnings')
  if (d.sources.watches.state === 'unavailable') out.push('storm watches')
  if (d.sources.outlooks.state === 'unavailable') out.push('storm outlooks')
  if (d.unresolved.length) out.push(d.unresolved.length === 1 ? '1 alert with no mapped area' : `${d.unresolved.length} alerts with no mapped area`)
  if (road?.failed?.length) out.push(`road sensors in ${road.failed.join(', ')}`)
  return out
}
const listAnd = (a: string[]) => (a.length < 2 ? (a[0] ?? '') : `${a.slice(0, -1).join(', ')} and ${a.at(-1)}`)

/**
 * The official alerts you would drive into, at the times you would pass. Never an all-clear by silence: what could
 * not be checked is said, and a check still running (or one made for other times) reads as checking.
 */
function AlertsCard({ r, road, weatherAt, units }: Readonly<{ r: ReturnType<typeof store.get>['journey']['hazards']; road: RoadReport | null; weatherAt: number; units: AppUnits }>) {
  const d: HazardReport | null = r.data
  if (!d || (r.state === 'loading' && d.evaluatedAt < weatherAt))
    return r.error && r.state !== 'loading' ? <RetryLine text={`Couldn't check official alerts: ${r.error}. This is not an all-clear.`} onRetry={retryAll} /> : <Waiting text="Checking official alerts…" />
  const alerts = groupHits(d.hits.filter((h) => h.hazard.tier !== 'outlook'))
  const outlooks = groupHits(d.hits.filter((h) => h.hazard.tier === 'outlook'))
  const missing = unchecked(d, road)
  const inUS = d.sources.warnings.state !== 'not-applicable'
  return (
    <div className="trip-box hazards trip-alerts">
      {alerts.length > 0 && (
        <ul className="hazard-list">
          {alerts.map((g) => (
            <HitRow key={g[0].hazard.id} hits={g} units={units} />
          ))}
        </ul>
      )}
      {alerts.length === 0 && !inUS && <p className="muted alerts-none">Official alerts are only checked inside the US.</p>}
      {alerts.length === 0 && inUS && missing.length === 0 && (
        <p className="alerts-none ok">
          <span aria-hidden="true">✓</span> No official alerts at the times you'd pass
        </p>
      )}
      {missing.length > 0 && (
        <p className="alerts-missing">
          <span aria-hidden="true">⚠</span> Couldn't check {listAnd(missing)}. This is not an all-clear.{' '}
          <button className="btn small" onClick={retryAll}>
            Retry
          </button>
        </p>
      )}
      {outlooks.length > 0 && (
        <ul className="hazard-list outlooks">
          {outlooks.map((g) => (
            <HitRow key={g[0].hazard.id} hits={g} units={units} />
          ))}
        </ul>
      )}
    </div>
  )
}

/** The technical notes, out of the way: every stop, each source and when it answered, and the road sensors. */
function Checked({ j, cond, shift, roadByIdx, units, temps, replay }: Readonly<{ j: ReturnType<typeof store.get>['journey']; cond: (s: JourneySample) => ReturnType<typeof effectiveCondition>; shift: number; roadByIdx: Map<number, RoadSample>; units: AppUnits; temps: TempStyle; replay: boolean }>) {
  const now = useNow()
  const w = j.weather.data!
  const route = j.routes.data?.routes[j.selected]
  const d = j.hazards.data
  const etaOf = (s: JourneySample) => s.eta + shift
  return (
    <div className="checked-body">
      <h4>Every stop</h4>
      <ol className="journey-strip">
        {thin(w.samples, 14).map((s) => (
          <li key={s.idx} className={`sev-${cond(s).severity}`}>
            {/* A real button over the whole row, so the row opens from the keyboard too. */}
            <button type="button" className="row-open" aria-label={`Details at ${clock(etaOf(s))}: ${cond(s).label}`} onClick={() => store.set({ selection: sampleSelection({ ...s, eta: etaOf(s) }, units, temps, roadByIdx.get(s.idx)) })} />
            <span className="strip-time">{clock(etaOf(s))}</span>
            <span className="strip-icon" aria-hidden="true">
              {iconFor(cond(s), s)}
            </span>
            <span className="strip-main">
              {cond(s).label}
              <small className="muted">
                {' '}
                · {T.text(s.tempC, temps)}
                {s.precipMm ? ` · ${U.precip(s.precipMm, units)}/h` : ''}
                {s.gustKmh && s.gustKmh >= 40 ? ` · gusts ${U.speed(s.gustKmh / 3.6, units)}` : ''}
                {s.resolution === 'minutely' ? ' · 15-min' : ''}
              </small>
            </span>
            <span className="strip-dist muted">{U.distance(s.distM, units)}</span>
          </li>
        ))}
      </ol>
      <small className="muted trip-foot">
        {w.samples.length > 14 ? `${Math.min(14, w.samples.length)} sampled stops from ${w.samples.length} forecast points` : `${w.samples.length} stops, one forecast point each`} · {w.provider} · fetched {timeAgo(w.fetchedAt, now)}
        {w.historical ? '' : ' · 15-minutely where HRRR / ICON-D2 / AROME cover'}. Short breaks in bad weather are shown as part of it.
      </small>
      {route && (
        <small className="muted">
          Route: {route.summary} · via {j.routes.data?.engine === 'valhalla' ? 'Valhalla' : 'OSRM'}
          {j.routes.data?.fallbackReason ? ` · ${j.routes.data.fallbackReason}` : ''} · ETAs are estimates without traffic (±5–10 min)
        </small>
      )}
      <h4>Official alerts</h4>
      {d ? (
        <>
          <ul className="hazard-sources">
            <SourceLine name="NWS warnings / advisories" s={d.sources.warnings} />
            <SourceLine name="SPC watches" s={d.sources.watches} />
            <SourceLine name="SPC outlooks (Day 1–3)" s={d.sources.outlooks} />
          </ul>
          {d.nearby.length > 0 && (
            <details className="hazard-nearby">
              <summary>
                {d.nearby.length} on the route at other times
              </summary>
              <ul>
                {d.nearby.map((n) => (
                  <li key={n.hazard.id}>
                    {plainName(n.hazard)} — {n.reason === 'expired-before-eta' ? 'ends before you would get there' : 'not in effect as you would pass'} ({dayClock(n.hazard.validFrom)} to {dayClock(n.hazard.validTo)})
                  </li>
                ))}
              </ul>
            </details>
          )}
          {d.unresolved.length > 0 && <small className="muted">{d.unresolved.length} zone-based product(s) could not be placed on the map and were not checked.</small>}
          <small className="muted">Checked {timeAgo(d.evaluatedAt, now)} · an alert counts when you would be inside its area (or within 5 km of its edge) while it is in effect.</small>
        </>
      ) : (
        <p className="muted">{j.hazards.error ? `Check failed: ${j.hazards.error}` : 'Checking…'}</p>
      )}
      <RoadSection r={j.road} replay={replay} />
    </div>
  )
}

const TIER_LABEL: Record<string, string> = { warning: 'Warning', watch: 'Watch', advisory: 'Advisory', statement: 'Statement', outlook: 'Outlook' }

function SourceLine({ name, s }: { name: string; s: SourceStatus }) {
  return (
    <li className={`src-${s.state}`}>
      <span className="dot inline" /> {name}:{' '}
      {s.state === 'ok' ? `checked (${s.count} products in the area)${s.note ? ` — ${s.note}` : ''}` : s.state === 'unavailable' ? `unavailable — ${s.reason}` : `not applicable — ${s.reason}`}
    </li>
  )
}

/** One kind of alert on the route: the products of several NWS offices for the same storm read as one row. */
function HitRow({ hits, units }: { hits: HazardHit[]; units: ReturnType<typeof store.get>['units'] }) {
  const h = hits[0]
  const name = plainName(h.hazard)
  const tags = [...new Set(hits.flatMap((x) => x.hazard.tags ?? []))]
  const firstEta = Math.min(...hits.map((x) => x.firstEta))
  const lastEta = Math.max(...hits.map((x) => x.lastEta))
  const firstDist = Math.min(...hits.map((x) => x.firstDistM))
  const lastDist = Math.max(...hits.map((x) => x.lastDistM))
  const validTo = Math.max(...hits.map((x) => x.hazard.validTo))
  return (
    <li className={`hazard-hit tier-${h.hazard.tier}`}>
      <button type="button" className="row-open" aria-label={`Details: ${name}`} onClick={() => store.set({ selection: { kind: 'journey', lngLat: { lng: 0, lat: 0 }, title: name, lines: [] }, sheet: 'peek' })} />
      <span className="hazard-tier">{TIER_LABEL[h.hazard.tier]}</span>
      <div className="hazard-main">
        <strong>{name}</strong>
        {tags.length ? <small> · {tags.join(' · ')}</small> : null}
        <br />
        <small className="muted">
          You'd be inside it {clock(firstEta)}–{clock(lastEta)} ({U.distance(firstDist, units)}–{U.distance(lastDist, units)} into the trip) · valid until {dayClock(validTo)} · {h.hazard.source}
          {hits.length > 1 ? ` · ${hits.length} products` : ''}
        </small>
      </div>
    </li>
  )
}

const STATE_LABEL: Record<string, string> = { ice: 'ICE', watch: 'Watch', wet: 'wet', dry: 'dry', unknown: 'no reading' }

/** "pavement 34 °F, Wet — 12 min ago"; a replay gives the clock time of the reading instead of its age. */
function sensorReading(st: RoadReport['stations'][number], temps: TempStyle, replay: boolean): string {
  if (st.obsTime == null) return 'no observation'
  const age = (st.ageMin ?? 0) < 1 ? 'just now' : `${st.ageMin} min ago`
  const when = replay ? `obs ${clock(st.obsTime)}` : age
  const pavement = T.text(st.pavementF == null ? null : fToC(st.pavementF), temps)
  return `pavement ${pavement}, ${condText(st.condition)} — ${when}`
}

/** RWIS station chips + what they mean for this trip. Stale or empty sensors are "unknown", never "no ice". */
function RoadSection({ r, replay }: { r: ReturnType<typeof store.get>['journey']['road']; replay: boolean }) {
  const units = useApp((s) => s.units)
  const temps = useApp((s) => s.temps)
  const d: RoadReport | null = r.data
  const now = useNow()
  return (
    <div className="hazards">
      <div className="panel-title">
        <strong>Road conditions (RWIS pavement sensors within {U.distance(5_000, units)} of the route)</strong>
      </div>
      {!d ? (
        <p className="muted">{r.state === 'loading' ? 'Reading pavement sensors near the route…' : r.error ? `Unavailable: ${r.error}` : 'Waiting for the route forecast…'}</p>
      ) : (
        <>
          {r.error && <p className="muted">{r.error}</p>}
          {d.failed?.length ? (
            <p className="muted road-failed">
              Couldn't read the road sensors in {d.failed.join(', ')}{d.stations.length ? ' (the others are below)' : ''}. This is not an all-clear.{' '}
              <button className="btn small" onClick={() => store.set((x) => ({ refreshNonce: x.refreshNonce + 1 }))}>
                Retry
              </button>
            </p>
          ) : null}
          {d.stations.length === 0 && d.failed?.length ? null : d.stations.length === 0 ? (
            <p className="muted">No pavement sensor within {U.distance(5_000, units)} of this route — ice can only be "possible" (forecast), never confirmed.</p>
          ) : (
            <ul className="station-chips">
              {/* Sensors with a reading get a chip each; the ones without a reading collapse into one line below. */}
              {d.stations.filter((st) => st.obsTime != null).map((st) => (
                <li key={st.id} className={`chip-${st.stale ? 'stale' : st.state}`}>
                  <strong>{st.name}</strong>
                  <span>
                    {sensorReading(st, temps, replay)}
                    {st.stale ? ' · stale/unknown' : ''}
                    {st.confirmsIce
                      ? ' · confirms ICY on this trip'
                      : st.watchOnTrip
                        ? ' · Watch at your ETA — possible ice, not confirmed'
                        : st.state === 'ice' && !st.stale
                          ? ` · ${STATE_LABEL.ice} reported`
                          : st.state === 'watch' && !st.stale
                            ? ` · ${STATE_LABEL.watch} reported (moisture at/below freezing)`
                            : ''}
                  </span>
                </li>
              ))}
              {d.stations.some((st) => st.obsTime == null) && (
                <li className="chip-unknown no-reading-line">
                  <strong>{d.stations.filter((st) => st.obsTime == null).length} sensor{d.stations.filter((st) => st.obsTime == null).length === 1 ? '' : 's'} without a reading</strong>
                  <span>{d.stations.filter((st) => st.obsTime == null).map((st) => st.name).join(', ')} — no observation, so neither ice nor its absence is confirmed</span>
                </li>
              )}
            </ul>
          )}
          <small className="muted">
            A sensor confirms "icy" only within {U.distance(5_000, units)} of the route and when your ETA is within 90 min of its observation
            {replay ? '' : '; readings older than 60 min are stale'}. Only "Warning", "Frost" and ice/snow statuses confirm; "Ice Watch" / "Snow Watch" (thin or spotty moisture at or below
            freezing) count as possible ice. Otherwise the forecast can only say "possible ice". Checked {timeAgo(d.evaluatedAt, now)}.
          </small>
        </>
      )}
    </div>
  )
}

/** The nearest road sensor's line in a stop's details. */
function sensorLine(st: NonNullable<RoadSample['station']>, units: AppUnits, temps: TempStyle): string {
  const pavement = st.pavementF == null ? '' : `, pavement ${T.text(fToC(st.pavementF), temps)}`
  return `RWIS ${st.name}: ${condText(st.condition)}${pavement} at ${clock(st.obsTime)} (${U.distance(st.distM, units)} from route)`
}

export function sampleSelection(s: JourneySample, units: AppUnits, temps: TempStyle, road?: RoadSample) {
  const c = effectiveCondition(s, road, temps)
  const precip = s.precipMm == null ? '—' : `${U.precip(s.precipMm, units)}/h`
  const snow = s.snowCm ? ` · snow ${s.snowCm.toFixed(1)} cm/h` : ''
  return {
    kind: 'journey' as const,
    lngLat: s.lngLat,
    title: `${clock(s.eta)} · ${c.label}`,
    lines: [
      ...(road?.station ? [sensorLine(road.station, units, temps)] : []),
      `${U.distance(s.distM, units)} into the trip · ETA ${dayClock(s.eta)}`,
      `${T.text(s.tempC, temps)} · precip ${precip}${snow}`,
      `Gusts ${U.speed(s.gustKmh != null ? s.gustKmh / 3.6 : null, units)} · visibility ${U.distance(s.visibilityM, units)} · cloud ${s.cloudPct ?? '—'} %`,
      `Resolution: ${s.resolution === 'minutely' ? '15-minutely (native)' : 'hourly'}`,
    ],
    source: 'Open-Meteo at ETA',
    updated: undefined,
  }
}

function thin<T>(arr: T[], max: number): T[] {
  if (arr.length <= max) return arr
  const out: T[] = []
  const step = (arr.length - 1) / (max - 1)
  for (let k = 0; k < max; k++) out.push(arr[Math.round(k * step)])
  return out
}
function fmtDur(s: number): string {
  const h = Math.floor(s / 3600)
  const m = Math.round((s % 3600) / 60)
  return h ? `${h} h ${m} min` : `${m} min`
}
export { SEVERITY_COLORS }
