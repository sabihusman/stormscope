// Alert notifications in the app (the server's logic is in push-service-check.mjs).
//  - With no alert service behind the app, no notification control shows anywhere.
//  - With one: the picker offers "Alert me for <place>"; a tap asks permission, subscribes and sends the server the
//    push subscription and the place's NWS zone codes, and no name or position; Settings lists the place, says what
//    the server keeps and that this does not replace emergency alerts; the wider set of alert types is a choice;
//    Stop removes the device from the server.
//  - A blocked permission sends nothing. A place outside the US is refused with the reason.
//  - A tapped notification (?alert=<zone>) opens the place it was for. Forget removes the device from the server.
//  - The built service worker loads the push handler, and a push shows a notification naming the place.
// The browser's push service is never contacted: the test stands in for PushManager and for /api/push/*.
//   node scripts/alerts-check.mjs [base-url] [shots-dir] [--mock]
import { chromium } from 'playwright'
import { trackTraffic } from './lib/qa-budget.mjs'
import { suite } from './lib/suite.mjs'
import { installMocks } from './lib/mock-server.mjs'
import { allowLocation, openMore } from './lib/ui.mjs'

const { MOCK, BASE, OUT, check, finish } = suite('alerts-check.mjs', 'e2e-shots/alerts')
const FOCUS = { lat: 41.673, lng: -93.698 }
const KEY = 'A'.repeat(87)
const CONFIG = { key: KEY, warnings: ['Tornado Warning', 'Severe Thunderstorm Warning', 'Flash Flood Warning'], more: ['Tornado Watch', 'Flood Watch'] }
const browser = await chromium.launch({ args: ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'] })
const waitFor = async (page, fn, arg, ms = 30000) => page.waitForFunction(fn, arg, { timeout: ms }).then(() => true).catch(() => false)
const followed = (page) => page.evaluate(() => JSON.parse(localStorage.getItem('stormscope.alertPlaces') ?? '[]'))
const toastText = (page) => page.evaluate(() => window.__store.get().toast?.text ?? '')

/** A session. `service`: the alert service answers. `permission`: what the browser says when asked. `seed`: localStorage before the app starts. */
async function session({ service = true, permission = 'granted', geo = true, path = '', seed = null, mocks = {} } = {}) {
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true, permissions: ['notifications', ...(geo ? ['geolocation'] : [])], ...(geo ? { geolocation: { latitude: FOCUS.lat, longitude: FOCUS.lng } } : {}) })
  await ctx.addInitScript(({ permission, seed }) => {
    if (seed && !localStorage.getItem('__seeded')) {
      for (const [k, v] of Object.entries(seed)) localStorage.setItem(k, v)
      localStorage.setItem('__seeded', '1')
    }
    // The browser's permission prompt and its push service, stood in for.
    let state = localStorage.getItem('__perm') ?? 'default'
    Object.defineProperty(Notification, 'permission', { get: () => state })
    Notification.requestPermission = async () => { window.__asked = (window.__asked ?? 0) + 1; state = permission; localStorage.setItem('__perm', state); return state }
    const fake = {
      endpoint: 'https://fcm.googleapis.com/fcm/send/test-device',
      toJSON() { return { endpoint: this.endpoint, expirationTime: null, keys: { p256dh: 'B'.repeat(87), auth: 'a'.repeat(22) } } },
      async unsubscribe() { localStorage.removeItem('__sub'); return true },
    }
    PushManager.prototype.subscribe = async function (o) { window.__subscribeOpts = { userVisibleOnly: o.userVisibleOnly, keyBytes: o.applicationServerKey.byteLength }; localStorage.setItem('__sub', '1'); return fake }
    PushManager.prototype.getSubscription = async () => (localStorage.getItem('__sub') ? fake : null)
  }, { permission, seed })
  const page = await ctx.newPage()
  const done = trackTraffic(page, 'alerts-check.mjs')
  if (MOCK) await installMocks(ctx, mocks)
  const calls = []
  if (service) {
    await ctx.route('**/api/push/config', (route) => route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(CONFIG) }))
    await ctx.route('**/api/push/subscribe', (route, req) => { calls.push({ method: req.method(), body: JSON.parse(req.postData() ?? '{}') }); return route.fulfill({ status: 200, contentType: 'application/json', body: '{"ok":true}' }) })
  }
  await page.goto(BASE + path, { waitUntil: 'load' })
  return { ctx, page, done, calls }
}
const ready = (page) => waitFor(page, () => window.__store?.get().conditions.state === 'ready')
const named = (page) => waitFor(page, () => { const s = window.__store.get(); return !!s.placeLabel && s.placeLabel !== 'Your location' })
const openPicker = async (page) => { await page.getByRole('button', { name: 'Change place' }).first().click(); await page.waitForTimeout(300) }
const closePicker = (page) => page.getByRole('dialog').getByRole('button', { name: 'Close' }).click()

// ---- 1. No alert service: nothing shows ----
{
  const { ctx, page, done } = await session({ service: false })
  await allowLocation(page)
  await ready(page)
  await named(page)
  await openPicker(page)
  const inPicker = await page.locator('[data-action="alert-place"]').count()
  const saveThere = await page.locator('[data-action="save-place"]').count()
  await closePicker(page)
  await openMore(page, 'Settings')
  check('With no alert service behind the app, neither the picker nor Settings shows a notification control', inPicker === 0 && saveThere === 1 && (await page.locator('.alert-card').count()) === 0)
  done()
  await ctx.close()
}

// ---- 2. Turn alerts on for a place, change the types, stop ----
{
  const { ctx, page, done, calls } = await session()
  await allowLocation(page)
  await ready(page)
  await named(page)
  const home = await page.evaluate(() => window.__store.get().placeLabel)
  const short = home.split(',')[0].trim()
  await openPicker(page)
  const btn = page.locator('[data-action="alert-place"]')
  await btn.waitFor({ timeout: 10000 }).catch(() => {})
  const before = { n: await btn.count(), text: await btn.innerText().catch(() => ''), pressed: await btn.getAttribute('aria-pressed').catch(() => null), h: (await btn.boundingBox().catch(() => null))?.height }
  check('The picker offers "Alert me for <place>", not pressed, at least 44 px tall; nothing was asked or sent before a tap', before.n === 1 && before.text.includes(`Alert me for ${short}`) && before.pressed === 'false' && before.h >= 44 && calls.length === 0 && !(await page.evaluate(() => window.__asked)), JSON.stringify(before))
  await page.screenshot({ path: `${OUT}/picker.png` })
  await btn.click()
  await waitFor(page, () => document.querySelector('[data-action="alert-place"]')?.getAttribute('aria-pressed') === 'true', null, 20000)
  const post = calls[0]
  const opts = await page.evaluate(() => ({ asked: window.__asked, sub: window.__subscribeOpts }))
  check('A tap asks the browser for permission once and subscribes with the server\'s key (65 bytes, user-visible only)', opts.asked === 1 && opts.sub?.userVisibleOnly === true && opts.sub?.keyBytes === 65, JSON.stringify(opts))
  check('The server is sent the push subscription, the place\'s county and forecast zone codes and the "more" choice: no name, no position', calls.length === 1 && post.method === 'POST' && JSON.stringify(Object.keys(post.body).sort()) === '["more","subscription","zones"]' && post.body.zones.join() === 'IAC153,IAZ060' && post.body.more === false && post.body.subscription.endpoint.startsWith('https://fcm.googleapis.com/') && !JSON.stringify(post.body).includes(short), JSON.stringify(post?.body).slice(0, 260))
  const kept = await followed(page)
  check('The button reads "Alerts on" and is pressed; the place and its zones are kept on the device', (await btn.innerText()).includes(`Alerts on: ${short}`) && kept.length === 1 && kept[0].name === home && kept[0].zones.join() === 'IAC153,IAZ060', JSON.stringify(kept))
  const forWorker = await page.evaluate(async () => (await (await caches.open('stormscope-alerts')).match('/__alert-places'))?.json())
  check('The place\'s name is left where the service worker can read it (on the device)', forWorker?.length === 1 && forWorker[0].name === home && forWorker[0].zones.length === 2, JSON.stringify(forWorker))
  await closePicker(page)

  await openMore(page, 'Settings')
  const card = page.locator('.alert-card')
  const text = await card.innerText()
  check('Settings lists the place, the alert types always sent, what the server keeps, and says this does not replace emergency alerts', text.includes(home) && text.includes('Tornado Warning') && /do not replace your phone’s emergency alerts/.test(text) && /keeps no names, no positions and no account/.test(text), text.replace(/\n/g, ' | ').slice(0, 200))
  const small = await card.locator('button:visible, label:visible').evaluateAll((els) => els.map((el) => ({ t: el.textContent.trim().slice(0, 20), h: Math.round(el.getBoundingClientRect().height) })).filter((b) => b.h < 44))
  check('Every control on the card is at least 44 px tall', small.length === 0, JSON.stringify(small))
  await page.screenshot({ path: `${OUT}/settings.png` })
  await card.getByRole('checkbox').click() // the box turns on once the server has accepted the change
  await waitFor(page, () => window.__store.get().alertMore === true, null, 10000)
  check('Choosing watches and the wider warnings sends the same zones with "more" on, and is kept on the device', calls.length === 2 && calls[1].method === 'POST' && calls[1].body.more === true && calls[1].body.zones.join() === 'IAC153,IAZ060' && (await page.evaluate(() => localStorage.getItem('stormscope.alertMore'))) === '1', JSON.stringify(calls[1]?.body).slice(0, 160))

  await page.reload({ waitUntil: 'load' })
  await ready(page)
  await openMore(page, 'Settings')
  check('After a reload the place is still listed and the choice still on, with nothing sent again', (await card.innerText()).includes(home) && (await card.getByRole('checkbox').isChecked()) && calls.length === 2)

  await card.getByRole('button', { name: /Stop alerts for/ }).click()
  await waitFor(page, () => window.__store.get().alertPlaces.length === 0, null, 10000)
  const del = calls[2]
  check('Stop removes the device from the server (DELETE with its push address) and the place from the device; the card reads Off', calls.length === 3 && del.method === 'DELETE' && del.body.endpoint === 'https://fcm.googleapis.com/fcm/send/test-device' && (await followed(page)).length === 0 && (await page.evaluate(() => localStorage.getItem('__sub'))) === null && /^Off\./m.test(await card.innerText()), JSON.stringify(del))
  done()
  await ctx.close()
}

// ---- 3. Permission blocked; a place outside the US ----
{
  const { ctx, page, done, calls } = await session({ permission: 'denied' })
  await allowLocation(page)
  await ready(page)
  await named(page)
  await openPicker(page)
  await page.locator('[data-action="alert-place"]').click()
  await page.waitForTimeout(600)
  check('With notifications blocked, nothing is sent and the app says how to allow them', calls.length === 0 && (await followed(page)).length === 0 && /blocked for this site/.test(await toastText(page)), await toastText(page))
  done()
  await ctx.close()
}
if (MOCK) {
  // The mocked weather service answers 404 for /points, as it does outside the US.
  const { ctx, page, done, calls } = await session({ mocks: { failHosts: ['api.weather.gov'], failStatus: 404 } })
  await allowLocation(page)
  await ready(page)
  await named(page)
  await openPicker(page)
  await page.locator('[data-action="alert-place"]').click()
  await waitFor(page, () => /US places only/.test(window.__store.get().toast?.text ?? ''), null, 20000)
  check('A place the weather service does not cover is refused with the reason, and nothing is sent', calls.length === 0 && (await followed(page)).length === 0 && /US places only/.test(await toastText(page)), await toastText(page))
  done()
  await ctx.close()
}

// ---- 4. A tapped notification opens its place; Forget removes the device ----
{
  const place = { name: 'Ames, Iowa', lngLat: { lat: 42.031, lng: -93.632 }, zones: ['IAC169', 'IAZ048'] }
  const { ctx, page, done, calls } = await session({ geo: false, path: '?alert=IAZ048', seed: { 'stormscope.alertPlaces': JSON.stringify([place]), __sub: '1', __perm: 'granted' } })
  await ready(page)
  const s = await page.evaluate(() => ({ name: window.__store.get().place?.name ?? null, lat: window.__store.get().place?.lngLat.lat, screen: window.__store.get().screen, url: location.search }))
  check('Opened from a notification (?alert=<zone>), the app shows the followed place for that zone on Now, and the parameter leaves the address bar', s.name === place.name && Math.abs(s.lat - place.lngLat.lat) < 1e-6 && s.screen === 'now' && !/alert=/.test(s.url), JSON.stringify(s))
  await page.getByRole('button', { name: 'More', exact: true }).click()
  await page.waitForTimeout(300)
  await page.getByRole('button', { name: 'Forget my location and recent places' }).click()
  await page.getByRole('button', { name: 'Forget', exact: true }).click()
  await waitFor(page, () => localStorage.getItem('__sub') === null, null, 10000)
  check('Forget removes the device from the server and the followed places from the device', calls.length === 1 && calls[0].method === 'DELETE' && (await followed(page)).length === 0, JSON.stringify(calls))
  done()
  await ctx.close()
}

// ---- 5. The service worker ----
{
  const place = { name: 'Ames, Iowa', lngLat: { lat: 42.031, lng: -93.632 }, zones: ['IAC169', 'IAZ048'] }
  const { ctx, page, done } = await session({ geo: false, seed: { 'stormscope.place': JSON.stringify({ name: place.name, lngLat: place.lngLat, source: 'search', label: place.name }) } })
  await ready(page)
  const sw = await page.evaluate(async () => { const reg = await Promise.race([navigator.serviceWorker.ready, new Promise((r) => setTimeout(() => r(null), 20000))]); return reg ? (await (await fetch(reg.active.scriptURL)).text()) : null })
  check('The built service worker loads the push handler', !!sw && /importScripts\(\s*["']push-sw\.js["']/.test(sw), sw ? `${sw.length} chars` : 'no service worker')
  const worker = ctx.serviceWorkers()[0]
  if (worker) {
    const ends = Date.now() + 45 * 60_000
    const shown = await worker.evaluate(async ({ place, ends }) => {
      await (await caches.open('stormscope-alerts')).put('/__alert-places', new Response(JSON.stringify([{ name: place.name, zones: place.zones }])))
      // Headless Chromium refuses to show notifications whatever the permission, so the test records what the
      // handler asks the browser to show.
      const asked = []
      self.registration.showNotification = async (title, o) => { asked.push({ title, body: o.body, tag: o.tag, zone: o.data?.zone }) }
      const ev = new PushEvent('push', { data: JSON.stringify({ id: 'urn:oid:test', event: 'Tornado Warning', ends, zones: ['IAZ048'] }) })
      const waits = []
      ev.waitUntil = (p) => waits.push(p)
      self.dispatchEvent(ev)
      await Promise.all(waits)
      return asked
    }, { place, ends }).catch((e) => ({ error: String(e) }))
    const n = Array.isArray(shown) ? shown[0] : null
    check('On a push the worker asks for a notification titled with the alert type, naming the place from the device and when it ends (with the day when that is not today)', !!n && n.title === 'Tornado Warning' && /^For Ames until (?:[A-Z][a-z]{2} )?\d/.test(n.body) && n.tag === 'urn:oid:test' && n.zone === 'IAZ048', JSON.stringify(shown))
  } else check('On a push the worker asks for a notification titled with the alert type, naming the place from the device and when it ends (with the day when that is not today)', false, 'no service worker in the context')
  done()
  await ctx.close()
}

await browser.close()
finish()
