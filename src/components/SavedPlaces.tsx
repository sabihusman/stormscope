import { placeLink, shortName } from '../lib/placeLink'
import { AlertPlaceButton } from './AlertNotify'
import { MAX_SAVED_PLACES, setPlace, toast, toggleSavedPlace, useApp, type RecentPlace } from '../state/store'

/** The current place as a list entry (its resolved label is its name), or null before a place is known by name. */
function useCurrent(): RecentPlace | null {
  const place = useApp((s) => s.place)
  const label = useApp((s) => s.placeLabel)
  if (!place) return null
  const name = label ?? place.name
  // "Your location" before its name resolves, or a bare map point: nothing worth keeping under that name yet.
  if (name === 'Your location' || name === 'Map point') return null
  return { name, lngLat: place.lngLat }
}

const switchTo = (p: RecentPlace) => setPlace({ name: p.name, lngLat: p.lngLat, source: 'search' }, p.name)

/** Send a place link through the device's share sheet, or copy it where there is none. */
export async function sharePlace(p: RecentPlace) {
  const url = placeLink(p)
  const title = `StormScope · ${shortName(p.name)}`
  try {
    if (navigator.share) {
      await navigator.share({ title, url })
      return
    }
    await navigator.clipboard.writeText(url)
    toast(`Link to ${shortName(p.name)} copied`)
  } catch (e) {
    // Closing the share sheet is not an error; a blocked clipboard is.
    if ((e as Error)?.name !== 'AbortError') toast('Could not share the link from this browser', 'warn')
  }
}

/** Under the place pill: the other kept places, one tap each. Nothing when none is kept. */
export function SavedSwitcher() {
  const saved = useApp((s) => s.savedPlaces)
  const current = useApp((s) => s.placeLabel ?? s.place?.name ?? null)
  const others = saved.filter((p) => p.name !== current)
  if (!others.length) return null
  return (
    <nav className="saved-switch" aria-label="Saved places">
      {others.map((p) => (
        <button key={p.name} type="button" className="saved-chip" onClick={() => switchTo(p)} aria-label={`Switch to ${p.name}`}>
          <span aria-hidden="true">★</span> {shortName(p.name)}
        </button>
      ))}
    </nav>
  )
}

/** Keep / stop keeping the current place, and share a link to it. */
export function CurrentPlaceActions() {
  const current = useCurrent()
  const saved = useApp((s) => s.savedPlaces)
  if (!current) return null
  const kept = saved.some((p) => p.name === current.name)
  const full = !kept && saved.length >= MAX_SAVED_PLACES
  return (
    <div className="place-actions">
      <button type="button" className="btn small" aria-pressed={kept} data-action="save-place" disabled={full} onClick={() => toggleSavedPlace(current)}>
        {kept ? `★ Saved: ${shortName(current.name)}` : `☆ Save ${shortName(current.name)}`}
      </button>
      <button type="button" className="btn small" data-action="share-place" onClick={() => void sharePlace(current)}>
        Share link
      </button>
      <AlertPlaceButton place={current} />
      {full && <small className="muted">Eight places are saved; remove one to save another.</small>}
    </div>
  )
}

/** The picker's row of kept places: a tap switches, the × removes. */
export function SavedRow() {
  const saved = useApp((s) => s.savedPlaces)
  if (!saved.length) return null
  return (
    <div className="recents-row saved-row">
      <small className="muted">Saved</small>
      <div className="chips">
        {saved.map((p) => (
          <span key={p.name} className="chip chip-removable">
            <button className="chip-main" onClick={() => switchTo(p)}>
              ★ {shortName(p.name)}
            </button>
            <button className="chip-x" onClick={() => toggleSavedPlace(p)} aria-label={`Remove ${shortName(p.name)} from saved places`}>
              ×
            </button>
          </span>
        ))}
      </div>
    </div>
  )
}

/** More → Saved places: keep the current place, share it, switch to a kept one or remove it. */
export function SavedPlacesPanel() {
  const saved = useApp((s) => s.savedPlaces)
  const current = useApp((s) => s.placeLabel ?? s.place?.name ?? null)
  return (
    <div className="panel">
      <CurrentPlaceActions />
      {saved.length ? (
        <ul className="saved-list">
          {saved.map((p) => (
            <li key={p.name} className="card">
              <button type="button" className="saved-main" onClick={() => switchTo(p)} aria-current={p.name === current ? 'true' : undefined}>
                <strong>{p.name}</strong>
                <small className="muted">{p.name === current ? 'Showing now' : 'Switch to this place'}</small>
              </button>
              <button type="button" className="btn small ghost" onClick={() => void sharePlace(p)} aria-label={`Share a link to ${shortName(p.name)}`}>
                Share
              </button>
              <button type="button" className="btn small ghost" onClick={() => toggleSavedPlace(p)} aria-label={`Remove ${shortName(p.name)} from saved places`}>
                Remove
              </button>
            </li>
          ))}
        </ul>
      ) : (
        <p className="muted">No saved places yet. Save the place you are looking at and it appears under the place name on every screen, one tap away.</p>
      )}
      <small className="muted">Saved places stay on this device. A shared link carries the place&apos;s name and its position to about 100 m, nothing else.</small>
    </div>
  )
}
