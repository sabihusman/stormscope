import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import { createPortal } from 'react-dom'
import type { RouteResult } from '../api/routing'
import { fetchDepartureSamples } from '../lib/journey'
import { describeError } from '../lib/fetch'
import { clock } from '../lib/time'
import { departureAdvice, departureCandidates, departureOption, headline, type DepartureOption } from '../lib/tripStory'
import { clearJourney, setDeparture, setJourneyTo, startPickOnMap, store, useApp } from '../state/store'
import { DriveBar, Waiting, dayTime } from './JourneyPanel'
import { PlaceSearch } from './PlaceSearch'
import { TripShortcuts } from './TripShortcuts'

/**
 * A modal dialog over the whole app. "Cancel" (not "Close", which is the place picker's), Escape or a tap outside the
 * card leaves the trip as it was. The browser's own modal keeps the keyboard inside it and gives focus back after.
 */
function Dialog({ title, onClose, extra, children }: Readonly<{ title: string; onClose: () => void; extra?: React.ReactNode; children: React.ReactNode }>) {
  const id = `trip-dialog-${title.replaceAll(/\W+/g, '-').toLowerCase()}`
  const ref = useRef<HTMLDialogElement>(null)
  const closeRef = useRef(onClose)
  useLayoutEffect(() => {
    closeRef.current = onClose
  }, [onClose])
  useLayoutEffect(() => {
    const d = ref.current
    if (!d) return
    d.showModal()
    // Escape closes the dialog itself; the app's own Escape (which leaves the Trip column on a desktop) must not hear it.
    const onKey = (e: KeyboardEvent) => e.key === 'Escape' && e.stopPropagation()
    const onClosed = () => closeRef.current()
    const onTap = (e: MouseEvent) => e.target === d && closeRef.current()
    d.addEventListener('keydown', onKey)
    d.addEventListener('close', onClosed)
    d.addEventListener('click', onTap)
    return () => {
      d.removeEventListener('keydown', onKey)
      d.removeEventListener('close', onClosed)
      d.removeEventListener('click', onTap)
      d.close()
    }
  }, [])
  return createPortal(
    <dialog ref={ref} className="overlay-center trip-dialog" aria-labelledby={id}>
      <div className="card picker-card">
        <div className="picker-head">
          <button className="btn small" onClick={onClose}>
            Cancel
          </button>
          <h2 id={id}>{title}</h2>
          <span className="dialog-extra">{extra}</span>
        </div>
        {children}
      </div>
    </dialog>,
    document.querySelector('.app') ?? document.body,
  )
}

/** Edits where the trip goes. Nothing changes until a place is chosen, so it can always be cancelled. */
export function EditTripDialog({ onClose }: Readonly<{ onClose: () => void }>) {
  const place = useApp((s) => s.place)
  const label = useApp((s) => s.placeLabel)
  const to = useApp((s) => s.journey.to)
  return (
    <Dialog
      title="Edit trip"
      onClose={onClose}
      extra={
        <button
          className="btn small danger"
          data-action="end-trip"
          onClick={() => {
            // Closed first: the panel shows the same shortcuts once the trip is gone.
            onClose()
            clearJourney()
          }}
        >
          End trip
        </button>
      }
    >
      <div className="trip-from">
        <small className="muted">From</small>
        <strong>{label ?? place?.name}</strong>
        <button
          className="btn small ghost"
          onClick={() => {
            onClose()
            store.set({ pickerOpen: true })
          }}
        >
          Change start
        </button>
      </div>
      <div className="journey-search">
        <PlaceSearch placeholder={to ? `To ${to.name}` : 'Destination'} autoFocus={false} onPick={(r) => setJourneyTo({ name: r.name, lngLat: r.lngLat, source: 'search' })} />
        <button
          className="btn small"
          onClick={() => {
            onClose()
            startPickOnMap()
          }}
        >
          🗺 Pick the destination on the map
        </button>
        <TripShortcuts />
      </div>
    </Dialog>
  )
}

/** The comparison is kept for 10 minutes per route, unless the chosen departure is not among its times. */
let kept: { key: string; at: number; hadAlerts: boolean; options: DepartureOption[] } | null = null

function toLocalInput(ms: number): string {
  const d = new Date(ms)
  const p = (n: number) => String(n).padStart(2, '0')
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}T${p(d.getHours())}:${p(d.getMinutes())}`
}

/** The same drive at other departure times: which is mildest, and what the chosen one is like next to them. */
export function CompareDialog({ route, onClose }: Readonly<{ route: RouteResult; onClose: () => void }>) {
  const chosen = useApp((s) => s.journey.departure)
  const hazards = useApp((s) => s.journey.hazards.data)
  const [state, setState] = useState<{ options: DepartureOption[] | null; error: string | null }>({ options: null, error: null })
  const [picking, setPicking] = useState(false)
  const [tries, setTries] = useState(0)
  const input = useRef<HTMLInputElement>(null)
  // The moment the dialog opened is its "now" (and the default of the time picker).
  const [opened] = useState(() => Date.now())
  const key = `${route.coords.length}:${route.distanceM}`

  useEffect(() => {
    const mine = chosen ?? opened
    if (kept?.key === key && Date.now() - kept.at < 600_000 && kept.hadAlerts === !!hazards && kept.options.some((o) => Math.abs(o.departure - mine) < 600_000)) {
      setState({ options: kept.options, error: null })
      return
    }
    const ctrl = new AbortController()
    setState({ options: null, error: null })
    fetchDepartureSamples(route, departureCandidates(opened, chosen), ctrl.signal)
      .then((list) => {
        if (ctrl.signal.aborted) return
        const options = list.map((x) => departureOption(x.samples, x.departure, x.arrival, hazards))
        kept = { key, at: Date.now(), hadAlerts: !!hazards, options }
        setState({ options, error: null })
      })
      .catch((e) => {
        if (!ctrl.signal.aborted) setState({ options: null, error: describeError(e) })
      })
    return () => ctrl.abort()
    // The alerts landing while the dialog is open re-checks the options against them.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key, !!hazards, tries])

  const { options, error } = state
  const mine = chosen ?? opened
  const isNow = (o: DepartureOption) => Math.abs(o.departure - opened) < 60_000
  const advice = options ? departureAdvice(options, mine, dayTime) : null
  return (
    <Dialog title="When to leave" onClose={onClose}>
      {error ? (
        <p className="err-text">
          Couldn't compare departure times: {error}{' '}
          <button className="btn small" onClick={() => setTries((n) => n + 1)}>
            Retry
          </button>
        </p>
      ) : null}
      {!error && !options && <Waiting text="Comparing departure times…" />}
      {!error && options && (
        <>
          {advice && <h3 className="compare-advice">{advice}</h3>}
          <ul className="compare-list">
            {options.map((o) => {
              const on = Math.abs(o.departure - mine) < 600_000
              return (
                <li key={o.departure}>
                  <button type="button" className={`compare-option ${on ? 'on' : ''}`} aria-pressed={on} onClick={() => setDeparture(isNow(o) ? null : o.departure)}>
                    <span className="compare-top">
                      <strong>
                        {isNow(o) ? 'Now' : dayTime(o.departure)}
                        {on ? <small className="muted"> · Chosen</small> : null}
                      </strong>
                      <small className="muted">Arrive {clock(o.arrival)}</small>
                    </span>
                    <DriveBar st={o.stretches} />
                    <span>{headline(o.stretches)}</span>
                    {o.alerts.map((a) => (
                      <small key={a.name} className="compare-alert">
                        ⚠ {a.name}
                      </small>
                    ))}
                  </button>
                </li>
              )
            })}
          </ul>
        </>
      )}
      {!picking ? (
        <button
          className="btn small"
          data-action="pick-time"
          onClick={() => {
            setPicking(true)
            setTimeout(() => input.current?.focus(), 50)
          }}
        >
          Pick another time
        </button>
      ) : (
        <label className="datetime-row">
          <small className="muted">Leave at (local time)</small>
          <input ref={input} type="datetime-local" className="text-input" defaultValue={toLocalInput(mine)} min={toLocalInput(opened - 3_600_000)} max={toLocalInput(opened + 6 * 86_400_000)} />
          <button
            className="btn small primary"
            onClick={() => {
              const t = Date.parse(input.current?.value ?? '')
              if (Number.isFinite(t)) setDeparture(t)
            }}
          >
            Leave at this time
          </button>
        </label>
      )}
      <small className="muted">Compared with the hourly forecast and the alerts in effect now. New alerts can still be issued.</small>
    </Dialog>
  )
}
