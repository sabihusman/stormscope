// GET /api/push/config → { key, warnings, more }: the public key a browser needs to subscribe, and the alert types.
// { key: null } until the project's owner has set the push keys and the database: the app then shows no notification
// controls. (Answered with 200, not an error status, so the browser's console stays clean on every open.)
import { answer, config, MORE, WARNINGS } from '../_lib/push.js'

export default function handler(req, res) {
  if (req.method !== 'GET') return answer(res, 405, { error: 'GET only' })
  const c = config()
  if (!c) return answer(res, 200, { key: null })
  return answer(res, 200, { key: c.publicKey, warnings: WARNINGS, more: MORE })
}
