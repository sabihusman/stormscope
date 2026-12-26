// One main temperature and the other one smaller beside it (More → Settings → Temperature), mocked only, at 390 px:
//   1. the wording, against the iPhone app's own test values (TemperatureTests.swift);
//   2. off by default: one scale everywhere; on: Now, the hours, the days, the map point, the station and the trip
//      show both, the main one first, and nothing runs out of its box;
//   3. °C can go with miles: the chip on Now then changes the temperature only; it survives a reload; picking units
//      again brings the temperature back to them.
//   node scripts/temps-check.mjs [base-url] [shots-dir] --mock
import { chromium } from 'playwright'
import { createServer } from 'vite'
import { checker, mockedOnly, oneLine, until } from './lib/check-kit.mjs'
import { installMocks } from './lib/mock-server.mjs'
import { trackTraffic } from './lib/qa-budget.mjs'
import { openMap, openMore, openNow, openTrip, pageText, setUnits, sheetText, tripText } from './lib/ui.mjs'

const { base: BASE, out: OUT } = mockedOnly('temps-check.mjs', 'e2e-shots/temps')
const { check, finish } = checker()

// 1. The same inputs and results as the iPhone app's tests (a main range keeps its letter on the web).
const vite = await createServer({ configFile: false, server: { middlewareMode: true, ws: false }, appType: 'custom', logLevel: 'error', optimizeDeps: { noDiscovery: true } })
const { T } = await vite.ssrLoadModule('/src/lib/temps.ts')
const one = { main: 'fahrenheit', both: false }
const two = { main: 'fahrenheit', both: true }
const metric = { main: 'celsius', both: true }
const rules = [
  [T.text(20, one), '68 °F'], [T.second(20, one), null], [T.secondPair(20, 10, one), null], [T.name(one), '°F'],
  [T.text(20, two), '68 °F (20 °C)'], [T.text(20, metric), '20 °C (68 °F)'], [T.big(20, two), '68 °F'], [T.second(20, two), '20 °C'],
  [T.secondPair(20, 10, two), '20° / 10 °C'], [T.name(two), '°F and °C'], [T.name(metric), '°C and °F'],
  [T.mainRange(20, 20.4, two), '68 °F to 69 °F'], [T.secondPair(20, 20.4, two, ' to '), '20 °C'], [T.mainRange(20, 20, two), '68 °F'],
  [T.text(null, two), '—'], [T.secondPair(20, null, two), null], [T.text(-0.3, metric), '0 °C (31 °F)'], [T.text(20.24, two, 1), '68.4 °F (20.2 °C)'],
]
await vite.close()
const wrong = rules.filter(([got, want]) => got !== want)
check(`The wording matches the iPhone app's (${rules.length} values)`, wrong.length === 0, wrong.map(([g, w]) => `${g} should be ${w}`).join('; '))

const browser = await chromium.launch({ args: ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'] })
const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true, locale: 'en-US', geolocation: { latitude: 41.673, longitude: -93.698 }, permissions: ['geolocation'] })
const page = await ctx.newPage()
const done = trackTraffic(page, 'temps-check.mjs (mock)')
await installMocks(ctx, {})
await page.goto(BASE, { waitUntil: 'load' })
const ready = () => until(page, () => window.__store?.get().conditions.state === 'ready' && window.__store.get().station.state === 'ready')
await ready()
await openTrip(page)
await page.getByRole('searchbox', { name: 'Destination' }).fill('Iowa City')
await page.getByRole('option').first().click({ timeout: 10_000 })
await until(page, () => { const j = window.__store.get().journey; return j.weather.state === 'ready' && j.road.state === 'ready' })

const now = () => page.evaluate(() => {
  const text = (q) => document.querySelector(q)?.innerText ?? ''
  const all = (q) => [...document.querySelectorAll(q)].map((e) => e.innerText)
  return {
    big: text('.now-card .cond-temp'), second: text('.now-card .cond-temp2'), card: text('.conditions'), hours: all('.hourly .hour-strip li'), days: all('.day-rows .day-hl'),
    spill: ['.cond-main', '.cond-observed', '.day-rows li', '.hourly .hour-strip li', '.now-head'].filter((q) => [...document.querySelectorAll(q)].some((e) => e.scrollWidth > e.clientWidth + 1)),
    heights: new Set([...document.querySelectorAll('.hourly .hour-strip li')].map((e) => e.offsetHeight)).size,
    wide: document.documentElement.scrollWidth > innerWidth,
  }
})
const both = (on) => openMore(page, 'Settings').then(() => page.getByRole('checkbox', { name: 'Show both °F and °C' }).setChecked(on))
const mainTemp = (symbol) => openMore(page, 'Settings').then(() => page.getByRole('radiogroup', { name: 'Main temperature' }).getByRole('radio', { name: symbol }).click())
const shot = (name) => page.screenshot({ path: `${OUT}/${name}.png` })

// 2. Off, then on.
await openNow(page)
const off = await now()
check('Off by default: one scale on Now', /°F/.test(off.card) && off.second === '' && !/°C/.test(off.card + off.hours + off.days), oneLine(off.big))
await both(true)
const settings = await pageText(page)
check('Settings explains the choice with an example', settings.includes('°F comes first and °C is shown smaller beside it, for example 68 °F (20 °C).'))
await page.locator('.temps-card').scrollIntoViewIfNeeded()
await shot('settings')
await openNow(page)
const on = await now()
check('Now: the main figure is unchanged and the other one is under it', on.big === off.big && /^-?\d+ °C$/.test(on.second), `${on.big} | ${on.second}`)
check('Now: "Feels like" and "Measured" give both', /Feels like -?\d+ °F \(-?\d+ °C\)/.test(on.card) && (!/Measured/.test(off.card) || /Measured -?\d+ °F \(-?\d+ °C\)/.test(on.card)), on.card.match(/(Feels|Measured)[^\n]*/g)?.join(' | '))
check('Every hour and every day gives both', on.hours.length > 0 && on.hours.every((h) => /°F\n+-?\d+ °C/.test(h)) && on.days.length === 7 && on.days.every((d) => /^-?\d+ °F \/ -?\d+ °F\s-?\d+° \/ -?\d+ °C$/.test(d)), `${oneLine(on.hours[0])} · ${oneLine(on.days[0])}`)
check('Now on a phone: nothing runs out of its box, and the hour cards are one height', on.spill.length === 0 && !on.wide && on.heights === 1, on.spill)
await shot('now')
await page.locator('.daily').scrollIntoViewIfNeeded()
await shot('days')

await openTrip(page)
await page.waitForTimeout(400)
const tripFits = await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth && [...document.querySelectorAll('.stretch summary')].every((e) => e.scrollWidth <= e.clientWidth + 1))
await page.locator('.stretch summary').first().click()
await shot('trip')
const trip = await tripText(page)
const strip = await page.locator('.journey-strip').innerText()
const side = await page.locator('.stretch-side').first().innerText()
check('Trip: the stretches, every stop and the road sensors give both', /°F\s[\s\S]*°C/.test(side) && strip.split('\n').filter((l) => /°F/.test(l)).every((l) => /°F \(-?\d+ °C\)/.test(l)) && /pavement -?\d+ °F \(-?\d+ °C\)/.test(trip), `${oneLine(side)} · ${trip.match(/pavement [^,]*/)?.[0]}`)
check('Trip on a phone: nothing wider than the screen', tripFits && (await page.evaluate(() => [...document.querySelectorAll('.journey-strip li')].every((e) => e.scrollWidth <= e.clientWidth + 1))))

await openMore(page, 'Station observations')
const station = await pageText(page)
check('Station: both', /\d °F \(-?\d+ °C\)/.test(station), station.split('\n').find((l) => l.includes('°F')))

await openMap(page)
await page.evaluate(() => { window.__store.set({ selection: { kind: 'point', lngLat: { lng: -93.6, lat: 41.6 }, title: 'Point', lines: [] }, sheet: 'peek' }) })
await until(page, () => /°/.test(document.querySelector('.point-chip')?.innerText ?? ''), 15_000)
const chip = await page.locator('.point-chip').innerText()
const chipCut = await page.locator('.point-chip strong').evaluate((e) => e.scrollHeight > e.clientHeight + 1)
await shot('chip')
await page.getByRole('button', { name: 'Details' }).click()
await until(page, () => /next 24 h/i.test(document.querySelector('.sheet-body')?.innerText ?? ''), 15_000)
const details = await sheetText(page)
await shot('point')
check('Map point: the chip and its details give both', /^-?\d+ °F \(-?\d+ °C\) ·/m.test(chip) && /°F\n+-?\d+ °C/.test(details), oneLine(chip))
check('The chip on the map shows its whole line, wind included', !chipCut && /wind [A-Z]* ?\d+ mph/.test(chip))
await page.evaluate(() => window.__store.set({ selection: null, sheet: 'peek' }))

// 3. °C with miles.
await mainTemp('°C')
await openNow(page)
const c = await now()
check('°C can go with miles: °C first, wind still in mph', c.big === on.second && c.second === on.big && /mph/.test(c.card) && !/km\/h/.test(c.card), `${c.big} | ${c.second} | ${c.card.match(/wind [^\n]*/)?.[0]}`)
await page.reload({ waitUntil: 'load' })
await ready()
await openNow(page)
const again = await now()
check('Both choices survive a reload', again.big === c.big && again.second === c.second, `${again.big} | ${again.second}`)
const chipTap = (symbol) => page.locator('.screen.now .units-chip').getByRole('radio', { name: symbol }).click()
const state = () => page.evaluate(() => { const s = window.__store.get(); return `${s.units} ${s.temps.main}` })
const seen = [await state()]
await chipTap('°F')
seen.push(await state())
await chipTap('°C')
seen.push(await state())
check('The chip on Now then changes the temperature only, there and back', seen.join(', ') === 'imperial celsius, imperial fahrenheit, imperial celsius', seen.join(', '))
await setUnits(page, 'Imperial')
const followed = await state()
await openNow(page)
await chipTap('°C')
check('Picking units again brings the temperature back to them, and the chip changes every unit again', followed === 'imperial fahrenheit' && (await state()) === 'metric celsius', `${followed}, ${await state()}`)
await both(false)
await openNow(page)
const end = await now()
check('Switched off again: one scale', end.second === '' && !/°F/.test(end.card + end.hours + end.days), oneLine(end.big))

done()
await ctx.unrouteAll({ behavior: 'ignoreErrors' })
await browser.close()
finish()
