import { shortName } from '../lib/placeLink'
import { NoAlertZone, syncAlerts, zonesFor, type AlertPlace } from '../lib/push'
import { store, toast, writeList, type RecentPlace } from './store'

export const MAX_ALERT_PLACES = 8

async function apply(places: AlertPlace[], more: boolean) {
  await syncAlerts(places, more)
  writeList('stormscope.alertPlaces', places)
  try {
    localStorage.setItem('stormscope.alertMore', more ? '1' : '0')
  } catch {
    /* private mode: it holds for this visit */
  }
  store.set({ alertPlaces: places, alertMore: more })
}

/** Start notifications for a place: ask the browser's permission (once), find the place's NWS zones, tell the server. */
export async function followPlace(p: RecentPlace) {
  const { alertPlaces, alertMore } = store.get()
  if (alertPlaces.length >= MAX_ALERT_PLACES) return toast('Eight places get alerts; turn one off to add another', 'warn')
  try {
    const permission = Notification.permission === 'default' ? await Notification.requestPermission() : Notification.permission
    if (permission !== 'granted') return toast('Notifications are blocked for this site. Allow them in your browser’s site settings, then try again.', 'warn')
    const zones = await zonesFor(p.lngLat)
    await apply([...alertPlaces.filter((a) => a.name !== p.name), { name: p.name, lngLat: p.lngLat, zones }], alertMore)
    toast(`Alerts on for ${shortName(p.name)}`)
  } catch (e) {
    toast(e instanceof NoAlertZone ? 'Alert notifications cover US places only (they come from the National Weather Service)' : (e as Error).message || 'Could not turn alerts on', 'warn')
  }
}

export async function unfollowPlace(name: string) {
  const { alertPlaces, alertMore } = store.get()
  try {
    await apply(alertPlaces.filter((a) => a.name !== name), alertMore)
    toast(`Alerts off for ${shortName(name)}`)
  } catch (e) {
    toast((e as Error).message || 'Could not turn alerts off', 'warn')
  }
}

export async function setAlertMore(more: boolean) {
  try {
    await apply(store.get().alertPlaces, more)
  } catch (e) {
    toast((e as Error).message || 'Could not change the alert types', 'warn')
  }
}
