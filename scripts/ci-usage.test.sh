#!/usr/bin/env bash
# Tests scripts/ci-usage.mjs offline, against a small set of runs whose right answer is worked out by hand.
set -euo pipefail
export SCRIPT="$(cd "$(dirname "$0")" && pwd)/ci-usage.mjs"
node <<'NODE'
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { spawnSync } = require('node:child_process')
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ci-usage-'))
const T0 = Date.parse('2026-12-01T00:00:00Z')
const at = s => new Date(T0 + s * 1000).toISOString().replace('.000', '')
const job = (name, start, secs, extra = {}) => ({
  name, started_at: at(start), completed_at: at(start + secs), conclusion: 'success', run_attempt: 1,
  labels: ['ubuntu-latest'], steps: [{ name: 'x' }], ...extra,
})
const run = (id, extra = {}) => ({
  id, name: 'CI', event: 'pull_request', status: 'completed', conclusion: 'success', run_attempt: 1, created_at: at(0), ...extra,
})
const write = (runs, jobs) => {
  fs.rmSync(dir, { recursive: true, force: true })
  fs.mkdirSync(dir)
  fs.writeFileSync(path.join(dir, 'runs.json'), JSON.stringify({ workflow_runs: runs }))
  for (const [id, list] of Object.entries(jobs)) fs.writeFileSync(path.join(dir, `jobs-${id}.json`), JSON.stringify({ jobs: list }))
}
const call = (...args) => spawnSync('node', [process.env.SCRIPT, 'me/repo', '--dir', dir, ...args], { encoding: 'utf8' })
const json = () => { const r = call('--json'); assert.equal(r.status, 0, r.stderr); return JSON.parse(r.stdout) }
let n = 0
const test = (name, fn) => { fn(); n++; console.log(`ok   ${name}`) }

test('each job rounds up to a whole minute, and an exact minute is not rounded further', () => {
  write([run(1)], { 1: [job('a', 0, 61), job('b', 0, 60), job('c', 0, 5)] })
  assert.equal(json().minutes['linux'], 4)
})
test('a rerun copies its passed jobs, and a copy is counted once', () => {
  const passed = job('a', 0, 120)
  write([run(1, { run_attempt: 2 })], { 1: [passed, { ...passed, run_attempt: 2 }, job('b', 0, 60, { conclusion: 'failure' }), job('b', 300, 60, { run_attempt: 2 })] })
  assert.equal(json().minutes['linux'], 4)
})
test('skipped, unstarted and unfinished jobs bill nothing', () => {
  write([run(1)], { 1: [job('a', 0, 60, { conclusion: 'skipped' }), job('b', 0, 60, { steps: [] }), job('c', 0, 60, { completed_at: null }), job('d', 0, 30)] })
  assert.equal(json().minutes['linux'], 1)
})
test('runner classes are kept apart, and self-hosted is never billed', () => {
  write([run(1)], { 1: [job('a', 0, 60), job('b', 0, 60, { labels: ['ubuntu-slim'] }), job('c', 0, 60, { labels: ['macos-15'] }),
    job('d', 0, 60, { labels: ['self-hosted', 'macOS', 'imac'] }), job('e', 0, 60, { labels: ['windows-latest'] })] })
  const out = json()
  assert.deepEqual(out.minutes, { linux: 1, 'linux-1-core': 1, macos: 1, 'self-hosted': 1, windows: 1 })
  assert.equal(out.billedMinutes, 4)
})
test('short jobs and cancelled jobs are totalled from billed minutes only', () => {
  write([run(1)], { 1: [job('a', 0, 10), job('b', 0, 44), job('c', 0, 45), job('d', 0, 100, { conclusion: 'cancelled' }), job('e', 0, 10, { labels: ['self-hosted'] })] })
  const out = json()
  assert.equal(out.shortJobMinutes, 2)
  assert.equal(out.cancelledMinutes, 2)
})
test('the wait covers queue time, and only first-attempt green pull request runs count', () => {
  write([run(1), run(2), run(3), run(4, { event: 'schedule' }), run(5, { conclusion: 'failure' }), run(6, { run_attempt: 2 })], {
    1: [job('a', 60, 60)], 2: [job('a', 60, 240)], 3: [job('a', 60, 540)], 4: [job('a', 0, 6000)], 5: [job('a', 0, 6000)], 6: [job('a', 0, 6000)] })
  assert.deepEqual(json().pullRequestWait, { CI: { runs: 3, medianMinutes: 5, p90Minutes: 10 } })
})
test('minutes are split by event and by job', () => {
  write([run(1), run(2, { event: 'schedule', name: 'Nightly' })], { 1: [job('a', 0, 60)], 2: [job('a', 0, 120)] })
  const out = json()
  assert.deepEqual(out.byEvent, { schedule: 2, pull_request: 1 })
  assert.deepEqual(out.byJob.map(j => [j.workflow, j.job, j.billedMinutes, j.runs]), [['Nightly', 'a', 2, 1], ['CI', 'a', 1, 1]])
})
test('a run whose jobs cannot be read makes the report say it is incomplete, and exit 2', () => {
  write([run(1), run(2)], { 1: [job('a', 0, 60)] })
  const r = call()
  assert.equal(r.status, 2)
  assert.match(r.stdout, /INCOMPLETE: 1 of 2 runs/)
})
test('an unfinished run is left out and named, not counted as unreadable', () => {
  write([run(1), run(2, { status: 'in_progress', conclusion: null })], { 1: [job('a', 0, 60)] })
  const out = json()
  assert.equal(out.runs, 1)
  assert.equal(out.unfinishedRuns, 1)
})
test('no runs is a plain answer, not a crash', () => {
  write([], {})
  const r = call()
  assert.equal(r.status, 0, r.stderr)
  assert.match(r.stdout, /No finished runs/)
})
test('a bad repo name or day count is refused before any call', () => {
  for (const args of [['nope'], ['me/repo', '--days', '0'], ['me/repo', '--days', 'x'], ['me/repo', '--what'], []]) {
    const r = spawnSync('node', [process.env.SCRIPT, ...args], { encoding: 'utf8' })
    assert.equal(r.status, 1, args.join(' '))
    assert.match(r.stderr, /usage:/)
  }
})
fs.rmSync(dir, { recursive: true, force: true })
console.log(`\n${n} tests passed`)
NODE
