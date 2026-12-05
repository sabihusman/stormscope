// GET /api/push/check: one run of the alert job. Only a caller with the CRON_SECRET may run it (a scheduler sends
// `Authorization: Bearer <CRON_SECRET>`; Vercel's own cron does this by itself). Without a CRON_SECRET set, it
// refuses everyone.
//
// One request to the National Weather Service per run, whatever the number of devices: the active alerts of the
// types this service sends, for the whole country. Answers with counts only.
import webpush from 'web-push'
import { alertsUrl, answer, config, runCheck, upstash } from '../_lib/push.js'

export default async function handler(req, res) {
  const c = config()
  if (!c) return answer(res, 503, { error: 'Alert notifications are not set up' })
  if (!c.cronSecret || req.headers.authorization !== `Bearer ${c.cronSecret}`) return answer(res, 401, { error: 'Not allowed' })
  webpush.setVapidDetails(c.subject, c.publicKey, c.privateKey)
  try {
    const tally = await runCheck({
      redis: upstash(c.url, c.token),
      fetchAlerts: async () => {
        const r = await fetch(alertsUrl(), { headers: { Accept: 'application/geo+json', 'User-Agent': c.userAgent }, signal: AbortSignal.timeout(20_000) })
        if (!r.ok) throw new Error(`NWS answered ${r.status}`)
        return (await r.json()).features
      },
      // An hour to deliver to a phone that is off; "high" so a sleeping phone is woken.
      send: async (sub, payload) => (await webpush.sendNotification(sub, JSON.stringify(payload), { TTL: 3600, urgency: 'high' })).statusCode,
    })
    return answer(res, 200, tally)
  } catch (e) {
    return answer(res, 502, { error: String(e?.message ?? 'failed').slice(0, 80) })
  }
}
