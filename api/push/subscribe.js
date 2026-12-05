// POST   /api/push/subscribe  { subscription, zones: ['IAC153', …], more }  → add a device or replace what it follows
// DELETE /api/push/subscribe  { endpoint }                                   → remove the device and all kept for it
// What is stored is listed at the top of api/_lib/push.js. Nothing here is logged.
import { answer, config, parseSubscribe, readBody, subscribe, unsubscribe, upstash, validEndpoint } from '../_lib/push.js'

export default async function handler(req, res) {
  if (req.method !== 'POST' && req.method !== 'DELETE') return answer(res, 405, { error: 'POST or DELETE' })
  const c = config()
  if (!c) return answer(res, 503, { error: 'Alert notifications are not set up' })
  let body
  try {
    body = await readBody(req)
  } catch {
    return answer(res, 400, { error: 'A JSON body of at most 8 KB is required' })
  }
  const redis = upstash(c.url, c.token)
  try {
    if (req.method === 'DELETE') {
      if (!validEndpoint(body?.endpoint)) return answer(res, 400, { error: 'endpoint required' })
      await unsubscribe(redis, body.endpoint)
      return answer(res, 200, { ok: true })
    }
    const dev = parseSubscribe(body)
    if (!dev) return answer(res, 400, { error: 'A push subscription and 1 to 16 NWS zone codes are required' })
    await subscribe(redis, dev)
    return answer(res, 200, { ok: true, zones: dev.zones.length })
  } catch {
    return answer(res, 502, { error: 'The database could not be reached' })
  }
}
