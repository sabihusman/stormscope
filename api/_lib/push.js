// Alert notifications: the logic, with the database, the NWS request and the push sender passed in, so
// scripts/push-service-check.mjs can run all of it without a network, a key or a database.
//
// What the server keeps for a device that turned notifications on, and nothing else:
//   - its push address and the two keys the browser issued for it (needed to send to it),
//   - the NWS zone codes of the places it follows (a county or forecast zone each: no coordinates, no place names),
//   - whether it also wants watches and the wider set of warnings,
//   - the ids of alerts already sent to it (kept three days, so an alert is sent once).
import { createHash } from 'node:crypto'

/** Sent to every subscribed device. */
export const WARNINGS = ['Tornado Warning', 'Severe Thunderstorm Warning', 'Flash Flood Warning']
/** Sent only to devices that asked for more. */
export const MORE = ['Tornado Watch', 'Severe Thunderstorm Watch', 'Flood Watch', 'Flood Warning', 'Winter Storm Warning', 'Blizzard Warning', 'Ice Storm Warning']
export const EVENTS = [...WARNINGS, ...MORE]

export const MAX_ZONES = 16
const SENT_TTL_S = 3 * 24 * 3600
const ZONE = /^[A-Z]{2}[CZ]\d{3}$/
// The push services browsers use. Anything else is refused: the server posts to this address, so it must not be
// one a stranger picked.
const PUSH_HOSTS = [/^fcm\.googleapis\.com$/, /\.push\.services\.mozilla\.com$/, /\.notify\.windows\.com$/, /\.push\.apple\.com$/]

export const validZone = (z) => typeof z === 'string' && ZONE.test(z)
export const deviceId = (endpoint) => createHash('sha256').update(endpoint).digest('hex').slice(0, 32)

export function validEndpoint(endpoint) {
  if (typeof endpoint !== 'string' || endpoint.length > 1000) return false
  try {
    const u = new URL(endpoint)
    return u.protocol === 'https:' && PUSH_HOSTS.some((h) => h.test(u.hostname))
  } catch {
    return false
  }
}

/** A subscribe request's body → what is stored, or null when anything about it is off. */
export function parseSubscribe(body) {
  const sub = body?.subscription
  if (!sub || !validEndpoint(sub.endpoint)) return null
  const { p256dh, auth } = sub.keys ?? {}
  const b64 = (s, max) => typeof s === 'string' && s.length >= 16 && s.length <= max && /^[A-Za-z0-9_-]+=*$/.test(s)
  if (!b64(p256dh, 200) || !b64(auth, 60)) return null
  if (!Array.isArray(body.zones) || !body.zones.length || body.zones.length > MAX_ZONES || !body.zones.every(validZone)) return null
  return { endpoint: sub.endpoint, keys: { p256dh, auth }, zones: [...new Set(body.zones)], more: body.more === true }
}

const devKey = (id) => `push:dev:${id}`
const zoneKey = (z) => `push:zone:${z}`
const sentKey = (id) => `push:sent:${id}`
const ZONES_INDEX = 'push:zones'

async function readDevice(redis, id) {
  const [raw] = await redis.pipeline([['GET', devKey(id)]])
  try {
    return raw ? JSON.parse(raw) : null
  } catch {
    return null
  }
}

/** Add a device or replace what it follows. */
export async function subscribe(redis, dev, now = Date.now()) {
  const id = deviceId(dev.endpoint)
  const old = await readDevice(redis, id)
  const gone = (old?.zones ?? []).filter((z) => !dev.zones.includes(z))
  await redis.pipeline([
    ...gone.map((z) => ['SREM', zoneKey(z), id]),
    ['SET', devKey(id), JSON.stringify({ ...dev, at: now })],
    ...dev.zones.map((z) => ['SADD', zoneKey(z), id]),
    ['SADD', ZONES_INDEX, ...dev.zones],
  ])
  return id
}

/** Remove a device and everything kept for it. True when there was one. */
export async function unsubscribe(redis, endpoint) {
  const id = deviceId(endpoint)
  const old = await readDevice(redis, id)
  await redis.pipeline([...(old?.zones ?? []).map((z) => ['SREM', zoneKey(z), id]), ['DEL', devKey(id)], ['DEL', sentKey(id)]])
  return !!old
}

/** NWS active alerts → the ones this service sends: actual, not cancelled, not expired, an event on the list. */
export function sendable(features, now = Date.now()) {
  const out = []
  for (const f of features ?? []) {
    const a = f?.properties
    if (!a || !EVENTS.includes(a.event) || a.status !== 'Actual' || a.messageType === 'Cancel') continue
    const ends = Date.parse(a.ends ?? a.expires ?? '')
    if (Number.isFinite(ends) && ends <= now) continue
    const zones = (a.geocode?.UGC ?? []).filter(validZone)
    if (!zones.length || typeof a.id !== 'string') continue
    out.push({ id: a.id, event: a.event, ends: Number.isFinite(ends) ? ends : null, zones })
  }
  return out
}

/**
 * One run of the job: read the active alerts, find the devices following a zone each one covers, and send each
 * device each alert once. A device whose push address the push service reports gone (404 / 410) is removed. Any
 * other send failure is forgotten so the next run tries again.
 */
export async function runCheck({ redis, fetchAlerts, send, now = Date.now() }) {
  const alerts = sendable(await fetchAlerts(), now)
  const tally = { alerts: alerts.length, sent: 0, failed: 0, removed: 0 }
  if (!alerts.length) return tally
  const [followed] = await redis.pipeline([['SMEMBERS', ZONES_INDEX]])
  const live = new Set(followed ?? [])
  const zones = [...new Set(alerts.flatMap((a) => a.zones))].filter((z) => live.has(z))
  if (!zones.length) return tally
  const members = await redis.pipeline(zones.map((z) => ['SMEMBERS', zoneKey(z)]))
  const byZone = new Map(zones.map((z, i) => [z, members[i] ?? []]))
  // device id → the alerts for it, each with the device's zones the alert covers
  const work = new Map()
  for (const a of alerts) {
    for (const z of a.zones) {
      for (const id of byZone.get(z) ?? []) {
        const list = work.get(id) ?? work.set(id, new Map()).get(id)
        const hit = list.get(a.id) ?? list.set(a.id, { alert: a, zones: [] }).get(a.id)
        hit.zones.push(z)
      }
    }
  }
  const ids = [...work.keys()]
  const raws = await redis.pipeline(ids.map((id) => ['GET', devKey(id)]))
  for (let i = 0; i < ids.length; i++) {
    const id = ids[i]
    let dev = null
    try {
      dev = raws[i] ? JSON.parse(raws[i]) : null
    } catch {
      /* unreadable: treated as gone */
    }
    if (!dev) continue
    const wanted = [...work.get(id).values()].filter((h) => WARNINGS.includes(h.alert.event) || dev.more)
    if (!wanted.length) continue
    const fresh = await redis.pipeline([...wanted.map((h) => ['SADD', sentKey(id), h.alert.id]), ['EXPIRE', sentKey(id), SENT_TTL_S]])
    for (let k = 0; k < wanted.length; k++) {
      if (fresh[k] !== 1) continue // already sent
      const { alert, zones: hit } = wanted[k]
      let status = 0
      try {
        status = await send({ endpoint: dev.endpoint, keys: dev.keys }, { id: alert.id, event: alert.event, ends: alert.ends, zones: hit })
      } catch (e) {
        status = e?.statusCode ?? 0
      }
      if (status >= 200 && status < 300) tally.sent++
      else if (status === 404 || status === 410) {
        await unsubscribe(redis, dev.endpoint)
        tally.removed++
        break
      } else {
        await redis.pipeline([['SREM', sentKey(id), alert.id]])
        tally.failed++
      }
    }
  }
  return tally
}

/** The database: Upstash Redis over its REST API. `pipeline` takes Redis commands and gives back their results in order. */
export function upstash(url, token, fetchImpl = fetch) {
  return {
    async pipeline(commands) {
      if (!commands.length) return []
      const r = await fetchImpl(`${url.replace(/\/$/, '')}/pipeline`, { method: 'POST', headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' }, body: JSON.stringify(commands), signal: AbortSignal.timeout(10_000) })
      if (!r.ok) throw new Error(`database answered ${r.status}`)
      const out = await r.json()
      const bad = out.find((x) => x.error)
      if (bad) throw new Error('database refused a command')
      return out.map((x) => x.result)
    },
  }
}

/** What the functions read from the environment. Null when a piece is missing: the functions then answer 503. */
export function config(env = process.env) {
  const url = env.KV_REST_API_URL || env.UPSTASH_REDIS_REST_URL
  const token = env.KV_REST_API_TOKEN || env.UPSTASH_REDIS_REST_TOKEN
  const publicKey = env.VAPID_PUBLIC_KEY
  const privateKey = env.VAPID_PRIVATE_KEY
  if (!url || !token || !publicKey || !privateKey) return null
  return { url, token, publicKey, privateKey, subject: env.VAPID_SUBJECT || 'https://stormscope-two.vercel.app', cronSecret: env.CRON_SECRET || null, userAgent: env.NWS_USER_AGENT || 'StormScope alert notifications' }
}

export function alertsUrl() {
  return `https://api.weather.gov/alerts/active?status=actual&event=${EVENTS.map(encodeURIComponent).join(',')}`
}

/** Read a JSON body of at most 8 KB from a Node request (Vercel may already have parsed it). */
export async function readBody(req) {
  if (req.body && typeof req.body === 'object') return req.body
  if (typeof req.body === 'string') return JSON.parse(req.body)
  let s = ''
  for await (const chunk of req) {
    s += chunk
    if (s.length > 8192) throw new Error('too large')
  }
  return JSON.parse(s || '{}')
}

export function answer(res, status, body) {
  res.statusCode = status
  res.setHeader('Content-Type', 'application/json; charset=utf-8')
  res.setHeader('Cache-Control', 'no-store')
  res.end(JSON.stringify(body))
}
