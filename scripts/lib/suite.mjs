// What every check script starts and ends with, in one place: the arguments, the QA budget guard, the shots folder,
// the PASS / FAIL line and the exit code.
//   const { MOCK, BASE, OUT, check, finish } = suite('mapkey-check.mjs', 'e2e-shots/mapkey')
import { mkdirSync } from 'node:fs'
import { assertBudget } from './qa-budget.mjs'

export function suite(script, defaultOut) {
  const args = process.argv.slice(2)
  assertBudget(script)
  const [base, out] = args.filter((a) => !a.startsWith('--'))
  const OUT = out || defaultOut
  mkdirSync(OUT, { recursive: true })
  const outcomes = []
  return {
    MOCK: args.includes('--mock'),
    BASE: base || 'http://localhost:4173/',
    OUT,
    /** One PASS / FAIL line, with the evidence after a dash. */
    check(name, ok, evidence = '') {
      outcomes.push(!!ok)
      console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${evidence ? '  — ' + evidence : ''}`)
    },
    /** Print the tally and exit 1 if any check failed. */
    finish() {
      const passed = outcomes.filter(Boolean).length
      console.log(`${passed}/${outcomes.length} passed`)
      process.exit(passed === outcomes.length ? 0 : 1)
    },
  }
}
