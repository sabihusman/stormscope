// The alert-notification service's logic (api/_lib/push.js), without a network, a key or a database: an in-memory
// stand-in answers the Redis commands, and the "sender" records what it is handed.
//   what a subscribe request must look like; what is stored for a device (and that it holds no name or position);
//   which NWS alerts are sent; one alert once per device; watches only to devices that asked; a device whose push
//   address is gone is removed; a failed send is tried again on the next run; unsubscribe leaves nothing behind.
//   node scripts/push-service-check.mjs [base-url] [shots-dir] [--mock]   (node only; base-url ignored)
import { alertsUrl, config, deviceId, EVENTS, parseSubscribe, runCheck, sendable, subscribe, unsubscribe, validEndpoint, WARNINGS } from '../api/_lib/push.js'

const results = []
const check = (name, ok, ev = '') => {
  results.push(!!ok)
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${ev ? '  — ' + ev : ''}`)
}

function fakeRedis() {
  const kv = new Map()
  const sets = new Map()
  const set = (k) => sets.get(k) ?? sets.set(k, new Set()).get(k)
  const run = ([cmd, key, ...args]) => {
    if (cmd === 'GET') return kv.get(key) ?? null
    if (cmd === 'SET') return kv.set(key, args[0]) && 'OK'
    if (cmd === 'DEL') return Number(kv.delete(key)) + Number(sets.delete(key))
    if (cmd === 'SADD') { let n = 0; for (const a of args) if (!set(key).has(a)) { set(key).add(a); n++ } return n }
    if (cmd === 'SREM') { let n = 0; for (const a of args) n += Number(set(key).delete(a)); return n }
    if (cmd === 'SMEMBERS') return [...(sets.get(key) ?? [])]
    if (cmd === 'EXPIRE') return 1
    throw new Error(`unexpected command ${cmd}`)
  }
  return { kv, sets, calls: 0, async pipeline(cmds) { this.calls++; return cmds.map(run) } }
}

const NOW = Date.UTC(2026, 11, 5, 18, 0)
const sub = (n) => ({ endpoint: `https://fcm.googleapis.com/fcm/send/device-${n}`, keys: { p256dh: 'B'.repeat(87), auth: 'a'.repeat(22) } })
const alert = (over) => ({ properties: { id: 'urn:oid:1', event: 'Tornado Warning', status: 'Actual', messageType: 'Alert', ends: new Date(NOW + 30 * 60_000).toISOString(), geocode: { UGC: ['IAC153'] }, ...over } })

// ---- requests ----
check('A push address is accepted only on a browser push service, over https', validEndpoint(sub(1).endpoint) && validEndpoint('https://updates.push.services.mozilla.com/wpush/v2/x') && validEndpoint('https://web.push.apple.com/abc') && !validEndpoint('https://example.com/hook') && !validEndpoint('http://fcm.googleapis.com/x') && !validEndpoint('https://fcm.googleapis.com.evil.test/x'))
const good = parseSubscribe({ subscription: sub(1), zones: ['IAC153', 'IAZ060', 'IAC153'], more: false, name: 'Johnston', lngLat: { lat: 41.67, lng: -93.69 } })
check('A subscribe request keeps the address, the keys, the distinct zone codes and the "more" choice, and nothing else it was sent', good && JSON.stringify(Object.keys(good).sort()) === '["endpoint","keys","more","zones"]' && good.zones.join() === 'IAC153,IAZ060', JSON.stringify(good && Object.keys(good)))
check('Refused: no zones, a malformed zone, more than 16 zones, missing keys', !parseSubscribe({ subscription: sub(1), zones: [] }) && !parseSubscribe({ subscription: sub(1), zones: ['Polk'] }) && !parseSubscribe({ subscription: sub(1), zones: Array.from({ length: 17 }, (_, i) => `IAC${String(i).padStart(3, '0')}`) }) && !parseSubscribe({ subscription: { endpoint: sub(1).endpoint }, zones: ['IAC153'] }))

// ---- storage ----
const redis = fakeRedis()
const id1 = await subscribe(redis, parseSubscribe({ subscription: sub(1), zones: ['IAC153', 'IAZ060'], more: false }), NOW)
await subscribe(redis, parseSubscribe({ subscription: sub(2), zones: ['IAC153'], more: true }), NOW)
await subscribe(redis, parseSubscribe({ subscription: sub(3), zones: ['NEC055'], more: false }), NOW)
const stored = JSON.parse(redis.kv.get(`push:dev:${id1}`))
check('Stored for a device: address, keys, zones, the "more" choice and when; filed under a hash of the address', id1 === deviceId(sub(1).endpoint) && JSON.stringify(Object.keys(stored).sort()) === '["at","endpoint","keys","more","zones"]', JSON.stringify(Object.keys(stored)))
check('Each zone lists the devices following it', redis.sets.get('push:zone:IAC153').size === 2 && redis.sets.get('push:zone:NEC055').size === 1 && redis.sets.get('push:zones').has('IAZ060'))
await subscribe(redis, parseSubscribe({ subscription: sub(1), zones: ['IAC153'], more: false }), NOW)
check('Subscribing again replaces what the device follows (the dropped zone no longer lists it)', !redis.sets.get('push:zone:IAZ060').has(id1) && redis.sets.get('push:zone:IAC153').has(id1))

// ---- which alerts ----
const picked = sendable([
  alert({}),
  alert({ id: 'urn:oid:2', messageType: 'Cancel' }),
  alert({ id: 'urn:oid:3', status: 'Test' }),
  alert({ id: 'urn:oid:4', event: 'Dense Fog Advisory' }),
  alert({ id: 'urn:oid:5', ends: new Date(NOW - 60_000).toISOString() }),
  alert({ id: 'urn:oid:6', event: 'Flood Watch', ends: null, expires: new Date(NOW + 3_600_000).toISOString() }),
], NOW)
check('Sent: actual alerts of a listed type that have not ended. Not sent: cancellations, tests, other types, ended alerts', picked.map((a) => a.id).join() === 'urn:oid:1,urn:oid:6' && picked[0].ends === NOW + 30 * 60_000, picked.map((a) => a.id).join())
check('The NWS request names every type sent, and only actual alerts', EVENTS.every((e) => alertsUrl().includes(encodeURIComponent(e))) && alertsUrl().includes('status=actual') && WARNINGS.length === 3)

// ---- a run ----
const sent = []
const feed = [alert({}), alert({ id: 'urn:oid:6', event: 'Flood Watch' })]
const run = (send) => runCheck({ redis, fetchAlerts: async () => feed, send, now: NOW })
const t1 = await run(async (s, payload) => { sent.push({ to: s.endpoint, ...payload }); return 201 })
const to = (n) => sent.filter((s) => s.to === sub(n).endpoint).map((s) => s.event).sort().join()
check('A warning goes to every device following its zone; a watch only to the device that asked for more; a device in another zone gets nothing', t1.sent === 3 && to(1) === 'Tornado Warning' && to(2) === 'Flood Watch,Tornado Warning' && to(3) === '', JSON.stringify(t1))
check('What is sent carries the alert id, its type, when it ends and the matched zone: no text, no place', JSON.stringify(Object.keys(sent[0]).sort()) === '["ends","event","id","to","zones"]' && sent[0].zones.join() === 'IAC153', JSON.stringify(sent[0]))
const before = sent.length
const t2 = await run(async (s, payload) => { sent.push({ to: s.endpoint, ...payload }); return 201 })
check('The next run sends nothing again for the same alerts', t2.sent === 0 && sent.length === before, JSON.stringify(t2))

feed.push(alert({ id: 'urn:oid:7', event: 'Severe Thunderstorm Warning' }))
const t3 = await run(async (s) => { if (s.endpoint === sub(2).endpoint) { const e = new Error('gone'); e.statusCode = 410; throw e } if (s.endpoint === sub(1).endpoint) return 500; return 201 })
check('A device whose push address is gone (410) is removed; a failed send (500) is counted, not recorded as sent', t3.removed === 1 && t3.failed === 1 && !redis.kv.has(`push:dev:${deviceId(sub(2).endpoint)}`) && !redis.sets.get('push:zone:IAC153').has(deviceId(sub(2).endpoint)), JSON.stringify(t3))
const retry = []
const t4 = await run(async (s, payload) => { retry.push(payload.id); return 201 })
check('The failed send is tried again on the next run, once', t4.sent === 1 && retry.join() === 'urn:oid:7', JSON.stringify({ t4, retry }))

const calls = redis.calls
await runCheck({ redis, fetchAlerts: async () => [alert({ id: 'urn:oid:8', geocode: { UGC: ['TXC201'] } })], send: async () => 201, now: NOW })
check('An alert for a zone nobody follows costs one database request and sends nothing', redis.calls - calls === 1)

// ---- leaving ----
const had = await unsubscribe(redis, sub(1).endpoint)
check('Unsubscribe deletes the device, its sent list and its place in every zone', had && !redis.kv.has(`push:dev:${id1}`) && !redis.sets.has(`push:sent:${id1}`) && !redis.sets.get('push:zone:IAC153').has(id1))

// ---- configuration ----
check('Without the keys or the database the service reports itself not set up; with them it is', config({}) === null && config({ KV_REST_API_URL: 'https://x', KV_REST_API_TOKEN: 't', VAPID_PUBLIC_KEY: 'p' }) === null && !!config({ UPSTASH_REDIS_REST_URL: 'https://x', UPSTASH_REDIS_REST_TOKEN: 't', VAPID_PUBLIC_KEY: 'p', VAPID_PRIVATE_KEY: 's' }))

const passed = results.filter(Boolean).length
console.log(`${passed}/${results.length} passed`)
process.exit(passed === results.length ? 0 : 1)
