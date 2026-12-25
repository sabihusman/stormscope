// "All clear for now." may be said only when the official alerts were checked and there are none. Mocked only (390 px
// phone), always with a dry forecast: the alert service answers, fails, hangs, fails later, fails after a change of
// place, and fails behind the offline worker once it has kept a good answer. Outside the US there is nothing to check.
//   node scripts/allclear-check.mjs [base-url] [shots-dir] [--mock]
import { chromium } from 'playwright'
import { mkdirSync } from 'node:fs'
import { assertBudget, trackTraffic } from './lib/qa-budget.mjs'
import { installMocks } from './lib/mock-server.mjs'

const argv = process.argv.slice(2)
if (!argv.includes('--mock')) {
  console.log('SKIP  allclear-check.mjs: mocked only (the alert service is made to fail)')
  process.exit(3)
}
assertBudget('allclear-check.mjs (mock)')
const positional = argv.filter((a) => !a.startsWith('--'))
const BASE = positional[0] || 'http://localhost:4173/'
const OUT = positional[1] || 'e2e-shots/allclear'
mkdirSync(OUT, { recursive: true })
const results = []
const check = (name, ok, ev = '') => {
  results.push(ok)
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${ev ? '  — ' + ev : ''}`)
}
const HOME = { name: 'Johnston, Iowa', lngLat: { lng: -93.698, lat: 41.673 }, source: 'search' }
const AMES = { name: 'Ames, Iowa', lngLat: { lng: -93.62, lat: 42.03 }, source: 'search' }
const LONDON = { name: 'London', lngLat: { lng: -0.128, lat: 51.507 }, source: 'search' }
const CORS = { 'access-control-allow-origin': '*' }

const dry = (j) => {
  j.current.precipitation = 0
  j.current.weather_code = 1
  j.hourly.precipitation.fill(0)
  j.hourly.precipitation_probability.fill(5)
  j.hourly.weather_code.fill(1)
}
const browser = await chromium.launch({ args: ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'] })

/** Opens the app at `place`; `service.mode` says how the alert service behaves, and can be changed as the case goes. */
async function open(name, place, mode, worker = false) {
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true, serviceWorkers: worker ? 'allow' : 'block' })
  const page = await ctx.newPage()
  const done = trackTraffic(page, `allclear-check.mjs ${name} (mock)`)
  await installMocks(ctx, { editForecast: (j) => { if (j.current && j.hourly?.precipitation_probability) dry(j) } })
  const service = { mode }
  await ctx.route((u) => u.host === 'api.weather.gov' && u.pathname.startsWith('/alerts/active'), (route) => {
    if (service.mode === 'fail') return route.fulfill({ status: 500, contentType: 'application/json', headers: CORS, body: '{}' })
    if (service.mode === 'hang') return undefined
    if (service.mode === 'drop') return route.abort('connectionfailed')
    return route.fallback()
  })
  const url = `${BASE}?place=${place.lngLat.lat},${place.lngLat.lng}&name=${encodeURIComponent(place.name)}`
  await page.goto(url, { waitUntil: 'load' })
  const wait = (fn, arg, ms = 25_000) => page.waitForFunction(fn, arg, { timeout: ms }).then(() => true, () => false)
  await wait(() => window.__store?.get().conditions.data && document.querySelector('.now-summary:not(.placeholder)'))
  const read = async () => {
    await page.waitForTimeout(400)
    return page.evaluate(() => {
      const el = document.querySelector('.now-summary')
      return { text: el?.textContent ?? '', green: !!el?.classList.contains('green'), row: document.querySelector('.status-row, .now-card.alerts')?.textContent ?? '', tick: !!document.querySelector('.status-row.ok') }
    })
  }
  const end = async () => { await page.screenshot({ path: `${OUT}/${name}.png` }); done(); await ctx.unrouteAll({ behavior: 'ignoreErrors' }); await ctx.close() }
  return { page, service, wait, read, end, url }
}
const settled = () => { const a = window.__store.get().alerts; return a.state === 'ready' || a.state === 'error' }
const refresh = (page) => page.evaluate(() => window.__store.set((s) => ({ refreshNonce: s.refreshNonce + 1 })))
const failedNow = () => !!window.__store.get().alerts.error
const allClear = (r) => r.green || /All clear/.test(r.text)
const says = (r) => `"${r.text}" | ${r.row}`

const cases = [
  async () => {
    const c = await open('checked', HOME, 'ok')
    await c.wait(settled)
    const a = await c.read()
    check('Alerts checked, none, and no rain: "All clear for now."', a.green && /All clear for now\. No rain now/.test(a.text), says(a))
    c.service.mode = 'fail'
    await refresh(c.page)
    await c.wait(failedNow)
    const b = await c.read()
    check('A later check fails: no longer an all-clear, and no green tick beside "No active NWS alerts"', !allClear(b) && !b.tick && /couldn't be checked\. This is not an all-clear/.test(b.text) && /last refresh failed/.test(b.row), says(b))
    c.service.mode = 'ok'
    await refresh(c.page)
    await c.wait(() => !window.__store.get().alerts.error)
    const d = await c.read()
    check('The next good check brings "All clear" back', d.green && d.tick, says(d))
    await c.end()
  },
  async () => {
    const c = await open('failed', HOME, 'fail')
    await c.wait(failedNow)
    const a = await c.read()
    check('The first check fails: says the alerts could not be checked', !allClear(a) && /No rain expected, but official alerts couldn't be checked/.test(a.text), says(a))
    await c.end()
  },
  async () => {
    const c = await open('checking', HOME, 'hang')
    const a = await c.read()
    check('Still waiting for the alert service: says it is checking', !allClear(a) && /Checking official alerts/.test(a.text), says(a))
    await c.end()
  },
  async () => {
    const c = await open('outside-us', LONDON, 'ok')
    await c.wait(settled)
    const a = await c.read()
    const spill = await c.page.evaluate(() => ['.now-summary', '.status-row'].filter((q) => { const e = document.querySelector(q); return e && e.scrollHeight > e.clientHeight + 1 }))
    check('The longest line and the row above it fit their boxes on a phone', spill.length === 0, spill.join(', ') || 'both fit')
    check('Outside the US: says official alerts are not available there', !allClear(a) && /aren't available outside the US/.test(a.text), says(a))
    await c.end()
  },
  async () => {
    const c = await open('new-place', HOME, 'ok')
    await c.wait(settled)
    c.service.mode = 'fail'
    await c.page.evaluate((place) => window.__store.set({ place, placeLabel: place.name }), AMES)
    await c.wait(failedNow)
    const a = await c.read()
    check("A new place whose check fails does not show the last place's answer", !allClear(a) && !/No active NWS alerts/.test(a.row) && /couldn't be checked/.test(a.text), says(a))
    await c.end()
  },
  async () => {
    const c = await open('offline-worker', HOME, 'ok', true)
    await c.wait(() => navigator.serviceWorker.controller || navigator.serviceWorker.ready.then(() => true))
    await c.page.reload({ waitUntil: 'load' })
    await c.wait(() => !!navigator.serviceWorker.controller)
    await c.wait(settled)
    await refresh(c.page)
    await c.page.waitForTimeout(2500)
    const kept = await c.page.evaluate(async () => (await (await caches.open('live-data')).keys()).map((r) => r.url))
    check('The offline worker keeps weather answers but never an alert answer', kept.length > 0 && !kept.some((u) => u.includes('/alerts')), `${kept.length} kept; alerts: ${kept.filter((u) => u.includes('/alerts')).join(' ') || 'none'}`)
    // A dropped connection, not an error answer: that is when the worker would hand back a kept copy.
    c.service.mode = 'drop'
    await c.page.goto(c.url, { waitUntil: 'load' })
    await c.wait(() => window.__store?.get().conditions.data && document.querySelector('.now-summary:not(.placeholder)'))
    await c.wait(settled)
    const a = await c.read()
    check('With a good answer from earlier and the service down now: not an all-clear', !allClear(a) && /couldn't be checked/.test(a.text), says(a))
    await c.end()
  },
]
// Three at a time: quick, without starving the pages of the processor.
for (let i = 0; i < cases.length; i += 3) await Promise.all(cases.slice(i, i + 3).map((run) => run()))
await browser.close()
console.log(`${results.filter(Boolean).length}/${results.length} passed`)
process.exit(results.every(Boolean) ? 0 : 1)
