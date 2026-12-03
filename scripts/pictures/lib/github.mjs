// Picture tools: every call to the GitHub CLI (`gh`), and the one place that decides which
// repo it talks to (Picture taking plan, "iPhone from CI (U3)"). The fetch tool's tests
// replace makeClient with a stub; everything else here is the real thing.
//
// WHICH REPO. owner/name comes from the product repo's own `origin` remote, read from its
// local git config with every GIT_* setting dropped, never from a commit's content or a
// flag. Only github.com is accepted, and a URL holding % is refused (git and the URL parser
// could read it differently). Every call names the repo: `gh api --hostname github.com
// repos/<owner>/<name>/...` (gh api has no --repo flag, so the repo is in the endpoint) and
// `gh run download --repo github.com/<owner>/<name>`.
//
// WHAT gh GETS. gh needs the user's GitHub sign-in, so it is the one picture-tool child that
// gets a credential. Its environment is built from an allow-list: PATH (absolute entries
// only), HOME, and, when the parent has them, GH_TOKEN, GITHUB_TOKEN, GH_CONFIG_DIR and
// XDG_CONFIG_HOME; plus GH_PROMPT_DISABLED=1, GH_NO_UPDATE_NOTIFIER=1 and NO_COLOR=1. A
// download also gets TMPDIR, set to a folder inside the caller's work folder, so the zip gh
// writes is removed with it. Nothing else of the parent shell reaches gh (no GH_HOST,
// GH_REPO, GH_ENTERPRISE_TOKEN, proxy settings or other keys). No token value or environment
// is printed or put in an error message; a token value gh itself echoes on stderr is
// replaced with [redacted]. This file never asks gh for a token (`gh auth token`).
//
// WHAT IT CALLS. Read-only calls only: `gh api --method GET` through getJson, always under
// repos/<owner>/<name>/, and `gh run download`. Each starts from an argument list with no
// shell, in its own process group, and stops at its own timeout or at the caller's overall
// deadline, whichever comes first; when it ends, its group gets TERM, then KILL after a
// grace period, whatever its first process did. An API call's standard output is capped
// and must be JSON; standard error keeps its last 4000 characters. A download can be
// watched: the caller's check runs a few times a second and, when it says stop, gh's group
// is killed. A signal handler in the command calls killAllGh().
//
// What it does not do: it does not check what gh downloads (the fetch tool reads every set
// as untrusted data), and gh itself unpacks the set: the watch only stops it once the
// unpacked folder passes the caller's limit.
//
// Exports:
//   parseGithubUrl(url) / repoFromOrigin(repoDir, { env })   'owner/name', or not_github
//   absolutePath(PATH) / cleanEnv(env)       the environment cleaning the command shares
//   DEFAULT_LIMITS                           ghMs, downloadMs, termGraceMs
//   makeClient({ repo, env, limits, deadline })
//     -> { getJson, listRuns, runArtifacts, runJobs, downloadArtifact }
//   iphoneRunsInProgress({ repoDir, workflow, env, limits, deadline })  for the simulator tool
//   killAllGh()                              for a signal handler
//
// Error codes: not_github, bad_endpoint, no_gh, gh_auth, disk_full, gh_failed, gh_timeout,
// gh_bad_output, timeout. Every gh error carries `call` (the endpoint path, or "run download
// <id> <artifact>") and `run_id` when the call names a run.

import { spawn } from 'node:child_process'
import os from 'node:os'
import path from 'node:path'
import { git } from './export.mjs'

const HOST = 'github.com'
// The names gh may get from the parent, when set. Everything else is dropped.
const GH_ENV_PASS = Object.freeze(['GH_TOKEN', 'GITHUB_TOKEN', 'GH_CONFIG_DIR', 'XDG_CONFIG_HOME'])
const GH_ENV_FIXED = Object.freeze({ GH_PROMPT_DISABLED: '1', GH_NO_UPDATE_NOTIFIER: '1', NO_COLOR: '1' })
// ghMs: one API call (they take about a second). downloadMs: one set (about 8 MB, a few
// seconds, on the product this was written for). termGraceMs: TERM before KILL.
export const DEFAULT_LIMITS = Object.freeze({ ghMs: 30_000, downloadMs: 120_000, termGraceMs: 3000 })
// 100 runs come to about 1 MB of JSON; an answer 30 times that is not a list this file reads.
const MAX_STDOUT = 32 * 1024 * 1024
const STDERR_TAIL = 4000
// Pages of 100 runs read at most when looking for an earlier set. The list is bounded above
// by the after run's creation time, so later runs never use up the pages.
const MAX_PAGES = 3
const WATCH_MS = 200
// Run states that hold or wait for a runner.
const BUSY_STATUSES = Object.freeze(['in_progress', 'queued', 'pending', 'waiting', 'requested'])

const OWNER = /^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})$/
const NAME = /^[A-Za-z0-9._-]{1,100}$/
const SLUG = /^[A-Za-z0-9-]{1,39}\/[A-Za-z0-9._-]{1,100}$/
const SHA = /^[0-9a-f]{40}$/
const ISO = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$/
const ARTIFACT = /^[A-Za-z0-9._-]{1,200}$/
const AUTH_WORDS = /gh auth login|not logged in|authentication required|bad credentials|HTTP 401/i
const DISK_WORDS = /no space left on device|ENOSPC|disk quota exceeded/i

const refuse = (code, message, extra) => Object.assign(new Error(message), { code, ...(extra ? { extra } : {}) })
const sleep = ms => new Promise(r => setTimeout(r, ms))

// ---------- the repo ----------

// owner/name from a remote URL on github.com, or null. Accepts https://[user@]github.com/o/n,
// ssh://git@github.com/o/n and git@github.com:o/n, each with or without .git.
export function parseGithubUrl(url) {
  if (typeof url !== 'string' || url.includes('%')) return null
  let rest
  const scp = /^[A-Za-z0-9._-]+@([^:/]+):(.+)$/.exec(url)
  if (scp && !url.includes('://')) {
    if (scp[1].toLowerCase() !== HOST) return null
    rest = scp[2]
  } else {
    let u
    try {
      u = new URL(url)
    } catch {
      return null
    }
    if (!['https:', 'ssh:'].includes(u.protocol) || u.hostname.toLowerCase() !== HOST) return null
    if (u.port && !['443', '22'].includes(u.port)) return null
    if (u.search || u.hash) return null
    rest = u.pathname.replace(/^\//, '')
  }
  const parts = rest.replace(/\/$/, '').replace(/\.git$/, '').split('/')
  if (parts.length !== 2) return null
  const [owner, name] = parts
  if (!OWNER.test(owner) || !NAME.test(name) || name === '.' || name === '..') return null
  return `${owner}/${name}`
}

// The repo every gh call names: origin's URL in the repo's own git config. The URL is never
// printed, since it may hold a token.
export function repoFromOrigin(repoDir, { env = process.env } = {}) {
  const r = git(repoDir, ['config', '--local', '--get', 'remote.origin.url'], { env: cleanEnv(env) })
  const slug = r.status === 0 ? parseGithubUrl(r.stdout.trim()) : null
  if (!slug) throw refuse('not_github', 'not_github: the repo\'s origin remote is not a github.com repo (https, ssh or git@github.com:owner/name); the tool talks only to github.com')
  return slug
}

// ---------- environments ----------

export function absolutePath(pathVar) {
  return (pathVar ?? '').split(':').filter(p => p.startsWith('/')).join(':') || '/usr/bin:/bin'
}

// The parent environment with every GIT_* name dropped and PATH cut to absolute entries.
// The parent is trusted; this stops accidents (a relative PATH entry, a stray GIT_DIR).
export function cleanEnv(env = process.env) {
  const out = {}
  for (const [k, v] of Object.entries(env)) if (typeof v === 'string' && !k.startsWith('GIT_')) out[k] = v
  out.PATH = absolutePath(env.PATH)
  return out
}

function ghEnv(parent) {
  const env = { PATH: absolutePath(parent.PATH), HOME: parent.HOME || os.homedir() }
  for (const name of GH_ENV_PASS) if (typeof parent[name] === 'string' && parent[name] !== '') env[name] = parent[name]
  return { ...env, ...GH_ENV_FIXED }
}

// Replaces every token value the parent holds with [redacted].
function redactor(parent) {
  const secrets = ['GH_TOKEN', 'GITHUB_TOKEN', 'GH_ENTERPRISE_TOKEN', 'GITHUB_ENTERPRISE_TOKEN']
    .map(n => parent?.[n]).filter(v => typeof v === 'string' && v.length >= 6)
  return text => secrets.reduce((t, s) => t.split(s).join('[redacted]'), text)
}

// ---------- process groups ----------

const live = new Set()

const groupAlive = pgid => {
  try {
    process.kill(-pgid, 0)
    return true
  } catch {
    return false
  }
}

async function endGroup(pgid, graceMs) {
  if (!pgid) return
  if (groupAlive(pgid)) {
    try { process.kill(-pgid, 'SIGTERM') } catch {}
    for (const end = Date.now() + graceMs; Date.now() < end && groupAlive(pgid);) await sleep(25)
    if (groupAlive(pgid)) try { process.kill(-pgid, 'SIGKILL') } catch {}
    for (let i = 0; i < 40 && groupAlive(pgid); i++) await sleep(25)
  }
  live.delete(pgid)
}

// For a signal handler: KILL every gh group at once.
export function killAllGh() {
  for (const pgid of live) try { process.kill(-pgid, 'SIGKILL') } catch {}
}

// Runs gh with an argument list (no shell) in its own group. Resolves its standard output.
// `deadline` is the whole fetch's end: a call it cuts short fails with timeout, not
// gh_timeout. `watch` (optional) returns an error to stop the call with, or null.
async function runGh(args, { env, parent, timeoutMs, termGraceMs, deadline, call, extra = {}, watch, json = true }) {
  const fail = (code, words) => refuse(code, `${code}: gh ${call}${words}`, { call, ...extra })
  const left = deadline ? deadline - Date.now() : Infinity
  if (left <= 0) throw fail('timeout', ': not started, the fetch is past its overall limit')
  const byDeadline = left < timeoutMs
  const limit = Math.min(timeoutMs, left)
  const redact = redactor(parent)
  const child = spawn('gh', args, { env, stdio: ['ignore', 'pipe', 'pipe'], detached: true })
  if (child.pid) live.add(child.pid)
  const out = []
  let outBytes = 0
  let tooMuch = false
  let tail = ''
  let stopped = null
  const killNow = () => { try { process.kill(-child.pid, 'SIGKILL') } catch {} }
  child.stdout.on('data', d => {
    outBytes += d.length
    if (json && outBytes > MAX_STDOUT) {
      tooMuch = true
      killNow()
    } else if (json) out.push(d)
  })
  child.stderr.on('data', d => { tail = (tail + d).slice(-STDERR_TAIL) })
  let timer
  let poll
  try {
    await new Promise((resolve, reject) => {
      timer = setTimeout(() => reject(byDeadline
        ? fail('timeout', `: stopped at the fetch's overall limit`)
        : fail('gh_timeout', ` took over ${limit / 1000} s`)), limit)
      if (watch) {
        poll = setInterval(() => {
          if (stopped) return
          try {
            stopped = watch()
          } catch (e) {
            stopped = e
          }
          if (stopped) {
            stopped.extra = { call, ...extra, ...(stopped.extra ?? {}) }
            killNow()
            reject(stopped)
          }
        }, WATCH_MS)
      }
      child.on('error', e => reject(e.code === 'ENOENT'
        ? refuse('no_gh', 'no_gh: the GitHub CLI (gh) is not on PATH', { call, ...extra })
        : fail('gh_failed', `: ${redact(e.message)}`)))
      child.on('close', (status, signal) => {
        if (stopped) return reject(stopped)
        if (tooMuch) return reject(fail('gh_bad_output', ` wrote over ${MAX_STDOUT} bytes`))
        if (status === 0) return resolve()
        const words = redact(tail.trim()).split('\n').slice(-5).join(' | ')
        if (status === 4 || AUTH_WORDS.test(tail)) return reject(fail('gh_auth', ` needs a GitHub sign-in (gh auth login): ${words}`))
        if (DISK_WORDS.test(tail)) return reject(fail('disk_full', ` ran out of disk space: ${words}`))
        reject(fail('gh_failed', ` exited ${status ?? signal}: ${words}`))
      })
    })
  } finally {
    clearTimeout(timer)
    clearInterval(poll)
    child.stdout.destroy()
    child.stderr.destroy()
    // Anything it left behind in its group goes too.
    await endGroup(child.pid, termGraceMs)
  }
  return Buffer.concat(out).toString('utf8')
}

// ---------- normalizing what the API says ----------

const str = v => (typeof v === 'string' ? v : null)

// A run as the tools use it, or null when a field is missing or not plain.
function normalizeRun(r) {
  if (!r || typeof r !== 'object') return null
  const run = {
    id: r.id,
    attempt: r.run_attempt ?? 1,
    head_sha: str(r.head_sha),
    head_branch: str(r.head_branch),
    event: str(r.event),
    status: str(r.status),
    conclusion: str(r.conclusion),
    path: str(r.path),
    created_at: str(r.created_at),
    started_at: str(r.run_started_at) ?? str(r.created_at),
    updated_at: str(r.updated_at),
    repo: str(r.repository?.full_name),
  }
  if (!Number.isSafeInteger(run.id) || run.id <= 0 || !Number.isSafeInteger(run.attempt) || run.attempt < 1) return null
  if (!run.head_sha || !SHA.test(run.head_sha) || !run.status || !ISO.test(run.created_at ?? '') || !ISO.test(run.started_at ?? '')) return null
  if (run.updated_at && !ISO.test(run.updated_at)) run.updated_at = null
  // A workflow path may carry @<ref> for some runs; the file is what counts.
  if (run.path) run.path = run.path.replace(/@.*$/, '')
  return run
}

function normalizeArtifact(a) {
  if (!a || typeof a !== 'object') return null
  const art = { id: a.id, name: str(a.name), size: a.size_in_bytes, expired: a.expired === true, created_at: str(a.created_at) }
  if (!Number.isSafeInteger(art.id) || !art.name || art.name.length > 200 || !Number.isSafeInteger(art.size) || art.size < 0 || !ISO.test(art.created_at ?? '')) return null
  return art
}

function listOf(j, key, call) {
  if (!Array.isArray(j?.[key])) throw refuse('gh_bad_output', `gh_bad_output: gh ${call} answered without ${key}`, { call })
  return j[key]
}

// ---------- the client ----------

const workflowId = workflow => encodeURIComponent(path.posix.basename(workflow))
const runIdOf = endpoint => {
  const m = /^actions\/runs\/(\d+)\//.exec(endpoint)
  return m ? { run_id: Number(m[1]) } : {}
}

// The gh calls the tools make, bound to one repo. `deadline` (ms since the epoch) stops
// every call at the caller's overall limit.
export function makeClient({ repo, env = process.env, limits = {}, deadline } = {}) {
  if (typeof repo !== 'string' || !SLUG.test(repo)) throw refuse('not_github', 'not_github: no repo to talk to')
  const L = { ...DEFAULT_LIMITS, ...limits }
  const parent = cleanEnv(env)
  const childEnv = ghEnv(parent)
  const base = { parent, termGraceMs: L.termGraceMs, deadline }

  // A GET of repos/<owner>/<name>/<endpoint>, parsed as JSON. The endpoint is relative: no
  // leading slash, no scheme, and no .. in its path.
  async function getJson(endpoint) {
    const [p] = typeof endpoint === 'string' ? endpoint.split('?') : ['']
    if (!p || p.startsWith('/') || p.split('/').some(s => s === '..' || s === '.') || p.includes('..') ||
        /^[A-Za-z][A-Za-z0-9+.-]*:/.test(endpoint) || endpoint.includes('://') || /[\s\0\\]/.test(endpoint))
      throw refuse('bad_endpoint', `bad_endpoint: "${String(endpoint).slice(0, 100)}" is not a relative API path under the repo`)
    const call = `api ${p}`
    const extra = runIdOf(p)
    const text = await runGh(['api', '--hostname', HOST, '--method', 'GET', `repos/${repo}/${endpoint}`], { ...base, env: childEnv, timeoutMs: L.ghMs, call, extra })
    try {
      return JSON.parse(text)
    } catch {
      throw refuse('gh_bad_output', `gh_bad_output: gh ${call} did not answer with JSON`, { call, ...extra })
    }
  }

  return {
    getJson,
    // Runs of one workflow file on one branch, as { runs, capped }. headSha: the runs for
    // that commit (one page). Otherwise the successful runs created from `since`
    // (YYYY-MM-DD) up to `until` (an ISO time), newest first, at most 3 pages; capped is true
    // when the last page read was full. The API's filters only narrow the list: the caller
    // checks every field again.
    async listRuns({ workflow, branch, headSha, since, until }) {
      const runsAt = `actions/workflows/${workflowId(workflow)}/runs?branch=${encodeURIComponent(branch)}`
      if (headSha) {
        if (!SHA.test(headSha)) throw refuse('bad_commit', 'bad_commit: not a full commit id')
        const j = await getJson(`${runsAt}&head_sha=${headSha}&per_page=100`)
        return { runs: listOf(j, 'workflow_runs', 'api runs').map(normalizeRun).filter(Boolean), capped: false }
      }
      const created = encodeURIComponent(until ? `${since}..${until}` : `>=${since}`)
      const runs = []
      for (let page = 1; page <= MAX_PAGES; page++) {
        const raw = listOf(await getJson(`${runsAt}&status=success&created=${created}&per_page=100&page=${page}`), 'workflow_runs', 'api runs')
        runs.push(...raw.map(normalizeRun).filter(Boolean))
        if (raw.length < 100) return { runs, capped: false }
      }
      return { runs, capped: true }
    },
    // Every artifact of a run, all attempts.
    async runArtifacts(runId) {
      const j = await getJson(`actions/runs/${Number(runId)}/artifacts?per_page=100`)
      return listOf(j, 'artifacts', `api actions/runs/${Number(runId)}/artifacts`).map(normalizeArtifact).filter(Boolean)
    },
    // The jobs of a run's latest attempt: { name, status, conclusion }.
    async runJobs(runId) {
      const j = await getJson(`actions/runs/${Number(runId)}/jobs?filter=latest&per_page=100`)
      return listOf(j, 'jobs', `api actions/runs/${Number(runId)}/jobs`)
        .filter(x => x && typeof x.name === 'string').map(x => ({ name: x.name, status: str(x.status), conclusion: str(x.conclusion) }))
    },
    // Downloads one artifact by its exact name into dir (which must exist and be empty).
    // tmpDir: gh's TMPDIR. watch: see runGh.
    async downloadArtifact({ runId, name, dir, tmpDir, watch }) {
      const call = `run download ${runId} ${String(name).slice(0, 200)}`
      if (!Number.isSafeInteger(runId) || runId <= 0) throw refuse('gh_bad_output', 'gh_bad_output: a run id that is not a number', { call })
      if (typeof name !== 'string' || !ARTIFACT.test(name) || name.startsWith('-') || name.startsWith('.'))
        throw refuse('gh_bad_output', 'gh_bad_output: an artifact name that is not plain', { call, run_id: runId })
      const dlEnv = tmpDir ? { ...childEnv, TMPDIR: tmpDir } : childEnv
      await runGh(['run', 'download', String(runId), '--repo', `${HOST}/${repo}`, '--name', name, '--dir', dir],
        { ...base, env: dlEnv, timeoutMs: L.downloadMs, call, extra: { run_id: runId }, watch, json: false })
    },
  }
}

// For the simulator tool (U4): is a run of the iPhone workflow file holding or waiting for a
// runner in this repo, on any branch and for any event? One call per state (in_progress,
// queued, pending, waiting, requested). Returns { in_progress, runs: [{ id, status,
// head_branch, event }] }. A throw means the answer is unknown: the caller must read it as
// busy.
export async function iphoneRunsInProgress({ repoDir, workflow, env = process.env, limits = {}, deadline } = {}) {
  const client = makeClient({ repo: repoFromOrigin(repoDir, { env }), env, limits, deadline })
  const runs = []
  for (const status of BUSY_STATUSES) {
    const j = await client.getJson(`actions/workflows/${workflowId(workflow)}/runs?status=${status}&per_page=100`)
    for (const r of listOf(j, 'workflow_runs', 'api runs').map(normalizeRun).filter(Boolean))
      if (r.status !== 'completed' && r.path === workflow && !runs.some(x => x.id === r.id))
        runs.push({ id: r.id, status: r.status, head_branch: r.head_branch, event: r.event })
  }
  return { in_progress: runs.length > 0, runs }
}
