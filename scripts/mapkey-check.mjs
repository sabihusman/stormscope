// The map's own key and the place marker (Dec 4 review).
//  - While the river-gauge dots show, a key under the search bar says what each colour means; one tap folds it to a
//    "Key" chip and one more opens it; the choice survives a reload; no key while the gauge layer is off.
//  - The place marker carries the place's short name, and the map keeps its own labels out from under the marker
//    (a town's label sits exactly on its marker otherwise). The mocked basemap has no tiles, so the test adds two
//    probe labels in the style's own font: one at the place (must not be drawn) and one well away (must be drawn).
//   node scripts/mapkey-check.mjs [base-url] [shots-dir] [--mock]
import { chromium } from 'playwright'
import { mkdirSync } from 'node:fs'
import { assertBudget, trackTraffic } from './lib/qa-budget.mjs'
import { installMocks } from './lib/mock-server.mjs'
import { allowLocation, openMap, setLayers } from './lib/ui.mjs'

const argv = process.argv.slice(2)
const MOCK = argv.includes('--mock')
assertBudget('mapkey-check.mjs')
const positional = argv.filter((a) => !a.startsWith('--'))
const BASE = positional[0] || 'http://localhost:4173/'
const OUT = positional[1] || 'e2e-shots/mapkey'
mkdirSync(OUT, { recursive: true })
const results = []
const check = (name, ok, ev = '') => {
  results.push(ok)
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${ev ? '  — ' + ev : ''}`)
}
const FOCUS = { lat: 41.673, lng: -93.698 }
const WORDS = ['normal', 'elevated', 'high', 'flooding', 'no data']
const browser = await chromium.launch({ args: ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'] })

const rects = (page) => page.evaluate(() => {
  const r = (sel) => { const el = document.querySelector(sel); if (!el) return null; const b = el.getBoundingClientRect(); return b.width && b.height ? { x: b.x, y: b.y, w: b.width, h: b.height, r: b.right, b: b.bottom } : null }
  return { key: r('.map-key'), search: r('.topbar'), zoom: r('.maplibregl-ctrl-top-right'), fab: r('.fab-main'), pill: r('.playpill'), nav: r('nav'), vw: innerWidth }
})
const overlaps = (a, b) => !!a && !!b && a.x < b.r - 1 && b.x < a.r - 1 && a.y < b.b - 1 && b.y < a.b - 1
const hits = (R) => ['search', 'zoom', 'fab', 'pill', 'nav'].filter((k) => overlaps(R.key, R[k]))

for (const vp of [{ width: 390, height: 844 }, { width: 375, height: 667 }, { width: 1280, height: 800 }]) {
  const phone = vp.width < 768
  const ctx = await browser.newContext({ viewport: vp, isMobile: phone, hasTouch: phone, geolocation: { latitude: FOCUS.lat, longitude: FOCUS.lng }, permissions: ['geolocation'] })
  await ctx.addInitScript(() => { try { if (!localStorage.getItem('stormscope.mode')) localStorage.setItem('stormscope.mode', 'full') } catch { /* ignore */ } })
  const page = await ctx.newPage()
  const done = trackTraffic(page, 'mapkey-check.mjs')
  if (MOCK) await installMocks(ctx, {})
  const until = async (fn, ms = 30000) => { const t0 = Date.now(); while (Date.now() - t0 < ms) { if (await page.evaluate(fn).catch(() => false)) return true; await page.waitForTimeout(150) } return false }
  const open = async () => {
    await page.goto(BASE, { waitUntil: 'load' })
    await allowLocation(page)
    await until(() => window.__store?.get().conditions.state === 'ready')
    await openMap(page)
    await until(() => !!window.__map?.isStyleLoaded?.(), 20000)
  }
  const tap = (loc) => (phone ? loc.tap() : loc.click())
  await open()
  const tag = `${vp.width}x${vp.height}`

  // ---- The key ----
  await setLayers(page, { rivers: false })
  check(`${tag}: no key while the gauge layer is off`, (await page.locator('.map-key').count()) === 0)
  await setLayers(page, { rivers: true })
  await until(() => !!document.querySelector('.map-key'), 5000)
  await until(() => window.__map.querySourceFeatures('river-gauges').length > 0, 15000)
  const items = await page.locator('.map-key .map-key-item').evaluateAll((els) => els.map((el) => ({ word: el.textContent.trim(), colour: getComputedStyle(el.querySelector('.dot')).backgroundColor })))
  const layerColours = await page.evaluate(() => [...new Set(window.__map.querySourceFeatures('river-gauges').map((f) => f.properties.color))])
  check(`${tag}: gauge layer on — the key names the five dot colours (${WORDS.join(', ')}), each with its own colour`, items.length === 5 && WORDS.every((w, i) => items[i]?.word === w) && new Set(items.map((i) => i.colour)).size === 5, JSON.stringify(items))
  const toRgb = (hex) => `rgb(${parseInt(hex.slice(1, 3), 16)}, ${parseInt(hex.slice(3, 5), 16)}, ${parseInt(hex.slice(5, 7), 16)})`
  check(`${tag}: every colour a gauge dot is drawn in on the map is in the key`, layerColours.length > 0 && layerColours.every((c) => items.some((i) => i.colour === toRgb(c))), `dot colours on the map: ${layerColours.join(', ')}`)
  const R = await rects(page)
  check(`${tag}: the key sits under the search bar on the left, on screen, at least 44 px tall`, R.key && R.search && R.key.y >= R.search.b - 1 && R.key.x >= 0 && R.key.r <= R.vw && R.key.h >= 44 && R.key.y < 220, JSON.stringify(R.key))
  check(`${tag}: the key overlaps nothing (search, zoom column, layers button, playback pill, nav)`, hits(R).length === 0, `overlaps: ${hits(R).join(',') || 'none'}`)
  await page.screenshot({ path: `${OUT}/key-open-${tag}.png` })

  await tap(page.locator('.map-key'))
  await page.waitForTimeout(250)
  const F = await rects(page)
  const folded = await page.locator('.map-key.folded').count()
  check(`${tag}: one tap folds the key to a "Key" chip (44 px tall, smaller than the open key, overlapping nothing)`, folded === 1 && /Key/.test(await page.locator('.map-key').innerText()) && F.key.h >= 44 && F.key.w < R.key.w && hits(F).length === 0, `chip ${Math.round(F.key?.w)}×${Math.round(F.key?.h)}; open ${Math.round(R.key?.w)}×${Math.round(R.key?.h)}`)
  await open()
  await until(() => !!document.querySelector('.map-key'), 5000)
  check(`${tag}: the folded key stays folded after a reload`, (await page.locator('.map-key.folded').count()) === 1 && (await page.evaluate(() => localStorage.getItem('stormscope.gaugeKey'))) === '0')
  await tap(page.locator('.map-key'))
  await page.waitForTimeout(250)
  check(`${tag}: one more tap opens it again`, (await page.locator('.map-key:not(.folded) .map-key-item').count()) === 5 && (await page.evaluate(() => localStorage.getItem('stormscope.gaugeKey'))) === '1')
  const aria = await page.locator('.map-key').getAttribute('aria-label')
  check(`${tag}: the key's accessible name carries the five words`, WORDS.every((w) => aria?.includes(w)), aria ?? '')

  // ---- The place marker ----
  const marker = await page.evaluate(() => {
    const el = document.querySelector('.place-marker')
    const label = el?.querySelector('.place-marker-label')
    const s = window.__store.get()
    const d = el?.getBoundingClientRect()
    const l = label?.getBoundingClientRect()
    return { text: label?.textContent ?? null, aria: el?.getAttribute('aria-label') ?? null, name: s.placeLabel || s.place?.name, dot: d && { y: d.y, b: d.bottom, cx: d.x + d.width / 2 }, label: l && { y: l.y, b: l.bottom, cx: l.x + l.width / 2, w: l.width } }
  })
  const short = (marker.name ?? '').split(',')[0].trim()
  check(`${tag}: the place marker carries the place's short name under its dot`, !!short && marker.text === short && marker.aria === `Selected location: ${short}` && marker.label && marker.dot && marker.label.y >= marker.dot.b && Math.abs(marker.label.cx - marker.dot.cx) <= 2 && marker.label.w > 10, JSON.stringify(marker))

  // Probe labels in the style's own font: at the place (must be hidden by the marker's box) and ~0.12° east (must be drawn).
  const probe = await page.evaluate(async () => {
    const map = window.__map
    const p = window.__store.get().place.lngLat
    const font = map.getStyle().layers.find((l) => l.type === 'symbol' && l.layout?.['text-font'])?.layout['text-font'] ?? ['Noto Sans Regular']
    const top = map.getStyle().layers.at(-1).id
    map.addSource('probe', { type: 'geojson', data: { type: 'FeatureCollection', features: [
      { type: 'Feature', properties: { name: 'Probetown', where: 'under' }, geometry: { type: 'Point', coordinates: [p.lng, p.lat] } },
      { type: 'Feature', properties: { name: 'Farville', where: 'away' }, geometry: { type: 'Point', coordinates: [p.lng + 0.12, p.lat] } },
    ] } })
    // Below the top layer, like the basemap's own labels (the marker's box is the style's top layer).
    map.addLayer({ id: 'probe', type: 'symbol', source: 'probe', layout: { 'text-field': ['get', 'name'], 'text-font': font, 'text-size': 14 } }, top)
    await new Promise((res) => { const t0 = Date.now(); const tick = () => { if ((map.areTilesLoaded() && map.isStyleLoaded() && Date.now() - t0 > 1500) || Date.now() - t0 > 8000) res(); else setTimeout(tick, 150) }; map.triggerRepaint(); tick() })
    const drawn = map.queryRenderedFeatures({ layers: ['probe'] }).map((f) => f.properties.where)
    return { top, font, drawn, zoom: map.getZoom() }
  })
  check(`${tag}: the marker's box is the style's top layer, so labels are placed after it`, probe.top === 'place-clear', `top layer: ${probe.top}`)
  check(`${tag}: a label at the place is not drawn under the marker; a label away from it is`, probe.drawn.includes('away') && !probe.drawn.includes('under'), `drawn: ${probe.drawn.join(', ') || 'none'} · font ${probe.font} · zoom ${probe.zoom.toFixed(1)}`)
  await page.screenshot({ path: `${OUT}/marker-${tag}.png` })
  done()
  await ctx.close()
}
await browser.close()
const failed = results.filter((r) => !r).length
console.log(`\n${results.length - failed}/${results.length} checks passed`)
process.exit(failed ? 1 : 0)
