/**
 * The name in plain words. Alerts keep their official name; "SPC Day 2 general thunderstorms" becomes
 * "Thunderstorms possible", and the risk levels say where they stand on SPC's scale of five.
 */
export function plainName(h: { tier: string; event: string }): string {
  const m = h.tier === 'outlook' ? /^SPC Day \d (.+)$/.exec(h.event) : null
  if (!m) return h.event
  const what = m[1]
  const level = ['Marginal risk', 'Slight risk', 'Enhanced risk', 'Moderate risk', 'High risk'].indexOf(what)
  if (what === 'general thunderstorms') return 'Thunderstorms possible'
  if (level >= 0) return `Severe storm risk: ${what.slice(0, -5).toLowerCase()} (${level + 1} of 5)`
  if (what === 'tornado significant (hatched)') return 'Strong tornadoes possible'
  if (what === 'severe significant (hatched)') return 'Very severe storms possible'
  const pct = /^(tornado|severe) (\d+) %$/.exec(what)
  if (pct) return `${pct[1] === 'tornado' ? 'Tornado' : 'Severe storm'} chance nearby: ${pct[2]}%`
  return h.event
}
