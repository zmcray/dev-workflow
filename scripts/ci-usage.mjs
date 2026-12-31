#!/usr/bin/env node
// Prints what a repo's GitHub Actions cost and how long its pull requests wait, so a CI change can be
// compared before and after (rules/ci.md, D-058). Reads only; needs `gh` signed in.
//
// usage: ci-usage.mjs <owner>/<repo> [--days <1-90>] [--json] [--dir <path>]
//   --days <n>     how far back to look (default 7)
//   --json         print the numbers as JSON
//   --dir <path>   read runs.json and jobs-<run id>.json from disk instead of GitHub (offline tests)
//   exit 2 if some runs could not be read, so the totals are too low; exit 1 on a bad call
//
// Billed minutes: GitHub rounds every job up to a whole minute. A rerun lists its already-passed jobs again
// with the same times; those copies are counted once. Self-hosted minutes are shown but are not billed.
// A public repo's standard runners are free, so read its minutes as time, not cost.
// The output can hold a private repo's numbers: never paste those into this public repo.
import { execFile } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import { promisify } from 'node:util'

const run = promisify(execFile)
const SHORT_SECONDS = 45
const PARALLEL = 8

function usage(message) {
  console.error(`${message}\nusage: ci-usage.mjs <owner>/<repo> [--days <1-90>] [--json] [--dir <path>]`)
  process.exit(1)
}

function parseArgs(argv) {
  const opts = { days: 7, json: false, dir: null, repo: null }
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i]
    if (arg === '--json') opts.json = true
    else if (arg === '--days') opts.days = Number(argv[++i])
    else if (arg === '--dir') opts.dir = argv[++i] ?? usage('--dir needs a path')
    else if (arg.startsWith('-') || opts.repo) usage(`unknown argument: ${arg}`)
    else opts.repo = arg
  }
  if (!/^[\w.-]+\/[\w.-]+$/.test(opts.repo ?? '')) usage('name the repo as <owner>/<repo>')
  if (!Number.isInteger(opts.days) || opts.days < 1 || opts.days > 90) usage('--days takes a whole number from 1 to 90')
  return opts
}

async function api(route) {
  for (let attempt = 1; ; attempt++) {
    try {
      const { stdout } = await run('gh', ['api', route], { maxBuffer: 256 * 1024 * 1024 })
      return JSON.parse(stdout)
    } catch (error) {
      if (attempt === 3) throw error
      await new Promise(done => setTimeout(done, attempt * 1000))
    }
  }
}

async function pages(route, key) {
  const items = []
  for (let page = 1; ; page++) {
    const body = await api(`${route}&per_page=100&page=${page}`)
    items.push(...body[key])
    if (body[key].length < 100) return { items, total: body.total_count }
  }
}

async function pool(items, work) {
  const queue = [...items]
  await Promise.all(Array.from({ length: PARALLEL }, async () => {
    while (queue.length) await work(queue.shift())
  }))
}

// One request per day: GitHub returns at most 1,000 runs for one filtered search.
async function readFromGitHub({ repo, days }) {
  const now = Date.now()
  const stamp = ms => new Date(ms).toISOString().slice(0, 19) + 'Z'
  const windows = Array.from({ length: days }, (_, i) => [now - (i + 1) * 86400e3, now - i * 86400e3 - 1000])
  const runs = new Map()
  let cut = false
  await pool(windows, async ([from, to]) => {
    const { items, total } = await pages(`repos/${repo}/actions/runs?created=${stamp(from)}..${stamp(to)}`, 'workflow_runs')
    if (items.length < total) cut = true
    for (const item of items) runs.set(item.id, item)
  })
  if (cut) console.error('warning: a day had more runs than GitHub will list, so the totals are too low')
  return { runs: [...runs.values()], jobsOf: async id => (await pages(`repos/${repo}/actions/runs/${id}/jobs?filter=all`, 'jobs')).items }
}

function readFromDisk({ dir }) {
  const read = name => JSON.parse(fs.readFileSync(path.join(dir, name), 'utf8'))
  return { runs: read('runs.json').workflow_runs, jobsOf: async id => read(`jobs-${id}.json`).jobs }
}

function runnerClass(labels) {
  const text = labels.join(',').toLowerCase()
  if (text.includes('self-hosted')) return 'self-hosted'
  if (text.includes('macos')) return 'macos'
  if (text.includes('windows')) return 'windows'
  return text.includes('slim') ? 'linux-1-core' : 'linux'
}

const sum = list => list.reduce((a, b) => a + b, 0)
// Nearest rank: the smallest value that at least this share of the list does not exceed.
const rank = (list, share) => [...list].sort((a, b) => a - b)[Math.max(0, Math.ceil(share * list.length) - 1)]
const tenth = n => Math.round(n * 10) / 10
const byValue = object => Object.fromEntries(Object.entries(object).sort((a, b) => b[1] - a[1]))

function report(all, jobsByRun) {
  const finished = all.filter(r => r.status === 'completed')
  const out = { runs: 0, unreadRuns: 0, unfinishedRuns: all.length - finished.length, billedMinutes: 0, minutes: {},
    shortJobMinutes: 0, cancelledMinutes: 0, byEvent: {}, pullRequestWait: {}, byJob: [] }
  const jobs = new Map()
  const waits = {}
  for (const r of finished) {
    const listed = jobsByRun.get(r.id)
    if (!listed) { out.unreadRuns++; continue }
    out.runs++
    const seen = new Set()
    let end = 0
    for (const j of listed) {
      if (!j.started_at || !j.completed_at || j.conclusion === 'skipped' || !j.steps?.length) continue
      const key = [j.name, j.started_at, j.completed_at].join('|')
      if (seen.has(key)) continue
      seen.add(key)
      const done = Date.parse(j.completed_at)
      const seconds = Math.max(0, (done - Date.parse(j.started_at)) / 1000)
      const minutes = Math.max(1, Math.ceil(seconds / 60))
      const kind = runnerClass(j.labels ?? [])
      const billed = kind === 'self-hosted' ? 0 : minutes
      end = Math.max(end, done)
      out.minutes[kind] = (out.minutes[kind] ?? 0) + minutes
      out.billedMinutes += billed
      if (billed) out.byEvent[r.event] = (out.byEvent[r.event] ?? 0) + billed
      if (seconds < SHORT_SECONDS) out.shortJobMinutes += billed
      if (j.conclusion === 'cancelled') out.cancelledMinutes += billed
      const id = [r.name, j.name, kind].join('|')
      const row = jobs.get(id) ?? { workflow: r.name, job: j.name, runner: kind, billedMinutes: 0, seconds: [] }
      row.billedMinutes += billed
      row.seconds.push(seconds)
      jobs.set(id, row)
    }
    if (r.event === 'pull_request' && r.conclusion === 'success' && r.run_attempt === 1 && end)
      (waits[r.name] ??= []).push((end - Date.parse(r.created_at)) / 60000)
  }
  for (const [name, list] of Object.entries(waits))
    out.pullRequestWait[name] = { runs: list.length, medianMinutes: tenth(rank(list, 0.5)), p90Minutes: tenth(rank(list, 0.9)) }
  out.minutes = byValue(out.minutes)
  out.byEvent = byValue(out.byEvent)
  out.byJob = [...jobs.values()]
    .map(({ seconds, ...row }) => ({ ...row, runs: seconds.length, medianMinutes: tenth(rank(seconds, 0.5) / 60), totalMinutes: tenth(sum(seconds) / 60) }))
    .sort((a, b) => b.billedMinutes - a.billedMinutes || b.totalMinutes - a.totalMinutes)
  return out
}

function print(repo, days, out) {
  const share = n => out.billedMinutes ? ` (${Math.round(100 * n / out.billedMinutes)}%)` : ''
  if (out.unreadRuns) console.log(`INCOMPLETE: ${out.unreadRuns} of ${out.runs + out.unreadRuns} runs could not be read. The totals are too low.\n`)
  if (!out.runs) return console.log(`No finished runs in ${repo} in the last ${days} day(s).`)
  console.log(`${repo}, last ${days} day(s), ${out.runs} finished runs${out.unfinishedRuns ? `, ${out.unfinishedRuns} still going and left out` : ''}\n`)
  console.log('How long a pull request waits (green on the first try, queue included)')
  for (const [name, w] of Object.entries(out.pullRequestWait)) console.log(`  ${name}: median ${w.medianMinutes} min, 90th percentile ${w.p90Minutes} min, ${w.runs} runs`)
  if (!Object.keys(out.pullRequestWait).length) console.log('  no such runs')
  console.log(`\nBilled minutes: ${out.billedMinutes}`)
  for (const [kind, m] of Object.entries(out.minutes)) console.log(`  ${kind}: ${m}${kind === 'self-hosted' ? ' (not billed)' : ''}`)
  for (const [event, m] of Object.entries(out.byEvent)) console.log(`  on ${event}: ${m}${share(m)}`)
  console.log(`  jobs under ${SHORT_SECONDS} seconds: ${out.shortJobMinutes}${share(out.shortJobMinutes)}`)
  console.log(`  cancelled jobs: ${out.cancelledMinutes}${share(out.cancelledMinutes)}`)
  console.log('\nLargest jobs (billed minutes, runs, median minutes)')
  for (const j of out.byJob.slice(0, 15)) console.log(`  ${String(j.billedMinutes).padStart(6)}  ${String(j.runs).padStart(4)}  ${String(j.medianMinutes).padStart(6)}  ${j.workflow} / ${j.job} [${j.runner}]`)
}

const opts = parseArgs(process.argv.slice(2))
const source = opts.dir ? readFromDisk(opts) : await readFromGitHub(opts)
const jobsByRun = new Map()
await pool(source.runs.filter(r => r.status === 'completed'), async r => {
  try { jobsByRun.set(r.id, await source.jobsOf(r.id)) } catch { /* counted as unread in the report */ }
})
const out = report(source.runs, jobsByRun)
if (opts.json) console.log(JSON.stringify(out, null, 2))
else print(opts.repo, opts.days, out)
process.exitCode = out.unreadRuns ? 2 : 0
