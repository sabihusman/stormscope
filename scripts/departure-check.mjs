// Trip departure (H5) and night icons on a trip (M2) and road-sensor units (M10), mocked, under a fixed clock:
// the app is opened at 21:00, eleven minutes pass (the page clock, not the state), then a trip Johnston → Ames is
// planned through the UI without touching the departure options — it must leave now (21:11), not at 21:00.
//   node scripts/departure-check.mjs [base-url] [shots-dir] [--mock]
import { chromium } from 'playwright'
import { mkdirSync } from 'node:fs'
import { assertBudget, trackTraffic } from './lib/qa-budget.mjs'
import { installMocks } from './lib/mock-server.mjs'
import { allowLocation, openChecked, openTrip, setUnits, tripText } from './lib/ui.mjs'

const argv = process.argv.slice(2)
const MOCK = argv.includes('--mock')
if (!MOCK) {
  console.log('SKIP  departure-check.mjs: mocked only (fixed clock; routing is mocked)')
  process.exit(3)
}
assertBudget('departure-check.mjs (mock)')
const positional = argv.filter((a) => !a.startsWith('--'))
const BASE = positional[0] || 'http://localhost:4173/'
const OUT = positional[1] || 'e2e-shots/departure'
mkdirSync(OUT, { recursive: true })
const results = []
const check = (name, ok, ev = '') => {
  results.push(ok)
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${ev ? '  — ' + ev : ''}`)
}
const FOCUS = { lat: 41.673, lng: -93.698 }
const browser = await chromium.launch({ args: ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'] })
const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true, geolocation: { latitude: FOCUS.lat, longitude: FOCUS.lng }, permissions: ['geolocation'] })
const page = await ctx.newPage()
const T0 = (() => { const d = new Date(); d.setHours(21, 0, 0, 0); return d.getTime() })()
await page.clock.install({ time: T0 })
const done = trackTraffic(page, 'departure-check.mjs (mock)')
await installMocks(ctx, { now: T0 })
await page.goto(BASE, { waitUntil: 'load' })
await allowLocation(page)
const until = async (fn, ms = 30000) => { const t0 = Date.now(); while (Date.now() - t0 < ms) { if (await page.evaluate(fn).catch(() => false)) return true; await page.waitForTimeout(150) } return false }
await until(() => window.__store?.get().conditions.state === 'ready')
// Eleven minutes pass with the app open.
await page.clock.runFor(11 * 60_000)
await page.waitForTimeout(300)
const nowMs = await page.evaluate(() => Date.now())
// (The installed clock also runs with real time while the app loads — a slow preview adds a few seconds — so a minute's tolerance.)
check('The page clock is about 21:11 (eleven minutes after the app was opened)', Math.abs(nowMs - (T0 + 11 * 60_000)) < 60_000, new Date(nowMs).toTimeString().slice(0, 8))
// Plan a trip through the UI, departure options untouched.
await openTrip(page)
await page.getByRole('searchbox', { name: 'Destination' }).fill('Ames')
await page.waitForTimeout(700)
await page.getByRole('option').first().tap()
await until(() => window.__store.get().journey.weather.state === 'ready', 40000)
await page.waitForTimeout(500)
const trip = await page.evaluate(() => {
  const j = window.__store.get().journey
  const first = j.weather.data?.samples[0]
  const route = j.routes.data?.routes[j.selected]
  const last = j.weather.data?.samples[j.weather.data.samples.length - 1]
  return { departure: j.departure, leave: document.querySelector('.leave-line')?.textContent ?? '', firstEta: first?.eta ?? null, lastEta: last?.eta ?? null, durationS: route?.durationS ?? null, arrive: document.querySelector('.verdict-arrive')?.textContent ?? '', head: document.querySelector('.verdict-head')?.textContent ?? '' }
})
const clockOf = (ms) => new Date(ms).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })
const dayTime = (ms) => `${new Date(ms).toLocaleDateString([], { weekday: 'short' })} ${clockOf(ms)}`
check('The departure is "now" at planning time: the trip reads "Leaving now" and the first stop\'s ETA is 21:11 (±2 min), not the 21:00 the app was opened at', trip.leave === 'Leaving now' && trip.departure === null && trip.firstEta != null && Math.abs(trip.firstEta - nowMs) < 2 * 60_000, `"${trip.leave}"; first ETA ${trip.firstEta ? new Date(trip.firstEta).toTimeString().slice(0, 5) : 'none'} vs now ${new Date(nowMs).toTimeString().slice(0, 5)}`)
check('The answer comes first: one sentence about the drive, then the arrival (now + the route duration, within 2 min)', trip.head.length > 0 && !!trip.durationS && trip.lastEta != null && Math.abs(trip.lastEta - (nowMs + trip.durationS * 1000)) < 2 * 60_000 && trip.arrive.startsWith('Arrive '), `"${trip.head}"; last ETA ${trip.lastEta ? new Date(trip.lastEta).toTimeString().slice(0, 5) : 'none'}; "${trip.arrive.slice(0, 40)}"`)
// When to leave: the same drive at other times; the chosen one is marked.
await page.locator('[data-action="compare-times"]').tap()
await until(() => document.querySelectorAll('.compare-option').length > 0 || !!document.querySelector('.trip-dialog .err-text'), 40000)
const cmp = await page.evaluate(() => ({ advice: document.querySelector('.compare-advice')?.textContent ?? '', options: [...document.querySelectorAll('.compare-option')].map((b) => ({ text: b.innerText.replaceAll('\n', ' | '), on: b.getAttribute('aria-pressed'), bar: b.querySelectorAll('.drive-bar span').length })), err: document.querySelector('.trip-dialog .err-text')?.textContent ?? '' }))
check('"Compare times" lists the drive at other departure times (Now first and marked as chosen, each with its arrival, a bar and a sentence), with one line of advice', cmp.options.length >= 3 && cmp.options[0].text.startsWith('Now · Chosen | Arrive ') && cmp.options[0].on === 'true' && cmp.options.slice(1).every((o) => o.on === 'false' && o.bar >= 1 && /Arrive /.test(o.text)) && cmp.advice.length > 0, `${cmp.options.length} options; "${cmp.advice}"; first "${cmp.options[0]?.text}"${cmp.err ? '; ' + cmp.err : ''}`)
// Cancel changes nothing.
await page.locator('.trip-dialog').getByRole('button', { name: 'Cancel' }).tap()
await page.waitForTimeout(200)
check('Cancel closes the dialog and leaves the trip as it was', (await page.locator('.trip-dialog').count()) === 0 && (await page.evaluate(() => window.__store.get().journey.departure)) === null && (await page.locator('.leave-line').innerText()) === 'Leaving now')
// Escape is Cancel too: the dialog closes, the app stays on Trip, and the keyboard is back on the button that opened it.
await page.locator('[data-action="compare-times"]').tap()
await page.waitForTimeout(200)
const inside = await page.evaluate(() => !!document.activeElement?.closest('.trip-dialog'))
await page.keyboard.press('Escape')
// Until it has gone, not a fixed 200 ms: a busy machine took 1.3 s to deliver the dialog's close event (Dec 24).
await until(() => !document.querySelector('.trip-dialog'), 5000)
await page.waitForTimeout(200)
const esc = await page.evaluate(() => ({ dialogs: document.querySelectorAll('.trip-dialog').length, screen: window.__store.get().screen, departure: window.__store.get().journey.departure, focus: document.activeElement?.dataset.action ?? '' }))
check('Escape closes the dialog like Cancel: focus was inside it, the trip and the Trip screen stay, and focus returns to "Compare times"', inside && esc.dialogs === 0 && esc.screen === 'trip' && esc.departure === null && esc.focus === 'compare-times', JSON.stringify({ inside, ...esc }))
// Pick another time (an hour on): nothing of the old time's weather or alerts is shown as the answer while the new
// forecast loads; once it lands, the trip states its departure and the timeline runs departure → arrival.
await page.locator('[data-action="compare-times"]').tap()
await page.locator('[data-action="pick-time"]').tap()
const dep1 = nowMs + 3_600_000
const local = (ms) => { const d = new Date(ms); const p = (n) => String(n).padStart(2, '0'); return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}T${p(d.getHours())}:${p(d.getMinutes())}` }
await page.locator('.trip-dialog input[type="datetime-local"]').fill(local(dep1))
await page.locator('.trip-dialog').getByRole('button', { name: 'Leave at this time' }).tap()
await page.waitForTimeout(250)
const stripTimes = () => page.evaluate(() => ({ strip: [...document.querySelectorAll('.journey-strip .strip-time')].map((el) => el.textContent.trim()), arrive: document.querySelector('.verdict-arrive')?.textContent ?? '', leave: document.querySelector('.leave-line')?.textContent ?? '', departure: window.__store.get().journey.departure, ready: window.__store.get().journey.weather.data?.departureMs === window.__store.get().journey.departure, verdict: !!document.querySelector('.verdict'), waiting: document.querySelector('.trip-waiting')?.textContent ?? '', dialog: !!document.querySelector('.trip-dialog') }))
const t1 = await stripTimes()
check('A new time picked: the dialog closes, the trip reads "Leaving <day time>", and until that time\'s forecast lands the screen says it is checking (never the old time\'s answer)', !t1.dialog && Math.abs(t1.departure - dep1) < 60_000 && t1.leave === `Leaving ${dayTime(t1.departure)}` && (t1.ready ? t1.verdict : !t1.verdict && /Checking the weather along the way/.test(t1.waiting)), `"${t1.leave}"; ready ${t1.ready}; verdict ${t1.verdict}; "${t1.waiting.trim()}"`)
await until(() => window.__store.get().journey.weather.state === 'ready' && window.__store.get().journey.weather.data?.departureMs === window.__store.get().journey.departure, 40000)
await page.waitForTimeout(400)
const t2 = await stripTimes()
const dur = await page.evaluate(() => { const j = window.__store.get().journey; return j.routes.data.routes[j.selected].durationS })
check('Once it lands the timeline runs departure → arrival: the first stop reads the departure time and the answer the arrival', t2.verdict && t2.strip[0] === clockOf(t2.departure) && t2.arrive.startsWith(`Arrive ${dayTime(t2.departure + dur * 1000)}`), `strip ${t2.strip[0]} … ${t2.strip.at(-1)}; "${t2.arrive.slice(0, 40)}"`)
await openChecked(page)
const foot = await page.locator('.trip-foot').innerText()
const counts = await page.evaluate(() => ({ samples: window.__store.get().journey.weather.data.samples.length, shown: document.querySelectorAll('.journey-strip li').length }))
check('The footer counts honestly: "N sampled stops from M forecast points" when thinned, or "N stops, one forecast point each"', counts.samples > 14 ? new RegExp(`^${counts.shown} sampled stops from ${counts.samples} forecast points`).test(foot) : new RegExp(`^${counts.samples} stops, one forecast point each`).test(foot), `"${foot.slice(0, 80)}" (shown ${counts.shown}, points ${counts.samples})`)
const sensors = await page.evaluate(() => { const st = window.__store.get().journey.road.data?.stations ?? []; return { noObs: st.filter((x) => x.obsTime == null).length, chips: [...document.querySelectorAll('.station-chips li:not(.no-reading-line)')].map((li) => li.innerText.replace(/\n/g, ' ')), line: document.querySelector('.no-reading-line')?.innerText.replace(/\n/g, ' ') ?? '' } })
check('Sensors without a reading are one line, never chips alongside live readings; every chip has a reading', sensors.chips.every((c) => !/no observation/.test(c)) && (sensors.noObs === 0 ? sensors.line === '' : new RegExp(`^${sensors.noObs} sensors? without a reading`).test(sensors.line)), `${sensors.noObs} without a reading; line "${sensors.line.slice(0, 80)}"; ${sensors.chips.length} chips`)
// Keyboard: a forecast row opens from a real <button>; Enter on it opens that stop's details.
const rowBtn = await page.evaluate(() => { const b = document.querySelector('.journey-strip li .row-open'); return { tag: b?.tagName ?? '', label: b?.getAttribute('aria-label') ?? '' } })
await page.evaluate(() => window.__store.set({ selection: null }))
await page.locator('.journey-strip li .row-open').first().focus()
await page.keyboard.press('Enter')
await page.waitForTimeout(200)
const kbSel = await page.evaluate(() => window.__store.get().selection)
check('A forecast row is a <button>, and Enter on it opens that stop\'s details', rowBtn.tag === 'BUTTON' && /^Details at /.test(rowBtn.label) && !!kbSel, `${rowBtn.tag || 'no button'} "${rowBtn.label}"; selection ${kbSel ? `"${kbSel.title ?? kbSel.kind}"` : 'none'}`)
await page.evaluate(() => window.__store.set({ selection: null }))
// A stretch opens to its numbers.
const stretch = page.locator('.stretch').first()
await stretch.locator('summary').tap()
const facts = await stretch.locator('.stretch-facts').innerText().catch(() => '')
check('The drive is a few stretches (four or fewer here), and a stretch opens to its temperature, strongest gust, lowest visibility and where it is', (await page.locator('.stretch').count()) <= 4 && /Temperature/.test(facts) && /Strongest gust/.test(facts) && /Lowest visibility/.test(facts) && /into the trip/.test(facts), facts.replaceAll('\n', ' | ').slice(0, 140))
// Back to now, from the dialog's first option.
await page.locator('[data-action="compare-times"]').tap()
await until(() => document.querySelectorAll('.compare-option').length > 0, 40000)
await page.locator('.compare-option').first().tap()
await until(() => window.__store.get().journey.weather.state === 'ready' && window.__store.get().journey.departure === null && Math.abs(Date.now() - window.__store.get().journey.weather.data.departureMs) < 15 * 60_000, 40000)
await page.waitForTimeout(300)
// M2 on the trip: at 21:11 the stops are at night — a clear stop shows a moon, never a sun.
const icons = await page.evaluate(() => [...document.querySelectorAll('.screen.trip li, .screen.trip .stop')].map((el) => el.textContent).filter((t) => /☀️|🌙/.test(t)))
check('Trip stops at night show 🌙 for clear skies, never ☀️', icons.length > 0 && icons.every((t) => !t.includes('☀️')) && icons.some((t) => t.includes('🌙')), `${icons.length} stop(s) with a sky icon; suns: ${icons.filter((t) => t.includes('☀️')).length}`)
// M10: road sensors in the app's units.
const roadF = await tripText(page).catch(() => '')
check('Imperial (default): pavement temperatures in °F', /pavement \d+ °F/.test(roadF), (roadF.match(/pavement [^,]*/) ?? ['no pavement line'])[0])
await setUnits(page, 'Metric')
await openTrip(page)
await page.waitForTimeout(500)
const roadC = await tripText(page).catch(() => '')
check('Metric: pavement temperatures in °C, no °F anywhere on the trip', /pavement -?\d+ °C/.test(roadC) && !/°F/.test(roadC), (roadC.match(/pavement [^,]*/) ?? ['no pavement line'])[0])
await page.screenshot({ path: `${OUT}/trip-metric.png` })
done()
await browser.close()
console.log(`${results.filter(Boolean).length}/${results.length} passed`)
process.exit(results.every(Boolean) ? 0 : 1)
