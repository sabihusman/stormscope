import { useState } from 'react'
import { useNow } from '../hooks/useMisc'
import { Credits } from './Credits'
import { T } from '../lib/temps'
import { timeAgo } from '../lib/time'
import { currentUsgsOnly, reportingNoaa } from '../lib/rivers'
import { forgetPlaces, store, useApp, type MorePage } from '../state/store'
import { ErrorBoundary } from './ErrorBoundary'
import { FloodPanel, RiversPanel, SettingsPanel, SourcesPanel, StationPanel } from './Panels'
import { HelpContent } from './Help'
import { useNowSources } from '../hooks/useFreshness'
import { nowCheckedLine } from '../lib/freshness'
import { PlaceRow } from './PlaceRow'
import { SavedPlacesPanel } from './SavedPlaces'

const PAGES: { id: MorePage; icon: string; title: string }[] = [
  { id: 'flood', icon: '🌊', title: 'Flood risk' },
  { id: 'rivers', icon: '📈', title: 'Rivers & gauges' },
  { id: 'station', icon: '🌡', title: 'Station observations' },
  { id: 'places', icon: '★', title: 'Saved places' },
  { id: 'settings', icon: '⚙', title: 'Settings' },
  { id: 'sources', icon: 'ℹ', title: 'Data sources & freshness' },
  { id: 'help', icon: '?', title: 'What am I looking at?' },
  { id: 'about', icon: '©', title: 'About / Credits' },
]

/** More: reference views for the place, each a page with the place row on top. */
export function MoreScreen() {
  const page = useApp((s) => s.morePage)
  if (!page) return <MoreList />
  const meta = PAGES.find((p) => p.id === page)!
  return (
    <section className="screen more" aria-label={meta.title}>
      <div className="screen-head">
        <button className="btn small ghost" onClick={() => store.set({ morePage: null })} aria-label="Back to More">
          ‹ More
        </button>
        <h2>{meta.title}</h2>
      </div>
      {page !== 'places' && page !== 'settings' && page !== 'sources' && page !== 'help' && page !== 'about' && <PlaceRow />}
      <ErrorBoundary key={page} kind="panel" name={meta.title}>
        <div className="page-body">
          {page === 'flood' && <FloodPanel />}
          {page === 'rivers' && <RiversPanel />}
          {page === 'station' && <StationPanel />}
          {page === 'places' && <SavedPlacesPanel />}
          {page === 'settings' && <SettingsPanel />}
          {page === 'sources' && <SourcesPanel />}
          {page === 'help' && <HelpContent />}
          {page === 'about' && <AboutPanel />}
        </div>
      </ErrorBoundary>
    </section>
  )
}

function MoreList() {
  const rivers = useApp((s) => s.rivers)
  const station = useApp((s) => s.station)
  const units = useApp((s) => s.units)
  const temps = useApp((s) => s.temps)
  const mode = useApp((s) => s.mode)
  const savedCount = useApp((s) => s.savedPlaces.length)
  const now = useNow()
  // The same NOAA count as the Now tile (the page itself lists the USGS-only sites as well).
  const tier = useApp((s) => s.riversTier)
  const noaa = rivers.data ? reportingNoaa(rivers.data, now) : null
  const high = noaa?.filter((g) => g.riskLevel === 'high' || g.riskLevel === 'flooding').length ?? 0
  const usgs = tier === 'full' ? currentUsgsOnly(rivers.data, now).length : 0
  const usgsNote = usgs ? ` (+${usgs} USGS on the Rivers page)` : ''
  // The same line as the status row at the top of Now, from the same sources and clock.
  const checked = nowCheckedLine(useNowSources(), now)
  const sub: Record<NonNullable<MorePage>, string> = {
    flood: 'Screening for a place: rain + terrain + drainage',
    rivers: noaa ? (high ? `${high} of ${noaa.length} reporting NOAA gauges high${usgsNote}` : `${noaa.length} NOAA gauges reporting${usgsNote}`) : rivers.state === 'loading' ? 'Loading gauges…' : 'Gauges and flood stages nearby',
    station: station.data ? `${station.data.name} · ${timeAgo(station.data.observedAt, now)}` : station.state === 'loading' ? 'Loading station…' : 'not loaded',
    places: savedCount ? `${savedCount} saved · switch, share or remove` : 'Keep places and switch between them in one tap',
    settings: `Mode: ${mode === 'lite' ? 'Lite' : 'Full'} · ${units === 'imperial' ? 'Imperial' : 'Metric'} · ${T.name(temps)} · saved place`,
    sources: `${checked ? `${checked} · ` : ''}when each source was last fetched`,
    help: 'River gauge colours, wind streaks, air-quality discs',
    about: 'Map and data sources, with credits',
  }
  return (
    <section className="screen more" aria-label="More">
      <div className="screen-head">
        <h2>More</h2>
      </div>
      <ul className="more-list">
        {PAGES.map((p) => (
          <li key={p.id}>
            <button className="card more-row" onClick={() => store.set({ morePage: p.id })}>
              <span className="more-icon" aria-hidden="true">
                {p.icon}
              </span>
              <span className="more-main">
                <strong>{p.title}</strong>
                <small className="muted">{sub[p.id!]}</small>
              </span>
              <span className="muted" aria-hidden="true">
                ›
              </span>
            </button>
          </li>
        ))}
      </ul>
      <ForgetRow />
    </section>
  )
}

/** Forget the saved place and the recent places on this device, with a short confirm step. */
function ForgetRow() {
  const [confirming, setConfirming] = useState(false)
  const hasAny = useApp((s) => !!s.place || s.recentPlaces.length > 0 || s.savedPlaces.length > 0 || s.savedTrips.length > 0 || s.recentDests.length > 0)
  if (!hasAny) return null
  return (
    <div className={`forget-row ${confirming ? 'card' : ''}`} role="group" aria-label="Forget my location and recent places">
      {confirming ? (
        <>
          <p className="muted">Forget the saved place, the saved places and trips and the recent places on this device? Units, layers and other settings stay. Your browser's own location permission is not changed.</p>
          <div className="prompt-actions row">
            <button className="btn danger" onClick={forgetPlaces}>
              Forget
            </button>
            <button className="btn" onClick={() => setConfirming(false)}>
              Cancel
            </button>
          </div>
        </>
      ) : (
        // A quiet link at the foot of the list, in a warning colour: it clears data, so it must not look like the
        // rows above it or be the most prominent thing on the page. It still asks before clearing anything.
        <button className="forget-link" onClick={() => setConfirming(true)}>
          Forget my location and recent places
        </button>
      )}
    </div>
  )
}

/** About / Credits: what StormScope is and every source it draws on. */
function AboutPanel() {
  return (
    <div className="card">
      <p className="muted">StormScope shows measured and forecast weather, water and air data from the public services below. Map data © OpenStreetMap contributors.</p>
      <Credits />
    </div>
  )
}
