import { shortName } from '../lib/placeLink'
import { MAX_SAVED_TRIPS, openSavedTrip, removeRecentDest, setJourneyTo, toggleSavedTrip, tripKey, useApp, type SavedTrip } from '../state/store'

/** Before a destination is chosen: the kept trips and the last destinations, one tap each. */
export function TripShortcuts() {
  const trips = useApp((s) => s.savedTrips)
  const dests = useApp((s) => s.recentDests)
  if (!trips.length && !dests.length) return null
  return (
    <div className="trip-shortcuts">
      {trips.length > 0 && (
        <div className="recents-row">
          <small className="muted">Saved trips</small>
          <ul className="saved-list trips">
            {trips.map((t) => (
              <li key={tripKey(t)} className="card">
                <button type="button" className="saved-main" onClick={() => openSavedTrip(t)} aria-label={`Plan ${shortName(t.from.name)} to ${shortName(t.to.name)}`}>
                  <strong>
                    {shortName(t.from.name)} → {shortName(t.to.name)}
                  </strong>
                </button>
                <button type="button" className="btn small ghost" onClick={() => toggleSavedTrip(t)} aria-label={`Remove the saved trip ${shortName(t.from.name)} to ${shortName(t.to.name)}`}>
                  Remove
                </button>
              </li>
            ))}
          </ul>
        </div>
      )}
      {dests.length > 0 && (
        <div className="recents-row">
          <small className="muted">Recent destinations</small>
          <div className="chips">
            {dests.map((d) => (
              <span key={d.name} className="chip chip-removable">
                <button className="chip-main" onClick={() => setJourneyTo({ name: d.name, lngLat: d.lngLat, source: 'search' })}>
                  {shortName(d.name)}
                </button>
                <button className="chip-x" onClick={() => removeRecentDest(d.name)} aria-label={`Remove ${shortName(d.name)} from recent destinations`}>
                  ×
                </button>
              </span>
            ))}
          </div>
        </div>
      )}
    </div>
  )
}

/** With a destination chosen: keep this trip (its start and its end) or stop keeping it. */
export function SaveTripButton() {
  const place = useApp((s) => s.place)
  const label = useApp((s) => s.placeLabel)
  const to = useApp((s) => s.journey.to)
  const trips = useApp((s) => s.savedTrips)
  const replay = useApp((s) => !!s.replay)
  if (!place || !to || replay) return null
  const from = { name: label ?? place.name, lngLat: place.lngLat }
  const trip: SavedTrip = { from, to: { name: to.name, lngLat: to.lngLat } }
  const kept = trips.some((t) => tripKey(t) === tripKey(trip))
  return (
    <button type="button" className="btn small" aria-pressed={kept} data-action="save-trip" disabled={!kept && trips.length >= MAX_SAVED_TRIPS} onClick={() => toggleSavedTrip(trip)}>
      {kept ? '★ Trip saved' : '☆ Save trip'}
    </button>
  )
}
