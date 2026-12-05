import type { LngLat } from './geo'

/**
 * A link that opens the app at a place: `?place=<lat>,<lng>&name=<short name>`. The coordinates are rounded to three
 * decimals (about 100 m), enough for a forecast and not a doorstep. Nothing is sent anywhere: the link is built on
 * the device and only shared when its owner taps Share.
 */
export function placeLink(p: { name: string; lngLat: LngLat }, base = location.origin + location.pathname): string {
  const q = new URLSearchParams({ place: `${p.lngLat.lat.toFixed(3)},${p.lngLat.lng.toFixed(3)}`, name: shortName(p.name) })
  return `${base}?${q.toString()}`
}

export const shortName = (name: string) => name.split(',')[0].trim()

/** Read a place link's query. Null unless it carries a valid latitude and longitude; the name is plain text, at most 60 characters. */
export function readPlaceLink(search: string): { name: string; lngLat: LngLat } | null {
  const q = new URLSearchParams(search)
  const m = /^(-?\d{1,2}(?:\.\d{1,6})?),(-?\d{1,3}(?:\.\d{1,6})?)$/.exec(q.get('place') ?? '')
  if (!m) return null
  const lat = Number(m[1])
  const lng = Number(m[2])
  if (!(Math.abs(lat) <= 90 && Math.abs(lng) <= 180)) return null
  const name = (q.get('name') ?? '').replace(/[\u0000-\u001f<>]/g, '').trim().slice(0, 60)
  return { name: name || `${lat.toFixed(2)}, ${lng.toFixed(2)}`, lngLat: { lat, lng } }
}

/** The current URL without the place link's parameters (so a reload does not undo a later change of place). */
export function withoutPlaceLink(href: string): string {
  const u = new URL(href)
  u.searchParams.delete('place')
  u.searchParams.delete('name')
  return u.pathname + u.search + u.hash
}
