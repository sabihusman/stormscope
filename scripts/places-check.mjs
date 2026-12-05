// Saved places, the place link and the trip shortcuts (Dec 4 review).
//  - A place can be kept from the picker; the other kept places sit under the place pill, one tap each; they survive
//    a reload; More → Saved places lists, shares and removes them.
//  - "Share link" hands out ?place=<lat>,<lng>&name=<name>; opening such a link shows that place with no location
//    prompt, and the parameters leave the address bar; a malformed link is ignored.
//  - Trip: a planned trip can be kept; the kept trips and the last destinations are one tap each before a
//    destination is chosen.
//  - "Forget my location and recent places" clears all of it.
//   node scripts/places-check.mjs [base-url] [shots-dir] [--mock]
import { chromium } from 'playwright'
import { trackTraffic } from './lib/qa-budget.mjs'
import { suite } from './lib/suite.mjs'
import { installMocks } from './lib/mock-server.mjs'
import { allowLocation, openMore, openNow, openTrip } from './lib/ui.mjs'

const { MOCK, BASE, OUT, check, finish } = suite('places-check.mjs', 'e2e-shots/places')
const FOCUS = { lat: 41.673, lng: -93.698 }
const browser = await chromium.launch({ args: ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'] })
const stored = (page) => page.evaluate(() => Object.fromEntries(['saved', 'dests', 'trips'].map((k) => [k, JSON.parse(localStorage.getItem(`stormscope.${k}`) ?? '[]')])))
const state = (page) => page.evaluate(() => { const s = window.__store.get(); return { label: s.placeLabel ?? s.place?.name ?? null, lngLat: s.place?.lngLat ?? null, to: s.journey.to?.name ?? null, saved: s.savedPlaces.map((p) => p.name) } })
const waitFor = async (page, fn, arg, ms = 30000) => page.waitForFunction(fn, arg, { timeout: ms }).then(() => true).catch(() => false)

async function session({ geo = true, path = '' } = {}) {
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true, ...(geo ? { geolocation: { latitude: FOCUS.lat, longitude: FOCUS.lng }, permissions: ['geolocation'] } : {}) })
  // The share sheet is the device's own: the test records what the app hands it.
  await ctx.addInitScript(() => { navigator.share = (d) => { window.__shared = d; return Promise.resolve() } })
  const page = await ctx.newPage()
  const done = trackTraffic(page, 'places-check.mjs')
  if (MOCK) await installMocks(ctx, {})
  await page.goto(BASE + path, { waitUntil: 'load' })
  return { ctx, page, done }
}
const ready = (page) => waitFor(page, () => window.__store?.get().conditions.state === 'ready')
const openPicker = async (page) => { await page.getByRole('button', { name: 'Change place' }).first().click(); await page.waitForTimeout(300) }
const pickBySearch = async (page, query) => {
  await openPicker(page)
  await page.getByRole('button', { name: /Search for a place/ }).click()
  await page.getByRole('dialog').getByRole('searchbox').fill(query)
  await page.waitForTimeout(900)
  await page.getByRole('dialog').getByRole('option').first().click()
  await page.waitForTimeout(400)
}

// ---- 1. Keep a place, switch, reload, the Saved places page, share ----
{
  const { ctx, page, done } = await session()
  await allowLocation(page)
  await ready(page)
  await waitFor(page, () => { const s = window.__store.get(); return !!s.placeLabel && s.placeLabel !== 'Your location' })
  const home = (await state(page)).label
  const homeShort = home.split(',')[0].trim()
  check('Nothing is kept at first: no switcher under the place pill', (await page.locator('.saved-switch').count()) === 0 && (await stored(page)).saved.length === 0, `place: ${home}`)

  await openPicker(page)
  const save = page.locator('[data-action="save-place"]')
  const before = { text: await save.innerText(), pressed: await save.getAttribute('aria-pressed'), h: (await save.boundingBox())?.height }
  await save.click()
  const after = { text: await save.innerText(), pressed: await save.getAttribute('aria-pressed') }
  check('The picker offers to save the current place by name; one tap keeps it (the button reads Saved, pressed)', before.text.includes(`Save ${homeShort}`) && before.pressed === 'false' && before.h >= 44 && after.text.includes(`Saved: ${homeShort}`) && after.pressed === 'true', JSON.stringify({ before, after }))
  const s1 = await stored(page)
  check('The kept place is stored on the device (stormscope.saved) and listed in the picker under Saved', s1.saved.length === 1 && s1.saved[0].name === home && /Saved/.test(await page.locator('.saved-row').innerText()), JSON.stringify(s1.saved))
  await page.getByRole('dialog').getByRole('button', { name: 'Close' }).click()

  await pickBySearch(page, 'Des Moines')
  await ready(page)
  const away = (await state(page)).label
  const chip = page.locator('.saved-switch .saved-chip')
  const box = await chip.first().boundingBox()
  check('At another place, the kept place sits under the place pill as a chip at least 44 px tall', away !== home && (await chip.count()) === 1 && (await chip.first().innerText()).includes(homeShort) && box.height >= 44, `now at ${away}; chip "${await chip.first().innerText().catch(() => '')}" ${Math.round(box?.height)} px`)
  await page.screenshot({ path: `${OUT}/switcher.png` })
  await chip.first().tap()
  await page.waitForTimeout(400)
  const back = await state(page)
  check('One tap on the chip switches to the kept place (same name and position); the chip for the place on screen is not shown', back.label === home && Math.abs(back.lngLat.lat - s1.saved[0].lngLat.lat) < 1e-6 && (await page.locator('.saved-switch').count()) === 0, JSON.stringify(back))

  await page.reload({ waitUntil: 'load' })
  await ready(page)
  check('The kept place survives a reload', (await state(page)).saved.join() === home, JSON.stringify(await state(page)))

  await openMore(page, 'Saved places')
  const rowText = await page.locator('.saved-list li').first().innerText()
  check('More → Saved places lists it, marked as the place on screen', (await page.locator('.saved-list li').count()) === 1 && rowText.includes(home) && /Showing now/.test(rowText), rowText.replace(/\n/g, ' | '))
  const small = await page.locator('.screen.more button:visible').evaluateAll((els) => els.map((el) => ({ t: el.textContent.trim().slice(0, 24), h: Math.round(el.getBoundingClientRect().height) })).filter((b) => b.h < 44))
  check('Every button on the Saved places page is at least 44 px tall', small.length === 0, JSON.stringify(small))
  await page.locator('[data-action="share-place"]').click()
  await page.waitForTimeout(200)
  const shared = await page.evaluate(() => window.__shared ?? null)
  const q = shared ? new URL(shared.url).searchParams : null
  check('Share link hands the device a link with the place rounded to three decimals and its short name, nothing else', !!q && q.get('place') === `${FOCUS.lat.toFixed(3)},${FOCUS.lng.toFixed(3)}` && q.get('name') === homeShort && [...q.keys()].length === 2, shared?.url ?? 'nothing shared')
  await page.screenshot({ path: `${OUT}/saved-page.png` })
  await page.locator('.saved-list li').first().getByRole('button', { name: /Remove/ }).click()
  check('Remove takes it off the list and off the device', (await page.locator('.saved-list li').count()) === 0 && (await stored(page)).saved.length === 0 && /No saved places yet/.test(await page.locator('.screen.more').innerText()))
  done()
  await ctx.close()
}

// ---- 2. A place link opens its place; a malformed one is ignored ----
{
  const { ctx, page, done } = await session({ geo: false, path: '?place=41.587,-93.625&name=Des+Moines' })
  await ready(page)
  const s = await state(page)
  const url = page.url()
  check('A place link opens at its place with no location prompt', s.label === 'Des Moines' && Math.abs(s.lngLat.lat - 41.587) < 1e-6 && Math.abs(s.lngLat.lng + 93.625) < 1e-6 && (await page.getByRole('dialog').count()) === 0, JSON.stringify(s))
  check('The link\'s parameters leave the address bar once it is open', !/[?&](place|name)=/.test(url), url)
  // A reload must not bring the link's place back (a new device does not remember places until asked to).
  await pickBySearch(page, 'Iowa City')
  await page.reload({ waitUntil: 'load' })
  await page.waitForTimeout(1500)
  const fresh = await page.evaluate(() => ({ label: window.__store.get().place?.name ?? null, url: location.search }))
  check("After a reload the link's place does not come back", fresh.label !== 'Des Moines' && !/place=/.test(fresh.url), JSON.stringify(fresh))
  done()
  await ctx.close()
  for (const bad of ['?place=999,5&name=Nowhere', '?place=abc&name=X', '?place=41.5&name=X']) {
    const b = await session({ geo: false, path: bad })
    await b.page.waitForTimeout(1500)
    const st = await b.page.evaluate(() => ({ place: window.__store.get().place, prompt: !!document.querySelector('[role="dialog"]') }))
    check(`A malformed link (${bad}) sets no place: the first-run choice shows as usual`, st.place === null && st.prompt, JSON.stringify(st))
    b.done()
    await b.ctx.close()
  }
}

// ---- 3. Trips: keep one, plan it again; recent destinations; Forget clears everything ----
{
  const { ctx, page, done } = await session()
  await allowLocation(page)
  await ready(page)
  await waitFor(page, () => { const s = window.__store.get(); return !!s.placeLabel && s.placeLabel !== 'Your location' })
  const home = (await state(page)).label
  const planned = () => waitFor(page, () => { const j = window.__store.get().journey; return j.routes.state === 'ready' && j.weather.state === 'ready' }, null, 120000)
  await openTrip(page)
  check('No shortcuts before any trip was planned', (await page.locator('.trip-shortcuts').count()) === 0)
  await page.getByRole('searchbox', { name: 'Destination' }).fill('Iowa City')
  await page.waitForTimeout(900)
  await page.getByRole('option').first().click()
  await planned()
  const dest = (await state(page)).to
  const saveTrip = page.locator('[data-action="save-trip"]')
  const h = (await saveTrip.boundingBox())?.height
  await saveTrip.click()
  const st = await stored(page)
  check('A planned trip can be kept: the button reads "Trip saved" (pressed, at least 44 px tall) and the trip is stored with its start and end', (await saveTrip.getAttribute('aria-pressed')) === 'true' && /Trip saved/.test(await saveTrip.innerText()) && h >= 44 && st.trips.length === 1 && st.trips[0].from.name === home && st.trips[0].to.name === dest, JSON.stringify(st.trips))
  check('The destination is remembered as a recent destination', st.dests.length === 1 && st.dests[0].name === dest, JSON.stringify(st.dests))
  await page.locator('.journey-dest').getByRole('button', { name: 'Change' }).click()
  await page.waitForTimeout(300)
  const text = await page.locator('.trip-shortcuts').innerText()
  check('With no destination chosen, the kept trip and the recent destination are listed', /Saved trips/.test(text) && /Recent destinations/.test(text) && text.includes(`${home.split(',')[0]} → ${dest.split(',')[0]}`), text.replace(/\n/g, ' | '))
  await page.screenshot({ path: `${OUT}/trip-shortcuts.png` })
  await page.locator('.trip-shortcuts .chip-main').first().click()
  await planned()
  check('A tap on the recent destination plans the trip to it', (await state(page)).to === dest)
  await page.locator('.journey-dest').getByRole('button', { name: 'Change' }).click()
  await page.locator('.trip-shortcuts .saved-main').first().click()
  await planned()
  const again = await state(page)
  check('A tap on the kept trip plans it again from the same start', again.to === dest && again.label === home, JSON.stringify(again))
  await page.locator('.journey-dest').getByRole('button', { name: 'Change' }).click()
  await page.locator('.trip-shortcuts .saved-list').getByRole('button', { name: /Remove/ }).click()
  check('Remove takes the kept trip off the list and off the device', (await stored(page)).trips.length === 0 && !/Saved trips/.test(await page.locator('.trip-shortcuts').innerText()))

  // Forget clears the kept places and trips and the recent destinations too.
  await openNow(page)
  await page.getByRole('button', { name: 'Change place' }).first().click()
  await page.locator('[data-action="save-place"]').click()
  await page.getByRole('dialog').getByRole('button', { name: 'Close' }).click()
  const beforeForget = await stored(page)
  await page.getByRole('button', { name: 'More', exact: true }).click()
  await page.locator('.forget-link').click()
  const confirmText = await page.locator('.forget-row').innerText()
  await page.locator('.forget-row').getByRole('button', { name: 'Forget', exact: true }).click()
  await page.waitForTimeout(300)
  const afterForget = await stored(page)
  check('"Forget my location and recent places" says it clears the saved places and trips, and clears them and the recent destinations', /saved places and trips/.test(confirmText) && beforeForget.saved.length === 1 && beforeForget.dests.length === 1 && afterForget.saved.length === 0 && afterForget.dests.length === 0 && afterForget.trips.length === 0, JSON.stringify({ beforeForget, afterForget }))
  done()
  await ctx.close()
}

await browser.close()
finish()
