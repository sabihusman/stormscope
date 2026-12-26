import { useEffect, useRef, useState } from 'react'
import { useNow, useOnline, useWide } from '../hooks/useMisc'
import { useNowSources } from '../hooks/useFreshness'
import { nowCheckedLine } from '../lib/freshness'
import { useHorizontalScroll } from '../hooks/useHorizontalScroll'
import { haversine } from '../lib/geo'
import { AIRNOW_CREDIT, isServiceNotConfigured, type MonitorParameter } from '../api/airnow'
import { aqiCategory } from '../lib/aqi'
import { nearestMeasured } from '../lib/airnowHere'
import { floodHere, floodKeyFor, riskWord } from '../lib/floodHere'
import { alertsKnown, type AlertsUnknown } from '../lib/alertsKnown'
import { alertWhen, clock, readingAge, timeAgo } from '../lib/time'
import { pruneClosed, statusKey, summaryKey } from '../lib/nowClosed'
import { T } from '../lib/temps'
import { U, type Units } from '../lib/units'
import { currentUsgsOnly, reportingNoaa } from '../lib/rivers'
import { wmo } from '../lib/wmo'
import { compass } from '../lib/wind'
import { endFullLook, go, setHourlySpan, setLayer, setNowClosed, startPickOnMap, store, tapTempChip, useApp, wantFlood, type HourlySpan } from '../state/store'
import { REFRESH, REPLAY_IN_URL } from '../state/DataController'
import type { DayPoint, NwsAlert } from '../types'
import { ErrorBoundary } from './ErrorBoundary'
import { PlaceRow } from './PlaceRow'
import { BigTemp, HourTemp } from './Temps'

interface Props {
  onLocate: () => void
  locating: boolean
  /** The first-run "Where are you?" dialog is up: the column shows no prompt of its own (one prompt, not two). */
  promptOpen?: boolean
}

/**
 * Home: the answer for the place, in this order — active alerts, current conditions,
 * next 12 hours, a window onto the live map, then Trip and the reference tiles.
 */
export function NowScreen({ onLocate, locating, promptOpen = false }: Props) {
  const place = useApp((s) => s.place)
  const online = useOnline()
  const peek = useApp((s) => s.fullPeek === 'look')
  return (
    <section className="screen now" aria-label="Now">
      {!online && <div className="banner offline">Offline — showing the last saved data</div>}
      {peek && <PeekBanner />}
      {!place ? (
        !promptOpen && <NoPlace onLocate={onLocate} locating={locating} />
      ) : (
        <>
          <div className="now-head">
            <PlaceRow />
            <UnitsChip />
          </div>
          <AlertsCard />
          <ConditionsCard />
          <NowSummary />
          <HourlyCard />
          <ErrorBoundary kind="panel" name="7-day forecast">
            <DailyCard />
          </ErrorBoundary>
          <ErrorBoundary kind="panel" name="Air quality">
            <AirNowCard />
          </ErrorBoundary>
          <MapWindow />
          <div className="now-actions">
            <button className="btn primary" onClick={() => go('trip')}>
              Plan a trip
            </button>
          </div>
          <Tiles />
        </>
      )}
    </section>
  )
}

/** ", wind NW 10 mph" for the measured line (empty when the station sent no wind). */
function measuredWind(o: { windSpeedMs?: number | null; windDirDeg?: number | null }, units: Units): string {
  if (o.windSpeedMs == null) return ''
  const dir = o.windDirDeg == null ? '' : `${compass(o.windDirDeg)} `
  return `, wind ${dir}${U.speed(o.windSpeedMs, units)}`
}

/** A one-time look at Full from Lite: says so, and goes back (the saved mode was never changed). */
function PeekBanner() {
  return (
    <output className="banner peek">
      <span>You're looking at Full once. Your mode is still Lite.</span>
      <button type="button" className="btn small" onClick={endFullLook}>
        Back to Lite
      </button>
    </output>
  )
}

/** One-tap °C / °F on the Now screen — the same settings as More → Settings (client-side conversion only). */
export function UnitsChip() {
  const main = useApp((s) => s.temps.main)
  return (
    <div className="segmented small units-chip" role="radiogroup" aria-label="Temperature units">
      <button role="radio" aria-checked={main === 'celsius'} className={main === 'celsius' ? 'on' : ''} onClick={() => tapTempChip('celsius')}>
        °C
      </button>
      <button role="radio" aria-checked={main === 'fahrenheit'} className={main === 'fahrenheit' ? 'on' : ''} onClick={() => tapTempChip('fahrenheit')}>
        °F
      </button>
    </div>
  )
}

export function NoPlace({ onLocate, locating }: Readonly<Props>) {
  return (
    <div className="card now-card">
      <h2>Where are you?</h2>
      <p className="muted">Conditions, warnings and radar for your place. Your location stays on this device.</p>
      <div className="prompt-actions">
        <button className="btn primary" onClick={onLocate} disabled={locating}>
          {locating ? 'Locating…' : '◎ Use my location'}
        </button>
        <button className="btn" onClick={() => store.set({ pickerOpen: true })}>
          🔍 Search for a place
        </button>
        <button className="btn" onClick={startPickOnMap}>
          🗺 Pick a point on the map
        </button>
      </div>
    </div>
  )
}

/** How long the conditions card waits on skeletons before saying what it is waiting for. */
const SLOW_LOAD_MS = 10_000

const SEV_CLASS: Record<NwsAlert['severity'], string> = { Extreme: 'sev-extreme', Severe: 'sev-severe', Moderate: 'sev-moderate', Minor: 'sev-minor', Unknown: 'sev-minor' }

/**
 * The status row at the top of Now (Nov 6 audit: "No active NWS alerts · checked 2 min ago" was a line of small
 * text): what NWS says, when it was checked, and when everything else on Now was — the oldest of their checks, so
 * no card below shows an older one. A tap opens Sources & freshness, which lists each of them with its own time.
 */
function StatusRow({ icon, title, tone, busy = false, onClose }: { icon: string; title: string; tone: 'ok' | 'quiet' | 'warn'; busy?: boolean; onClose?: () => void }) {
  const row = <StatusButton icon={icon} title={title} tone={tone} busy={busy} />
  if (!onClose) return row
  return (
    <div className="closable">
      {row}
      <CloseX label="Hide this line" onClick={onClose} />
    </div>
  )
}

/** A small × that closes a card or line on Now (it sits over the card's top right corner). */
function CloseX({ label, onClick }: { label: string; onClick: () => void }) {
  return (
    <button type="button" className="close-x" aria-label={label} onClick={onClick}>
      <span aria-hidden="true">×</span>
    </button>
  )
}

function StatusButton({ icon, title, tone, busy }: { icon: string; title: string; tone: 'ok' | 'quiet' | 'warn'; busy: boolean }) {
  const now = useNow()
  const line = nowCheckedLine(useNowSources(), now)
  return (
    <button type="button" className={`card now-card alerts status-row ${tone}`} onClick={() => go('more', 'sources')} aria-busy={busy || undefined} aria-label={`${title}${line ? `. ${line}` : ''}. Open sources and freshness`}>
      <span className="status-icon" aria-hidden="true">
        {icon}
      </span>
      <span className="status-main">
        <strong>{title}</strong>
        {line && <small className="muted status-checked">{line}</small>}
      </span>
      <span className="muted" aria-hidden="true">
        ›
      </span>
    </button>
  )
}

/** "No active NWS alerts": with a green tick only while that check still holds. */
function NoAlertsRow({ checked, onClose }: Readonly<{ checked: string; onClose: () => void }>) {
  const holds = 'count' in useAlertsKnown()
  return <StatusRow icon={holds ? '✓' : 'ℹ'} title={`No active NWS alerts · ${checked}`} tone={holds ? 'ok' : 'quiet'} onClose={onClose} />
}

export function AlertsCard() {
  const r = useApp((s) => s.alerts)
  const closed = useApp((s) => s.nowClosed)
  const placeName = useApp((s) => s.place?.name ?? '')
  // Times are the place's own (the forecast names its zone); the device's until the forecast lands.
  const zone = useApp((s) => s.conditions.data?.timezone)
  const now = useNow()
  const retry = () => store.set((x) => ({ refreshNonce: x.refreshNonce + 1 }))
  const active = r.data?.alerts
  // An alert that ended (or was replaced by an update) is forgotten, so the stored list never grows.
  useEffect(() => {
    if (active) setNowClosed((c) => pruneClosed(c, active.map((a) => a.id)))
  }, [active])
  if (r.state === 'loading' && !r.data) return <StatusRow icon="…" title="Checking NWS alerts…" tone="quiet" busy />
  if (!r.data) return <div className="card now-card alerts err">Alerts unavailable — {r.error ?? 'not loaded'} <button className="btn small" onClick={retry}>Retry</button></div>
  if (r.data.coverage === 'outside-us') return <StatusRow icon="ℹ" title="Alerts unavailable outside the US (NWS covers US territory only)" tone="quiet" />
  const list = r.data.alerts
  const checked = `checked ${timeAgo(r.freshness?.fetchedAt, now)}${r.error ? ` · last refresh failed: ${r.error}` : ''}`
  const key = statusKey(placeName, list.map((a) => a.id))
  const closeRow = () => setNowClosed((c) => ({ ...c, statusKey: key }))
  if (!list.length) return closed.statusKey === key ? null : <NoAlertsRow checked={checked} onClose={closeRow} />
  const shown = list.filter((a) => !closed.alerts.includes(a.id))
  const hidden = list.length - shown.length
  return (
    <div className="now-alerts" role="region" aria-label="Active alerts">
      {shown.slice(0, 3).map((a) => {
        const when = alertWhen(a, now, zone)
        return (
          <div key={a.id} className="closable">
            <details className={`card now-card alert ${SEV_CLASS[a.severity]}`}>
              <summary>
                <span className="alert-icon" aria-hidden="true">
                  ⚠
                </span>
                <span className="alert-main">
                  <strong>{a.event}</strong>
                  {when && <small>{when[0].toUpperCase() + when.slice(1)}</small>}
                  {a.senderName && <small>{a.senderName}</small>}
                </span>
              </summary>
              <p className="alert-body">{a.headline}</p>
              {a.description && <p className="alert-body muted">{a.description.slice(0, 900)}{a.description.length > 900 ? '…' : ''}</p>}
              {a.instruction && <p className="alert-body"><strong>What to do:</strong> {a.instruction}</p>}
            </details>
            <CloseX label={`Hide this alert: ${a.event}`} onClick={() => setNowClosed((c) => ({ ...c, alerts: [...c.alerts, a.id] }))} />
          </div>
        )
      })}
      {shown.length > 3 && <small className="muted">+{shown.length - 3} more active products</small>}
      {closed.statusKey !== key && <StatusRow icon="⚠" title={`${list.length} active NWS alert${list.length === 1 ? '' : 's'} · ${checked}`} tone="warn" onClose={closeRow} />}
      {/* A closed alert is still active: say so, and offer it back, in one small line. */}
      {hidden > 0 && (
        <button type="button" className="hidden-alerts" onClick={() => setNowClosed((c) => ({ ...c, alerts: c.alerts.filter((id) => !list.some((a) => a.id === id)) }))}>
          {hidden} hidden alert{hidden === 1 ? '' : 's'} still active · <span className="link">Show</span>
        </button>
      )}
    </div>
  )
}

export function ConditionsCard() {
  const r = useApp((s) => s.conditions)
  const station = useApp((s) => s.station)
  const place = useApp((s) => s.place)
  const units = useApp((s) => s.units)
  const temps = useApp((s) => s.temps)
  const now = useNow()
  const retry = () => store.set((x) => ({ refreshNonce: x.refreshNonce + 1 }))
  const c = r.data?.current
  // A first load that sits on skeletons: after 10 s say what it is waiting for, with a retry.
  const waiting = !c && (r.state === 'loading' || r.state === 'idle')
  const [slow, setSlow] = useState(false)
  useEffect(() => {
    if (!waiting) {
      setSlow(false)
      return
    }
    const t = setTimeout(() => setSlow(true), SLOW_LOAD_MS)
    return () => clearTimeout(t)
  }, [waiting])
  if (!c)
    return (
      <div className="card now-card conditions" aria-busy={r.state === 'loading'}>
        {r.state === 'loading' || r.state === 'idle' ? (
          <>
            <small className="muted loading-label">Loading current conditions…</small>
            <div className="skeleton w60" />
            <div className="skeleton tall w40" />
            <div className="skeleton w80" />
            {slow && (
              <p className="muted slow-note" role="status">
                Still waiting for the forecast service (Open-Meteo) — it is answering slowly.{' '}
                <button className="btn small" onClick={retry}>
                  Retry
                </button>
              </p>
            )}
          </>
        ) : (
          <p className="err-text">
            Conditions unavailable — {r.error}{' '}
            <button className="btn small" onClick={retry}>
              Retry
            </button>
          </p>
        )}
      </div>
    )
  const w = wmo(c.code, c.isDay)
  // Observed line: only a real station reading under an hour old and close (< 10 mi / 16 km); it goes once the
  // reading passes the hour and returns with the next reading under it (the station polls every 10 min).
  const o = station.data
  const observed = o && o.provider === 'weather.gov' && place && now - o.observedAt < 60 * 60_000 && haversine(place.lngLat, o.lngLat) < 16_093 && o.tempC != null ? o : null
  // The moment this card describes, in the place's own zone ("Now · Sat 24 Oct, 10:30 AM").
  let stamp = ''
  try {
    stamp = new Intl.DateTimeFormat([], { weekday: 'short', day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit', timeZone: r.data!.timezone }).format(new Date(now))
  } catch {
    stamp = new Date(now).toLocaleString([], { weekday: 'short', day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit' })
  }
  // Today's sun times and highest UV index, from the same forecast response (the daily block), in the place's zone.
  const today = r.data!.daily.find((d) => d.date === localDate(now, r.data!.timezone))
  const sunClock = (ms: number) => {
    try {
      return new Intl.DateTimeFormat([], { hour: 'numeric', minute: '2-digit', timeZone: r.data!.timezone }).format(new Date(ms))
    } catch {
      return clock(ms)
    }
  }
  const sun = today && (today.sunrise != null || today.sunset != null || today.uvMax != null) ? today : null
  return (
    <div className={`card now-card conditions ${r.stale ? 'stale' : ''}`}>
      <small className="muted cond-stamp">Now · {stamp}</small>
      <div className="cond-main">
        <BigTemp c={c.tempC} />
        <div className="cond-text">
          <strong>
            <span aria-hidden="true">{w.icon}</span> {w.label}
          </strong>
          <span className="muted">
            Feels like {T.text(c.apparentC, temps)} · wind {c.windDirDeg != null ? compass(c.windDirDeg) + ' ' : ''}
            {U.speed(c.windMs, units)}
            {c.gustMs != null && c.gustMs >= 11 ? `, gusts ${U.speed(c.gustMs, units)}` : ''}
            {c.precipMm ? ` · rain ${U.precip(c.precipMm, units)}/h` : ''}
            {c.humidityPct != null ? ` · humidity ${Math.round(c.humidityPct)} %` : ''}
          </span>
        </div>
      </div>
      {observed && (
        <div className={`cond-observed ${temps.both ? 'both' : ''}`} title={`Measured at ${observed.name}`}>
          {/* One line on a phone (two with both temperatures): the reading and its age first, the station name last (it is the part that may be cut). */}
          Measured {T.text(observed.tempC, temps)}
          {measuredWind(observed, units)} · {timeAgo(observed.observedAt, now)} at {observed.name}
        </div>
      )}
      {sun && (
        <div className="cond-sun muted">
          {sun.sunrise != null && <span>Sunrise {sunClock(sun.sunrise)}</span>}
          {sun.sunset != null && <span>Sunset {sunClock(sun.sunset)}</span>}
          {sun.uvMax != null && (
            <span>
              UV today {Math.round(sun.uvMax)} · {uvLabel(sun.uvMax)}
            </span>
          )}
        </div>
      )}
      <small className="muted cond-foot">
        Headline: forecast model (Open-Meteo) · updated {timeAgo(r.freshness?.fetchedAt, now)}
        {r.stale ? ' · stale' : ''}
        {r.error ? ` · last refresh failed: ${r.error}` : ''}
      </small>
    </div>
  )
}

/** The WHO / EPA UV index bands, by the rounded index. */
export function uvLabel(uv: number): string {
  const v = Math.round(uv)
  if (v <= 2) return 'low'
  if (v <= 5) return 'moderate'
  if (v <= 7) return 'high'
  if (v <= 10) return 'very high'
  return 'extreme'
}

interface SummaryLine {
  icon: string
  tone: 'green' | 'amber' | 'quiet'
  /** The bold start of the line, and what follows it. */
  lead: string
  rest: string
}
const ALL_CLEAR: SummaryLine = { icon: '✓', tone: 'green', lead: 'All clear for now.', rest: ' No rain now and none expected in the next 24 h' }

/** No rain, but the official alerts are not known, so the line says why instead of "All clear" (the iPhone app's words). */
const DRY_UNCHECKED: Record<AlertsUnknown, SummaryLine> = {
  checking: { icon: '🌤', tone: 'quiet', lead: 'No rain expected.', rest: ' None now or in the next 24 h. Checking official alerts…' },
  failed: { icon: '⚠', tone: 'amber', lead: 'No rain expected,', rest: " but official alerts couldn't be checked. This is not an all-clear." },
  outsideUS: { icon: 'ℹ', tone: 'quiet', lead: 'No rain expected.', rest: " None now or in the next 24 h. Official alerts aren't available outside the US." },
}

/** What is known about the place's alerts right now: an answer older than two refreshes no longer counts as "none". */
function useAlertsKnown() {
  const r = useApp((s) => s.alerts)
  const online = useOnline()
  const now = useNow()
  return alertsKnown(r, now, online, REFRESH.alerts * 2)
}

/**
 * One line that answers "anything to worry about?": active alerts first, else rain expected in the next 24 h, else
 * all clear — with the place's flood screening appended once it has been computed. Reads only what is already loaded.
 * "All clear" needs both: no rain expected, and alerts that were checked and are none.
 */
export function NowSummary() {
  const r = useApp((s) => s.conditions)
  const alertList = useApp((s) => s.alerts.data?.alerts)
  const known = useAlertsKnown()
  const alerts = 'count' in known ? known.count : 0
  const closedKey = useApp((s) => s.nowClosed.summaryKey)
  const now = useNow()
  const place = useApp((s) => s.place)
  const flood = useApp((s) => (place ? s.blocks[floodKeyFor(place.lngLat)]?.flood : undefined))
  const units = useApp((s) => s.units)
  // Its slot is reserved while the forecast loads, so nothing below moves when the line appears.
  if (!r.data) return <p className="now-summary placeholder" aria-busy="true" aria-hidden="true" />
  const hours = r.data.hourly.slice(0, 24)
  const rain24 = hours.reduce((a, x) => a + (x.precipMm ?? 0), 0)
  // "Wet" weather codes (WMO): drizzle 51–57, rain 61–67, rain showers 80–82, thunderstorm 95–99.
  const wetCode = (c: number | null | undefined) => c != null && ((c >= 51 && c <= 67) || (c >= 80 && c <= 82) || c >= 95)
  const cur = r.data.current
  const first = hours[0]
  // Raining now: any precipitation in the current reading or the current hour, or a wet weather code for either.
  const rainingNow = (cur.precipMm ?? 0) > 0 || (first?.precipMm ?? 0) > 0 || wetCode(cur.code) || wetCode(first?.code)
  // Rain later: any hour with ≥ 0.1 mm, or a ≥ 50 % chance, in the next 24 h.
  const wetHours = hours.filter((x) => (x.precipMm ?? 0) >= 0.1 || (x.precipProb ?? 0) >= 50)
  const here = place ? floodHere(flood, place.lngLat) : null
  const floodNote = here ? ` · Flood screening: ${riskWord(here.risk)}` : ''
  const total = rain24 >= 0.05 ? ` · about ${U.precip(rain24, units)} over the next 24 h` : ''
  const dry = 'unknown' in known ? (`dry-${known.unknown}` as const) : 'allClear'
  let kind: Parameters<typeof summaryKey>[0] = dry
  if (alerts > 0) kind = 'alerts'
  else if (rainingNow) kind = 'rainingNow'
  else if (wetHours.length) kind = 'rainLater'
  // Closed until it would say something else: other alerts, another place, a different kind of line, or a new day.
  const key = summaryKey(kind, place?.name ?? '', (alertList ?? []).map((a) => a.id), localDate(now, r.data.timezone))
  if (closedKey === key) return null
  const light = rain24 < 2.5
  let line = 'unknown' in known ? DRY_UNCHECKED[known.unknown] : ALL_CLEAR
  if (kind === 'alerts') line = { icon: '⚠', tone: 'amber', lead: `${alerts} active NWS alert${alerts === 1 ? '' : 's'}`, rest: ' for this place — details above' }
  else if (kind === 'rainingNow') line = { icon: '🌧', tone: 'amber', lead: light ? 'Light rain now.' : 'Raining now.', rest: total }
  else if (kind === 'rainLater')
    line = { icon: '🌦', tone: 'amber', lead: light ? 'Light rain likely' : 'Rain on the way', rest: ` from about ${hourOfDay(wetHours[0].time, r.data.timezone)}${total}` }
  return (
    <output className={`now-summary ${line.tone} closable`}>
      {line.icon} <strong>{line.lead}</strong>
      {line.rest}
      {floodNote}
      <CloseX label="Hide this line" onClick={() => setNowClosed((c) => ({ ...c, summaryKey: key }))} />
    </output>
  )
}

/** "3 PM" for a moment in an IANA zone (the device's zone if the name is unknown). */
function hourOfDay(ms: number, timeZone: string): string {
  try {
    return new Intl.DateTimeFormat([], { hour: 'numeric', timeZone }).format(new Date(ms))
  } catch {
    return new Date(ms).toLocaleTimeString([], { hour: 'numeric' })
  }
}

/** Local calendar date (YYYY-MM-DD) of a moment in an IANA zone. */
function localDate(ms: number, timeZone: string): string {
  try {
    return new Intl.DateTimeFormat('en-CA', { timeZone, year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date(ms))
  } catch {
    return new Date(ms).toISOString().slice(0, 10)
  }
}
/** Day label for a local date: Today, Tomorrow, then the weekday (the date string is read as a calendar date, no zone shift). */
function dayLabel(day: DayPoint, today: string): string {
  const [y, m, d] = day.date.split('-').map(Number)
  const asUtc = Date.UTC(y, m - 1, d)
  if (day.date === today) return 'Today'
  if (asUtc - Date.UTC(...(today.split('-').map(Number).map((v, i) => (i === 1 ? v - 1 : v)) as [number, number, number])) === 86_400_000) return 'Tomorrow'
  return new Intl.DateTimeFormat(undefined, { weekday: 'short', timeZone: 'UTC' }).format(new Date(asUtc))
}

/** Seven days from today in the place's zone, from the same Open-Meteo call as the current conditions. */
export function DailyCard() {
  const r = useApp((s) => s.conditions)
  const units = useApp((s) => s.units)
  const temps = useApp((s) => s.temps)
  const now = useNow()
  const retry = () => store.set((x) => ({ refreshNonce: x.refreshNonce + 1 }))
  const days = r.data?.daily ?? []
  const loading = (r.state === 'loading' || r.state === 'idle') && !r.data
  const today = r.data ? localDate(now, r.data.timezone) : ''
  const traceMm = 0.1
  return (
    <div className={`card now-card daily ${r.stale ? 'stale' : ''}`} aria-busy={loading}>
      <h2 className="card-label">Next 7 days</h2>
      {loading ? (
        <>
          <small className="muted loading-label">Loading the 7-day forecast…</small>
          <div className="skeleton w100" />
          <div className="skeleton w80" />
          <div className="skeleton w90" />
        </>
      ) : !r.data ? (
        <p className="err-text">
          7-day forecast unavailable — {r.error ?? 'not loaded'}{' '}
          <button className="btn small" onClick={retry}>
            Retry
          </button>
        </p>
      ) : !days.length ? (
        <p className="err-text">
          7-day forecast unavailable — no daily data in the response{' '}
          <button className="btn small" onClick={retry}>
            Retry
          </button>
        </p>
      ) : (
        <ol className="day-rows" aria-label="Daily forecast">
          {days.slice(0, 7).map((d) => {
            const w = wmo(d.code, true)
            const amount = d.precipMm != null && d.precipMm >= traceMm ? U.precip(d.precipMm, units, units === 'imperial' ? 2 : 1) : ''
            return (
              <li key={d.date} data-date={d.date}>
                <span className="day-name">{dayLabel(d, today)}</span>
                <span className="day-i" aria-hidden="true" title={w.label}>
                  {w.icon}
                </span>
                <span className="day-hl">
                  <strong>{T.big(d.maxC, temps)}</strong> <span className="lo">/ {T.big(d.minC, temps)}</span>
                  {temps.both && <small className="day-hl2 muted">{T.secondPair(d.maxC, d.minC, temps)}</small>}
                </span>
                <span className="day-p">{d.precipProb != null ? `${Math.round(d.precipProb)} %` : ''}</span>
                <span className="day-amt">{amount}</span>
              </li>
            )
          })}
        </ol>
      )}
      {r.data && <small className="muted">Open-Meteo daily · days in {r.data.timezone.replace(/_/g, ' ')} time</small>}
    </div>
  )
}

const SPANS: HourlySpan[] = [12, 24, 48]

/**
 * The next 12 / 24 / 48 hours (a remembered switch in the header): every hour for 12 and 24 h, every third
 * hour for 48 h, from the same forecast request (it already carries 48 hours — `forecast_hours=48` — so the
 * switch never fetches). A card past midnight shows its day ("Tue 3 AM"). The rain line sums the same span.
 */
export function HourlyCard({ fixedSpan }: Readonly<{ fixedSpan?: HourlySpan }> = {}) {
  const r = useApp((s) => s.conditions)
  const units = useApp((s) => s.units)
  // Lite shows 12 hours, no span switch and no "play on map" (there is no map in Lite).
  const savedSpan = useApp((s) => s.hourlySpan)
  const span = fixedSpan ?? savedSpan
  const h = r.data?.hourly ?? []
  const inSpan = h.slice(0, span)
  // Every hour the forecast carries, for every span (Open-Meteo's hourly block runs the full 48 h; were an hour
  // missing, the strip would simply skip it).
  const cards = inSpan.filter((x) => x.tempC != null || x.code != null)
  const stripRef = useRef<HTMLOListElement>(null)
  useHorizontalScroll(stripRef, cards.length > 0)
  // Every span starts at "Now": switching 12 / 24 / 48 h scrolls the strip back to its first card (it kept the old
  // scroll position, so 24 h could open on 10 AM with "Now" off-screen).
  useEffect(() => {
    if (stripRef.current) stripRef.current.scrollLeft = 0
  }, [span])
  const rain = inSpan.reduce((a, x) => a + (x.precipMm ?? 0), 0)
  // Card clocks and days in the place's time zone (the one the forecast resolved), like the 7-day list.
  const tz = r.data?.timezone || 'UTC'
  const fmt = (t: number, opts: Intl.DateTimeFormatOptions) => {
    try {
      return new Date(t).toLocaleString([], { ...opts, timeZone: tz })
    } catch {
      return new Date(t).toLocaleString([], opts)
    }
  }
  const hourOf = (t: number) => fmt(t, { hour: 'numeric' })
  const weekdayOf = (t: number) => fmt(t, { weekday: 'short' })
  const firstDay = cards.length ? localDate(cards[0].time, tz) : ''
  const wide = useWide()
  // Plays the rain over the same span on the Map's playback bar (the hour-by-hour timeline lives there; on wide
  // layouts the map is already beside this card). The row says so: it used to read "timeline ›", and no timeline opened here.
  const openTimeline = () => {
    if (!store.get().layers.rainfall) setLayer('rainfall', true)
    store.set({ rainHorizon: span, playing: true, playTime: null })
    if (!wide) go('map')
  }
  return (
    <div className="card now-card hourly" aria-busy={!cards.length} data-span={span}>
      <div className="card-head">
        <h2 className="card-label">Next {span} hours</h2>
        {!fixedSpan && (
          <div className="segmented small span-switch" role="radiogroup" aria-label="Hours ahead">
            {SPANS.map((n) => (
              <button key={n} type="button" role="radio" aria-checked={n === span} data-span={n} className={n === span ? 'on' : ''} onClick={() => setHourlySpan(n)}>
                {n} h
              </button>
            ))}
          </div>
        )}
      </div>
      {!cards.length ? (
        <>
          <small className="muted loading-label">Loading the hourly forecast…</small>
          <div className="skeleton w100" />
        </>
      ) : (
        <ol ref={stripRef} className="hour-strip" aria-label={`Forecast for the next ${span} hours`}>
          {cards.map((x, i) => {
            // The "Now" card is the headline's own reading (the model's current value), not the value at the top of
            // the hour: the two could differ by a degree and the screen showed both.
            const cur = i === 0 ? r.data?.current : undefined
            const tempC = cur?.tempC ?? x.tempC
            const w = cur?.code != null ? wmo(cur.code, cur.isDay) : wmo(x.code, x.isDay)
            const crossed = localDate(x.time, tz) !== firstDay
            return (
              <li key={x.time} data-time={x.time} data-day={crossed ? weekdayOf(x.time) : undefined} data-tz={tz}>
                <span className="hour-t">{i === 0 ? 'Now' : `${crossed ? weekdayOf(x.time) + ' ' : ''}${hourOf(x.time)}`}</span>
                <span className="hour-i" aria-hidden="true">
                  {w.icon}
                </span>
                <HourTemp c={tempC} />
                {/* The chance of rain on every card (it used to show only from 20 %), and the amount under it from a trace up. */}
                <span className="hour-p" title="Chance of rain">{x.precipProb != null ? `${Math.round(x.precipProb)} %` : ''}</span>
                <span className="hour-amt muted">{x.precipMm && x.precipMm >= 0.1 ? U.precip(x.precipMm, units, units === 'imperial' ? 2 : 1) : ''}</span>
              </li>
            )
          })}
        </ol>
      )}
      {h.length > 0 && !fixedSpan && (
        <button className="link-row" onClick={openTimeline} data-rain-span={span}>
          Rain next {span} h: <strong>{U.precip(rain, units)}</strong> · play on map ›
        </button>
      )}
    </div>
  )
}

type MapHandle = {
  getCanvas: () => HTMLCanvasElement
  getContainer: () => HTMLElement
  easeTo: (o: object) => void
  getZoom: () => number
  triggerRepaint: () => void
  on: (ev: string, fn: () => void) => void
  off: (ev: string, fn: () => void) => void
}

/**
 * A still of the live map for the Now tab (phones). The map stays mounted full-size behind the Now
 * screen, centred on the place; this box holds a copy of the map's centre, redrawn only when the
 * map has finished rendering something new (its `idle` event — a new place, tiles, a layer), never
 * on scroll. The still is an ordinary element in the page's flow, so it scrolls with the page on
 * the compositor: nothing measures, moves or redraws anything per frame or per scroll event.
 * (Until Oct 18 the live map itself was positioned into this box by a requestAnimationFrame loop
 * that re-measured the box every frame; on iPhones the map landed a frame behind the page while
 * scrolling and visibly shifted.) The window is not interactive: a tap opens the Map.
 */
function MapWindow() {
  const ref = useRef<HTMLCanvasElement>(null)
  const place = useApp((s) => s.place)
  // When the still was last drawn (null until the first one): the box shows a shimmer and "Loading map…"
  // until then, and the time of the still ("Map as of 9:42 PM") afterwards.
  const [drawnAt, setDrawnAt] = useState<number | null>(null)
  useEffect(() => {
    const canvas = ref.current
    const m = (window as unknown as { __map?: MapHandle }).__map
    if (!canvas || !m) return
    let drawn = 0
    // Copy the centre of the map canvas into the still, at the still's size and the screen's pixel
    // ratio. Called from the map's own `idle` event, in the same task as its WebGL draw, so the
    // drawing buffer is still intact (no preserveDrawingBuffer needed).
    const draw = () => {
      const src = m.getCanvas()
      const box = canvas.getBoundingClientRect()
      const cw = m.getContainer().clientWidth || src.width
      if (!box.width || !box.height || !src.width || !src.height) return
      const dpr = Math.min(window.devicePixelRatio || 1, 2)
      const w = Math.round(box.width * dpr), h = Math.round(box.height * dpr)
      if (canvas.width !== w || canvas.height !== h) {
        canvas.width = w
        canvas.height = h
      }
      const k = src.width / cw // map canvas pixels per CSS pixel
      const sw = Math.min(src.width, box.width * k), sh = Math.min(src.height, box.height * k)
      const ctx = canvas.getContext('2d')
      if (!ctx) return
      ctx.drawImage(src, (src.width - sw) / 2, (src.height - sh) / 2, sw, sh, 0, 0, w, h)
      drawn++
      const at = Date.now()
      ;(window as unknown as { __mapWindow?: object }).__mapWindow = { drawn, at, w, h }
      setDrawnAt(at)
    }
    m.on('idle', draw)
    // The first still: ask for one render (→ idle → draw). A size change (rotation) asks again.
    m.triggerRepaint()
    const ro = typeof ResizeObserver !== 'undefined' ? new ResizeObserver(() => m.triggerRepaint()) : null
    ro?.observe(canvas)
    return () => {
      m.off('idle', draw)
      ro?.disconnect()
    }
  }, [])
  useEffect(() => {
    // Centre the map on the place (unless a planned trip owns the camera); its idle redraws the still.
    const m = (window as unknown as { __map?: MapHandle }).__map
    if (!m || !place || store.get().journey.routes.data) return
    m.easeTo({ center: [place.lngLat.lng, place.lngLat.lat], zoom: Math.max(m.getZoom(), 9), duration: 0 })
  }, [place])
  return (
    <div className={`now-map-window ${drawnAt ? '' : 'loading'}`} role="button" tabIndex={0} aria-label="Open the map" onClick={() => go('map')} onKeyDown={(e) => (e.key === 'Enter' || e.key === ' ') && go('map')}>
      <canvas ref={ref} className="now-map-still" aria-hidden="true" />
      {!drawnAt && (
        <div className="map-loading" aria-live="polite">
          <span className="shimmer" aria-hidden="true" />
          <span className="map-loading-text">Loading map…</span>
        </div>
      )}
      {drawnAt && <small className="map-asof">Map as of {clock(drawnAt)}</small>}
      <span className="chip map-open">Open map ›</span>
    </div>
  )
}

function Tiles() {
  const rivers = useApp((s) => s.rivers)
  const tier = useApp((s) => s.riversTier)
  const station = useApp((s) => s.station)
  const units = useApp((s) => s.units)
  const now = useNow()
  // Gauges are fetched only while the rivers tile is on screen (or the Rivers page / map layer shows them).
  // The flood screening (one 49-location block, terrain tiles and a slow NHD query per place) is computed on
  // demand: when the Flood page opens, or when this tile is on screen *after the user has scrolled the Now
  // screen* — the tiles row sits at the bottom edge of a 390 × 844 phone on a fresh open, so "visible" alone
  // would still fire on every first load. Once computed, the block is cached for the place until the next
  // forecast refresh (30 min), so the level stays on the tile at no further cost.
  const riversTile = useRef<HTMLButtonElement>(null)
  const floodTile = useRef<HTMLButtonElement>(null)
  const place = useApp((s) => s.place)
  const label = useApp((s) => s.placeLabel)
  // Replays drive Trip only: no live screening request for the tile while one is active.
  const replay = useApp((s) => !!s.replay) || REPLAY_IN_URL
  const floodKey = place && !replay ? floodKeyFor(place.lngLat) : null
  const flood = useApp((s) => (floodKey ? s.blocks[floodKey]?.flood : undefined))
  useEffect(() => {
    const el = riversTile.current
    const fl = floodTile.current
    if (!el || !fl || typeof IntersectionObserver === 'undefined') {
      store.set({ riversTileVisible: true })
      return () => store.set({ riversTileVisible: false })
    }
    let floodVisible = false
    let scrolled = false
    const ask = () => wantFlood('tile', floodVisible && scrolled ? floodKey : null)
    const io = new IntersectionObserver(
      (entries) => {
        for (const e of entries) {
          if (e.target === el) store.set({ riversTileVisible: e.isIntersecting })
          if (e.target === fl) {
            floodVisible = e.isIntersecting
            ask()
          }
        }
      },
      { threshold: 0.5 },
    )
    io.observe(el)
    io.observe(fl)
    const screen = fl.closest('.screen')
    const onScroll = () => {
      scrolled = true
      ask()
    }
    screen?.addEventListener('scroll', onScroll, { passive: true, once: true })
    return () => {
      io.disconnect()
      screen?.removeEventListener('scroll', onScroll)
      store.set({ riversTileVisible: false })
      wantFlood('tile', null)
    }
  }, [floodKey])
  const here = place ? floodHere(flood, place.lngLat) : null
  const placeName = (label ?? place?.name ?? '').split(',')[0]
  const floodLine = here ? `${riskWord(here.risk)} at ${placeName}${flood?.data?.preliminary ? ' · refining…' : ''}` : flood?.error ? flood.error : flood && flood.state === 'loading' ? 'computing…' : 'Check flood risk ›'
  // The tile counts the NOAA forecast points whatever tier is loaded (the Rivers page adds the USGS-only sites to
  // its list): the same count and wording on every load, before and after that page.
  // …and of those, only the ones reporting (a reading within 24 h, in service) make the headline count.
  const noaa = rivers.data ? reportingNoaa(rivers.data, now) : null
  const high = noaa?.filter((g) => g.riskLevel === 'high' || g.riskLevel === 'flooding').length ?? 0
  // Once the Rivers page has loaded the USGS sites too, the tile notes how many current ones it has (the count itself stays NOAA-only).
  const usgs = tier === 'full' ? currentUsgsOnly(rivers.data, now).length : 0
  const usgsNote = usgs ? ` (+${usgs} USGS on the Rivers page)` : ''
  const riversLine = noaa
    ? noaa.length
      ? high
        ? `${high} of ${noaa.length} reporting NOAA gauges high${usgsNote}`
        : `${noaa.length} NOAA gauges reporting, none high${usgsNote}`
      : (rivers.error ?? (rivers.data?.length ? 'no NOAA gauge reporting nearby' : 'no gauges nearby'))
    : rivers.state === 'loading'
      ? 'Loading gauges…'
      : (rivers.error ?? 'nearby gauges ›')
  const o = station.data
  const openLayers = () => {
    store.set((s) => ({ openLayersNonce: s.openLayersNonce + 1 }))
    go('map')
  }
  return (
    <div className="tiles">
      <button className="card tile" ref={riversTile} onClick={() => go('more', 'rivers')}>
        <small>📈 River gauges</small>
        <span className={high ? 'warn-text' : ''}>{riversLine}</span>
      </button>
      <button className={`card tile ${here ? `risk-${riskWord(here.risk).toLowerCase()}` : ''}`} ref={floodTile} onClick={() => go('more', 'flood')}>
        <small>🌊 Flood risk</small>
        <span className={here && here.risk >= 0.5 ? 'warn-text' : ''}>{floodLine}</span>
      </button>
      <button className="card tile" onClick={() => go('more', 'station')}>
        <small>🌡 Station observations</small>
        <span>{o ? `${o.name.split(/,| Airport/)[0]} · observed ${timeAgo(o.observedAt, now)}` : station.state === 'loading' ? 'Loading station…' : station.error ?? 'not loaded'}</span>
        {o && <small className="muted">{U.pressure(o.pressureHpa, units)} · {o.humidityPct != null ? `${Math.round(o.humidityPct)} %` : '—'}</small>}
      </button>
      <button className="card tile" onClick={openLayers}>
        <small>🗺 Map layers</small>
        <span>radar, satellite, rain, flood, air quality ›</span>
      </button>
      <button className="card tile tile-wide" onClick={() => go('more', 'settings')}>
        <small>⚙ Settings &amp; data sources</small>
        <span>units, saved place, freshness ›</span>
      </button>
    </div>
  )
}

/**
 * Measured air quality at the place from EPA AirNow monitors: one line per pollutant. Measured = a monitor
 * measuring it within 25 km with a reading under 2 h (the AQI, category and colour, "at <station>, N km away,
 * N min ago"); otherwise "No monitor within 25 km" and no number — never an estimate.
 */
export function AirNowCard() {
  const r = useApp((s) => s.monitorsNear)
  const place = useApp((s) => s.place)
  const units = useApp((s) => s.units)
  const now = useNow()
  const retry = () => store.set((x) => ({ refreshNonce: x.refreshNonce + 1 }))
  const rows: { key: MonitorParameter; label: string }[] = [
    { key: 'OZONE', label: 'Ozone' },
    { key: 'PM2.5', label: 'Smoke (PM2.5)' },
  ]
  const notSet = isServiceNotConfigured(r.error)
  return (
    <div className={`card now-card airnow ${r.stale ? 'stale' : ''}`} aria-busy={r.state === 'loading' && !r.data}>
      <h2 className="card-label">Air quality · measured (EPA AirNow)</h2>
      {!r.data && (r.state === 'loading' || r.state === 'idle') ? (
        <>
          <small className="muted loading-label">Loading air quality…</small>
          <div className="skeleton w80" />
        </>
      ) : !r.data ? (
        <p className={notSet ? 'muted' : 'err-text'}>
          {notSet ? r.error : `Monitors unavailable — ${r.error ?? 'not loaded'}`}{' '}
          {!notSet && (
            <button className="btn small" onClick={retry}>
              Retry
            </button>
          )}
        </p>
      ) : (
        <ul className="aq-lines" aria-label="Measured air quality">
          {rows.map((p) => {
            const m = place ? nearestMeasured(r.data!.sites, p.key, place.lngLat, now) : null
            const cat = m ? aqiCategory(m.reading.aqi) : null
            return (
              <li key={p.key} data-pollutant={p.key} data-state={m ? 'measured' : 'none'}>
                <span className="aq-label">{p.label}</span>
                {m && cat ? (
                  <span className="aq-value">
                    <b className="aqi-badge" style={{ background: cat.color, color: cat.text }}>
                      {Math.round(m.reading.aqi!)}
                    </b>{' '}
                    {cat.name} <small className="muted">at {m.site.name}, {U.distance(m.distanceM, units)} away, {readingAge(m.reading.time, now)}</small>
                  </span>
                ) : (
                  <span className="aq-value muted">No monitor within 25 km</span>
                )}
              </li>
            )
          })}
        </ul>
      )}
      <small className="muted aqi-attrib">
        {AIRNOW_CREDIT}
        {r.freshness?.fetchedAt ? ` · data fetched ${timeAgo(r.freshness.fetchedAt, now)}` : ''}
        {' · each reading shows its own observation time; monitors report hourly averages once the hour ends'}
      </small>
    </div>
  )
}
