import { NWS_URL } from '../api/nws'
import { fetchJSON, HttpError } from './fetch'
import type { LngLat } from './geo'

/**
 * Alert notifications on this device. The app asks the browser for a push address and hands it to the app's own
 * server (`/api/push/subscribe`) with the NWS zone codes of the places to follow. Place names and positions stay
 * here: the server gets the zone codes only (a county or forecast zone each).
 */
export interface AlertPlace {
  name: string
  lngLat: LngLat
  /** NWS zone codes covering the place: its county (IAC153) and its forecast zone (IAZ060). */
  zones: string[]
}
export interface PushConfig {
  key: string
  warnings: string[]
  more: string[]
}

/** 'ok': can subscribe here. 'install': an iPhone or iPad, which allows it only from the Home Screen app. 'none': not in this browser. */
export function pushSupport(): 'ok' | 'install' | 'none' {
  if ('serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window) return 'ok'
  const ios = /iPad|iPhone|iPod/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1)
  return ios && !matchMedia('(display-mode: standalone)').matches ? 'install' : 'none'
}

let configOnce: Promise<PushConfig | null> | null = null
/** The server's public key and alert types; null when the server is not set up for notifications (or is unreachable). */
export function pushConfig(): Promise<PushConfig | null> {
  configOnce ??= fetch('/api/push/config', { headers: { Accept: 'application/json' } })
    .then(async (r) => {
      if (!r.ok || !(r.headers.get('content-type') ?? '').includes('json')) return null
      const j = (await r.json()) as Partial<PushConfig>
      return typeof j.key === 'string' && Array.isArray(j.warnings) && Array.isArray(j.more) ? (j as PushConfig) : null
    })
    .catch(() => null)
  return configOnce
}

export class NoAlertZone extends Error {
  constructor() {
    super('No NWS zone for this place')
    this.name = 'NoAlertZone'
  }
}

/** The NWS zone codes for a point. Throws NoAlertZone outside NWS coverage (alerts are US only). */
export async function zonesFor(p: LngLat, signal?: AbortSignal): Promise<string[]> {
  let j: { properties: { county?: string | null; forecastZone?: string | null } }
  try {
    j = await fetchJSON(`${NWS_URL}/points/${p.lat.toFixed(4)},${p.lng.toFixed(4)}`, { headers: { Accept: 'application/geo+json' }, signal, timeoutMs: 15_000 })
  } catch (e) {
    if (e instanceof HttpError && (e.status === 404 || e.status === 400)) throw new NoAlertZone()
    throw e
  }
  const code = (url?: string | null) => /([A-Z]{2}[CZ]\d{3})$/.exec(url ?? '')?.[1]
  const zones = [code(j.properties.county), code(j.properties.forecastZone)].filter((z): z is string => !!z)
  if (!zones.length) throw new NoAlertZone()
  return zones
}

function keyBytes(base64url: string): Uint8Array<ArrayBuffer> {
  const s = atob(base64url.replace(/-/g, '+').replace(/_/g, '/'))
  const out = new Uint8Array(new ArrayBuffer(s.length))
  for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i)
  return out
}

async function registration(): Promise<ServiceWorkerRegistration> {
  return Promise.race([navigator.serviceWorker.ready, new Promise<never>((_, rej) => setTimeout(() => rej(new Error('The app is not ready for notifications yet. Reload and try again.')), 10_000))])
}

/** The names of the followed places, where the service worker can read them when a push arrives. */
async function rememberForWorker(places: AlertPlace[]) {
  try {
    const c = await caches.open('stormscope-alerts')
    await c.put('/__alert-places', new Response(JSON.stringify(places.map((p) => ({ name: p.name, zones: p.zones }))), { headers: { 'Content-Type': 'application/json' } }))
  } catch {
    /* without it a notification says "a place you follow" */
  }
}

/**
 * Make the server match this list: subscribe (or update) when it has places, remove the device when it is empty.
 * Throws with a message fit to show when the browser or the server refuses.
 */
export async function syncAlerts(places: AlertPlace[], more: boolean): Promise<void> {
  const reg = await registration()
  let sub = await reg.pushManager.getSubscription()
  if (!places.length) {
    await rememberForWorker([])
    if (!sub) return
    await fetch('/api/push/subscribe', { method: 'DELETE', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ endpoint: sub.endpoint }) }).catch(() => null)
    await sub.unsubscribe().catch(() => false)
    return
  }
  const cfg = await pushConfig()
  if (!cfg) throw new Error('Alert notifications are not available right now.')
  sub ??= await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: keyBytes(cfg.key) })
  const zones = [...new Set(places.flatMap((p) => p.zones))]
  const r = await fetch('/api/push/subscribe', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ subscription: sub.toJSON(), zones, more }) })
  if (!r.ok) throw new Error('The alert service did not accept the request. Try again in a minute.')
  await rememberForWorker(places)
}
