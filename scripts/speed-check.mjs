// What the app downloads and asks for on open (Dec 4 review, speed).
//  - The page preloads neither the map library nor the trip code.
//  - Lite: opening the app fetches no map library, no map worker, no trip code and no basemap; the small map
//    fetches them when it scrolls into view, and then draws.
//  - Full: the map still loads and draws; the trip code is fetched when a trip is planned, not before.
//  - Full with the air-monitor layer on: one request to the monitor service on open (it was three overlapping
//    boxes on a desktop and two on a phone), and both the Now card and the map's dots have their sites.
//   node scripts/speed-check.mjs [base-url] [shots-dir] [--mock]
import { chromium } from 'playwright'
import { trackTraffic } from './lib/qa-budget.mjs'
import { suite } from './lib/suite.mjs'
import { installMocks } from './lib/mock-server.mjs'
import { allowLocation, openTrip } from './lib/ui.mjs'

const { MOCK, BASE, OUT, check, finish } = suite('speed-check.mjs', 'e2e-shots/speed')
const FOCUS = { lat: 41.673, lng: -93.698 }
const browser = await chromium.launch({ args: ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'] })
const kind = (url) => {
  const file = url.split('?')[0].split('/').pop()
  if (/^maplibre-gl-worker/.test(file)) return 'map worker'
  if (/^maplibre.*\.js$/.test(file)) return 'map library'
  if (/^FullMap.*\.js$/.test(file)) return 'full map'
  if (/^(journey|JourneyPanel).*\.js$/.test(file)) return 'trip code'
  if (/tiles\.openfreemap\.org/.test(url)) return 'basemap'
  if (/\/sites\?bbox=/.test(url)) return 'monitor service'
  return null
}

async function session({ mode, width, height, layers }) {
  const ctx = await browser.newContext({ viewport: { width, height }, isMobile: width < 768, hasTouch: width < 768, serviceWorkers: 'block', geolocation: { latitude: FOCUS.lat, longitude: FOCUS.lng }, permissions: ['geolocation'] })
  await ctx.addInitScript(([m, l]) => {
    try {
      if (!localStorage.getItem('stormscope.mode')) localStorage.setItem('stormscope.mode', m)
      if (l && !localStorage.getItem('speed.layers')) { localStorage.setItem('stormscope.layers', JSON.stringify(l)); localStorage.setItem('speed.layers', '1') }
    } catch { /* ignore */ }
  }, [mode, layers ?? null])
  const page = await ctx.newPage()
  const done = trackTraffic(page, 'speed-check.mjs')
  if (MOCK) await installMocks(ctx, {})
  const seen = []
  page.on('request', (r) => { const k = kind(r.url()); if (k) seen.push({ k, url: r.url() }) })
  const count = (k) => seen.filter((x) => x.k === k).length
  const until = (fn, ms = 30000) => page.waitForFunction(fn, null, { timeout: ms }).then(() => true).catch(() => false)
  await page.goto(BASE, { waitUntil: 'load' })
  await allowLocation(page)
  await until(() => window.__store?.get().conditions.state === 'ready')
  return { ctx, page, done, seen, count, until }
}

// ---- 0. The page itself preloads neither chunk ----
{
  const html = await (await fetch(BASE)).text()
  const preloads = [...html.matchAll(/<link rel="modulepreload"[^>]*href="([^"]+)"/g)].map((m) => m[1].split('/').pop())
  check('The page preloads neither the map library nor the trip code', !preloads.some((p) => /^(maplibre|journey|FullMap)/.test(p)), `preloads: ${preloads.join(', ') || 'none'}`)
}

// ---- 1. Lite on a phone ----
{
  const { ctx, page, done, seen, count, until } = await session({ mode: 'lite', width: 390, height: 844 })
  await page.waitForTimeout(4000)
  const onOpen = [...new Set(seen.map((x) => x.k))]
  const box = await page.locator('.lite-map').boundingBox()
  check('Lite, on open: no map library, map worker, full map, trip code or basemap request (the small map is below the screen)', onOpen.length === 0 && !!box && box.y > 844, `fetched: ${onOpen.join(', ') || 'none'}; small map top at ${Math.round(box?.y ?? -1)} px`)
  await page.locator('.lite-map').scrollIntoViewIfNeeded()
  // Drawn: the box has dropped its loading state (the map's own load event).
  const drew = await until(() => !!window.__liteMap && !document.querySelector('.lite-map.loading'), 30000)
  check('Lite: scrolled into view, the small map fetches the map library and draws', drew && count('map library') >= 1 && count('basemap') >= 1 && (await page.locator('.lite-map.loading').count()) === 0, `map library ${count('map library')}, worker ${count('map worker')}, basemap ${count('basemap')}`)
  check('Lite: the small map needs neither the full map nor the trip code', count('full map') === 0 && count('trip code') === 0, `full map ${count('full map')}, trip code ${count('trip code')}`)
  await page.screenshot({ path: `${OUT}/lite-map.png` })
  done()
  await ctx.close()
}

// ---- 2. Full: the map draws; the trip code waits for a trip; one monitor-service request ----
for (const vp of [{ width: 390, height: 844 }, { width: 1280, height: 800 }]) {
  const tag = `${vp.width}x${vp.height}`
  const { ctx, page, done, seen, count, until } = await session({ mode: 'full', ...vp, layers: { radar: true, monitors: true } })
  // Up: the map exists and its own loading placeholder has gone (it goes on the map's load event).
  const mapUp = await until(() => !!window.__map && !document.querySelector('.map-root > .map-loading'), 30000)
  check(`Full ${tag}: the map loads and draws (the loading placeholder is gone)`, mapUp && count('map library') >= 1 && (await page.locator('.map-root > .map-loading').count()) === 0, `map library ${count('map library')}, full map ${count('full map')}`)
  await until(() => { const s = window.__store.get(); return s.monitorsNear.state === 'ready' && s.monitors.state === 'ready' }, 20000)
  await page.waitForTimeout(3500)
  const boxes = seen.filter((x) => x.k === 'monitor service').map((x) => x.url.split('bbox=')[1])
  const got = await page.evaluate(() => { const s = window.__store.get(); return { near: s.monitorsNear.data?.sites.length ?? 0, layer: s.monitors.data?.sites.length ?? 0, dots: window.__map.querySourceFeatures('air-monitors').length } })
  check(`Full ${tag}, air-monitor layer on: one request to the monitor service on open`, boxes.length === 1, `${boxes.length} request(s): ${boxes.join(' | ')}`)
  check(`Full ${tag}: the Now card and the map's dots both have their sites from it`, got.near > 0 && got.layer > 0 && got.dots > 0, JSON.stringify(got))
  check(`Full ${tag}: no trip code before a trip is planned`, count('trip code') === 0, `trip code requests: ${count('trip code')}`)
  if (vp.width < 768) {
    await openTrip(page)
    await page.getByRole('searchbox', { name: 'Destination' }).fill('Iowa City')
    await page.waitForTimeout(900)
    await page.getByRole('option').first().click()
    const planned = await until(() => { const j = window.__store.get().journey; return j.routes.state === 'ready' && j.weather.state === 'ready' }, 120000)
    check(`Full ${tag}: planning a trip fetches the trip code and the trip is planned`, planned && count('trip code') >= 1, `trip code requests: ${count('trip code')}`)
  }
  done()
  await ctx.close()
}

await browser.close()
finish()
