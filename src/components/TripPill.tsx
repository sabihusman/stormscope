import { shortName } from '../lib/placeLink'
import { effectiveCondition } from '../lib/roadIce'
import { headline, stretches } from '../lib/tripStory'
import { go, store, useApp } from '../state/store'

/** On the map while the trip's route shows (phones): what the trip is like, the way back to it, and a × that takes the route off the map. */
export function TripPill() {
  const j = useApp((s) => s.journey)
  const temps = useApp((s) => s.temps)
  const w = j.weather.data
  if (!j.to || !w) return null
  const road = new Map((j.road.data?.samples ?? []).map((r) => [r.idx, r]))
  // Weather loaded for another departure is not this trip's answer.
  const shift = (j.departure ?? Date.now()) - w.departureMs
  const outdated = Math.abs(shift) > 15 * 60_000 && !(j.departure == null && shift > 0)
  const line = outdated ? 'Not updated for the new time yet' : headline(stretches(w.samples, w.samples.map((s) => effectiveCondition(s, road.get(s.idx), temps))))
  return (
    <div className="trip-pill card">
      <button type="button" className="trip-pill-main" onClick={() => go('trip')} aria-label={`Trip to ${shortName(j.to.name)}. ${line ?? ''}. Back to the trip`}>
        <span aria-hidden="true">🚗</span>
        <span className="trip-pill-text">
          <strong>Trip to {shortName(j.to.name)}</strong>
          {line && <small className="muted">{line}</small>}
        </span>
      </button>
      <button type="button" className="trip-pill-x" onClick={() => store.set({ routeOnMap: false })} aria-label="Take the route off the map">
        <span aria-hidden="true">×</span>
      </button>
    </div>
  )
}
