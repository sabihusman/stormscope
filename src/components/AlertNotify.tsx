import { useEffect, useState } from 'react'
import { shortName } from '../lib/placeLink'
import { pushConfig, pushSupport, type PushConfig } from '../lib/push'
import { followPlace, setAlertMore, unfollowPlace } from '../state/alerts'
import { useApp, type RecentPlace } from '../state/store'

/** The server's alert types once known; null while loading or when notifications are not set up on the server. */
function usePushConfig(): PushConfig | null {
  const [cfg, setCfg] = useState<PushConfig | null>(null)
  useEffect(() => {
    let live = true
    void pushConfig().then((c) => live && setCfg(c))
    return () => {
      live = false
    }
  }, [])
  return cfg
}

/** Beside "Save" and "Share link": alerts for the place on screen, on or off. Nothing where the server or the browser cannot do it. */
export function AlertPlaceButton({ place }: { place: RecentPlace }) {
  const cfg = usePushConfig()
  const followed = useApp((s) => s.alertPlaces.some((a) => a.name === place.name))
  const [busy, setBusy] = useState(false)
  if (!cfg) return null
  const support = pushSupport()
  if (support === 'none') return null
  if (support === 'install') return <small className="muted alert-install">To get alerts for {shortName(place.name)} on this iPhone or iPad, add StormScope to the Home Screen (Share, then Add to Home Screen) and open it from there.</small>
  const run = async () => {
    setBusy(true)
    await (followed ? unfollowPlace(place.name) : followPlace(place))
    setBusy(false)
  }
  return (
    <button type="button" className="btn small" aria-pressed={followed} data-action="alert-place" disabled={busy} onClick={() => void run()}>
      {followed ? `🔔 Alerts on: ${shortName(place.name)}` : `🔔 Alert me for ${shortName(place.name)}`}
    </button>
  )
}

/** Settings: which places get alerts, which alert types, what the server keeps, and one button to stop it all. */
export function AlertSettingsCard() {
  const cfg = usePushConfig()
  const places = useApp((s) => s.alertPlaces)
  const more = useApp((s) => s.alertMore)
  if (!cfg || pushSupport() === 'none') return null
  return (
    <div className="card alert-card">
      <div className="panel-title">
        <strong>Alert notifications</strong>
      </div>
      {pushSupport() === 'install' ? (
        <small className="muted">On an iPhone or iPad, notifications work only from the Home Screen app: tap Share, then Add to Home Screen, and open StormScope from there.</small>
      ) : places.length ? (
        <>
          <ul className="recent-settings">
            {places.map((p) => (
              <li key={p.name}>
                <span>{p.name}</span>
                <button className="btn small ghost" onClick={() => void unfollowPlace(p.name)} aria-label={`Stop alerts for ${shortName(p.name)}`}>
                  Stop ×
                </button>
              </li>
            ))}
          </ul>
          <label className="toggle-row">
            <input type="checkbox" checked={more} onChange={(e) => void setAlertMore(e.target.checked)} />
            <span>Also notify for watches and for flood and winter storm warnings</span>
          </label>
          <small className="muted">Always sent: {cfg.warnings.join(', ')}.</small>
        </>
      ) : (
        <small className="muted">Off. To get a notification when a warning is issued for a place, open the place picker and tap “Alert me”.</small>
      )}
      <small className="muted">
        These do not replace your phone’s emergency alerts or a weather radio: the service checks the National Weather Service every few minutes, so a notification can arrive minutes after a warning is issued, or not at all if the phone is offline.
      </small>
      <small className="muted">While alerts are on, StormScope’s server keeps this device’s push address and the weather-service zone codes (county-sized areas) of the places above. It keeps no names, no positions and no account. Stopping the last place deletes it.</small>
    </div>
  )
}
