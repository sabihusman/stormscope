// Alert notifications, in the service worker (loaded by the generated worker through importScripts).
// The server sends { id, event, ends, zones }: no place name, because it does not know one. The names of the places
// this device follows are kept on the device, in the 'stormscope-alerts' cache, written by the app.
const PLACES_URL = '/__alert-places'

async function placeFor(zones) {
  try {
    const hit = await (await caches.open('stormscope-alerts')).match(PLACES_URL)
    const places = hit ? await hit.json() : []
    return places.find((p) => p.zones.some((z) => zones.includes(z))) ?? null
  } catch {
    return null
  }
}

/** "6:00 PM" today, "Thu 6:00 AM" on another day, the date from six days away: a bare time read as today. */
function when(ts) {
  const d = new Date(ts)
  const time = d.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })
  if (d.toDateString() === new Date().toDateString()) return time
  return `${Math.abs(ts - Date.now()) < 6 * 86400000 ? d.toLocaleDateString([], { weekday: 'short' }) : d.toLocaleDateString([], { month: 'short', day: 'numeric' })} ${time}`
}

self.addEventListener('push', (event) => {
  let d = {}
  try {
    d = event.data.json()
  } catch {
    /* an empty push still has to show something */
  }
  const zones = Array.isArray(d.zones) ? d.zones : []
  event.waitUntil(
    placeFor(zones).then((place) => {
      const until = d.ends ? ` until ${when(d.ends)}` : ''
      const where = place ? place.name.split(',')[0].trim() : 'a place you follow'
      return self.registration.showNotification(d.event || 'Weather alert', {
        body: `For ${where}${until}. Open StormScope for the details.`,
        tag: d.id || 'stormscope-alert',
        icon: '/icons/icon-192.png',
        badge: '/icons/icon-192.png',
        data: { zone: zones[0] ?? '' },
      })
    }),
  )
})

self.addEventListener('notificationclick', (event) => {
  event.notification.close()
  const zone = event.notification.data?.zone ?? ''
  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((list) => {
      const open = list.find((c) => 'focus' in c)
      if (open) {
        open.postMessage({ type: 'stormscope-alert', zone })
        return open.focus()
      }
      return self.clients.openWindow(`/?alert=${encodeURIComponent(zone)}`)
    }),
  )
})
