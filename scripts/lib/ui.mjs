// Shared navigation helpers for the suites (conditions-first shell: Now / Map / Trip / More).
export const settle = (page, ms = 400) => page.waitForTimeout(ms)

/** First-run prompt (only shown when the browser has not already granted location). */
export const allowLocation = (page, timeout = 4000) => page.getByRole('dialog').getByRole('button', { name: 'Use my location' }).click({ timeout }).catch(() => {})

export const openNow = async (page) => { await page.getByRole('button', { name: /^Now/ }).click(); await settle(page) }
export const openMap = async (page) => { await page.getByRole('button', { name: 'Map', exact: true }).click(); await settle(page, 600) }
export const openTrip = async (page) => { await page.getByRole('button', { name: 'Trip', exact: true }).click(); await settle(page) }
/** More → a page: 'Flood risk' | 'Rivers & gauges' | 'Station observations' | 'Settings' | 'Data sources & freshness'. */
export const openMore = async (page, title) => {
  await page.getByRole('button', { name: 'More', exact: true }).click()
  await settle(page, 250)
  const back = page.getByRole('button', { name: 'Back to More' })
  if (await back.count()) { await back.click(); await settle(page, 200) }
  if (title) {
    await page.getByRole('button', { name: new RegExp(`^${title.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}`) }).click()
    await settle(page, 500)
  }
}
/** More → Rivers & gauges, then wait for the full tier (thresholds + USGS sites) — gauges load only when something shows them. */
export const openRivers = async (page, timeout = 30000) => {
  await openMore(page, 'Rivers & gauges')
  const t0 = Date.now()
  while (Date.now() - t0 < timeout) {
    const ok = await page.evaluate(() => { const s = window.__store.get(); return (s.rivers.state === 'ready' && s.riversTier === 'full') || s.rivers.state === 'error' || !!s.rivers.error }).catch(() => false)
    if (ok) break
    await page.waitForTimeout(250)
  }
  await settle(page, 300)
}
/** Phones show the playback control as a pill; expand it into the full bar (scrubber, horizon, scale) when needed. */
export const expandPlayback = async (page) => {
  const label = page.locator('.playpill .pill-label')
  if (await label.count()) {
    await label.click()
    await settle(page, 400)
  }
}
export const pageText = (page) => page.locator('.page-body').innerText()
/** Trip's technical notes ("How this was checked": every stop, the sources, the road sensors) are folded away; open them. */
export const openChecked = (page) => page.evaluate(() => document.querySelectorAll('.trip-checked').forEach((d) => { d.open = true }))
/** The whole Trip screen's text, the folded notes included. */
export const tripText = async (page) => { await openChecked(page); return page.locator('.screen.trip').innerText() }
/** Trip → Edit → End trip (the trip is cleared; the destination search is back). */
export const endTrip = async (page) => { await page.locator('[data-action="edit-trip"]').click(); await page.locator('[data-action="end-trip"]').click() }
export const sheetText = (page) => page.locator('.sheet-body').innerText()
export const setSheet = async (page, mode) => { await page.evaluate((m) => window.__store.set({ sheet: m }), mode); await settle(page, 450) }
export const setLayers = async (page, patch) => { await page.evaluate((p) => window.__store.set((s) => ({ layers: { ...s.layers, ...p } })), patch); await settle(page, 300) }
/** Units via More → Settings. */
export const setUnits = async (page, which) => { await openMore(page, 'Settings'); await page.getByRole('radio', { name: new RegExp(which) }).click(); await settle(page, 200) }
/** Open the place picker from whatever screen shows a place row / chip, then search. */
export const searchPlace = async (page, query) => {
  await page.getByRole('button', { name: 'Change place' }).first().click()
  await settle(page, 300)
  const search = page.getByRole('button', { name: /Search for a place/ })
  if (await search.count()) await search.click()
  await page.getByRole('dialog').getByRole('searchbox').fill(query)
}
/** Trip → Compare times → Pick another time: leave `minutes` from now (the page's clock). */
export const leaveIn = async (page, minutes) => {
  await page.locator('[data-action="compare-times"]').click()
  await page.locator('[data-action="pick-time"]').click()
  const local = await page.evaluate((m) => { const d = new Date(Date.now() + m * 60_000); const p = (n) => String(n).padStart(2, '0'); return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}T${p(d.getHours())}:${p(d.getMinutes())}` }, minutes)
  await page.locator('.trip-dialog input[type="datetime-local"]').fill(local)
  await page.locator('.trip-dialog').getByRole('button', { name: 'Leave at this time' }).click()
}
