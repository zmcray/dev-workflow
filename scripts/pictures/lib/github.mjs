// Picture tools: every call to the GitHub CLI (`gh`), and the one place that decides which
// repo it talks to (Picture taking plan, "iPhone from CI (U3)"). The fetch tool's tests
// replace makeClient with a stub; everything else here is the real thing.
//
// WHICH REPO. owner/name comes from the product repo's own `origin` remote, read from its
// local git config, never from a commit's content or a flag. Only github.com is accepted.
// Every call names it: `gh api --hostname github.com repos/<owner>/<name>/...` (gh api has
// no --repo flag, so the repo is in the endpoint) and `gh run download --repo
// github.com/<owner>/<name>`.
//
// WHAT gh GETS. gh needs the user's GitHub sign-in, so it is the one picture-tool child that
// gets a credential. Its environment is built from an allow-list: PATH (absolute entries
// only), HOME, and, when the parent has them, GH_TOKEN, GITHUB_TOKEN, GH_CONFIG_DIR and
// XDG_CONFIG_HOME; plus GH_PROMPT_DISABLED=1, GH_NO_UPDATE_NOTIFIER=1 and NO_COLOR=1. Nothing
// else of the parent shell reaches it (no GH_HOST, GH_REPO, GH_ENTERPRISE_TOKEN, proxy
// settings or other keys). No token value or environment is printed, logged or put in an
// error message; a token value gh itself echoes on stderr is replaced with [redacted]. This
// file never asks gh for a token (`gh auth token`).
//
// WHAT IT CALLS. Read-only calls only: `gh api --method GET` (runs, artifacts, jobs) and `gh
// run download`. Each starts from an argument list with no shell, in its own process group,
// bounded by a timeout; when it ends, its group gets TERM, then KILL after a grace period,
// whatever its first process did. Standard output is capped and must be JSON; standard error
// keeps its last 4000 characters. A signal handler in the command calls killAllGh().
//
// What it does not do: it does not check what gh downloads (the fetch tool reads every set
// as untrusted data), and it cannot stop gh from unpacking a large set before the tool looks.
//
//   repoFromOrigin(repoDir)                    'owner/name', or not_github
//   ghEnv(parentEnv)                           the environment gh gets
//   makeClient({ repo, env, limits, deadline }) -> { listRuns, runArtifacts, runJobs, downloadArtifact }
//   iphoneRunsInProgress({ repoDir, workflow, env, limits })  for the simulator tool (U4)
//   killAllGh() / endAllGh()                   end every gh group still running
//
// Error codes: not_github, no_gh, gh_failed, gh_timeout, gh_bad_output, timeout.

import { spawn } from 'node:child_process'
import os from 'node:os'
import path from 'node:path'
import { git } from './export.mjs'

export const HOST = 'github.com'
// The names gh may get from the parent, when set. Everything else is dropped.
export const GH_ENV_PASS = Object.freeze(['GH_TOKEN', 'GITHUB_TOKEN', 'GH_CONFIG_DIR', 'XDG_CONFIG_HOME'])
const GH_ENV_FIXED = Object.freeze({ GH_PROMPT_DISABLED: '1', GH_NO_UPDATE_NOTIFIER: '1', NO_COLOR: '1' })
const DEFAULT_LIMITS = { ghMs: 30_000, downloadMs: 120_000, termGraceMs: 3000 }
const MAX_STDOUT = 32 * 1024 * 1024
const STDERR_TAIL = 4000
// Pages of 100 runs read at most when looking for an earlier set.
const MAX_PAGES = 3

const OWNER = /^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})$/
const NAME = /^[A-Za-z0-9._-]{1,100}$/
const SHA = /^[0-9a-f]{40}$/
const ISO = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$/
const PLAIN = /^[A-Za-z0-9._-]{1,200}$/

const refuse = (code, message) => Object.assign(new Error(message), { code })
const sleep = ms => new Promise(r => setTimeout(r, ms))

// ---------- the repo ----------

// owner/name from a remote URL on github.com, or null. Accepts https://[user@]github.com/o/n,
// ssh://git@github.com/o/n and git@github.com:o/n, each with or without .git.
export function parseGithubUrl(url) {
  if (typeof url !== 'string') return null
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
export function repoFromOrigin(repoDir, { env } = {}) {
  const r = git(repoDir, ['config', '--local', '--get', 'remote.origin.url'], env ? { env } : {})
  const slug = r.status === 0 ? parseGithubUrl(r.stdout.trim()) : null
  if (!slug) throw refuse('not_github', 'not_github: the repo\'s origin remote is not a github.com repo (https, ssh or git@github.com:owner/name); the tool talks only to github.com')
  return slug
}

// ---------- gh's environment ----------

export function absolutePath(pathVar) {
  return (pathVar ?? '').split(':').filter(p => p.startsWith('/')).join(':') || '/usr/bin:/bin'
}

export function ghEnv(parent = process.env) {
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

export async function endAllGh(graceMs = DEFAULT_LIMITS.termGraceMs) {
  await Promise.all([...live].map(pgid => endGroup(pgid, graceMs)))
}

// Runs gh with an argument list (no shell) in its own group. Resolves its standard output.
// `deadline` is the whole fetch's end: a call it cuts short fails with timeout, not gh_timeout.
async function runGh(args, { env, parent, timeoutMs, termGraceMs, deadline }) {
  const left = deadline ? deadline - Date.now() : Infinity
  if (left <= 0) throw refuse('timeout', 'timeout: the fetch ran past its overall limit')
  const byDeadline = left < timeoutMs
  const limit = Math.min(timeoutMs, left)
  const redact = redactor(parent)
  const label = `gh ${args.slice(0, 2).join(' ')}`
  const child = spawn('gh', args, { env, stdio: ['ignore', 'pipe', 'pipe'], detached: true })
  if (child.pid) live.add(child.pid)
  const out = []
  let outBytes = 0
  let tooMuch = false
  let tail = ''
  child.stdout.on('data', d => {
    outBytes += d.length
    if (outBytes > MAX_STDOUT) {
      tooMuch = true
      try { process.kill(-child.pid, 'SIGKILL') } catch {}
    } else out.push(d)
  })
  child.stderr.on('data', d => { tail = (tail + d).slice(-STDERR_TAIL) })
  let timer
  try {
    await new Promise((resolve, reject) => {
      timer = setTimeout(() => reject(byDeadline
        ? refuse('timeout', `timeout: the fetch ran past its overall limit during ${label}`)
        : refuse('gh_timeout', `gh_timeout: ${label} took over ${limit / 1000} s`)), limit)
      child.on('error', e => reject(e.code === 'ENOENT'
        ? refuse('no_gh', 'no_gh: the GitHub CLI (gh) is not on PATH')
        : refuse('gh_failed', `gh_failed: ${label}: ${redact(e.message)}`)))
      child.on('close', (status, signal) => {
        if (tooMuch) reject(refuse('gh_bad_output', `gh_bad_output: ${label} wrote over ${MAX_STDOUT} bytes`))
        else if (status === 0) resolve()
        else reject(refuse('gh_failed', `gh_failed: ${label} exited ${status ?? signal}: ${redact(tail.trim()).split('\n').slice(-5).join(' | ')}`))
      })
    })
  } finally {
    clearTimeout(timer)
    child.stdout.destroy()
    child.stderr.destroy()
    // Anything it left behind in its group goes too.
    await endGroup(child.pid, termGraceMs)
  }
  return Buffer.concat(out).toString('utf8')
}

function parseJson(text, label) {
  try {
    return JSON.parse(text)
  } catch {
    throw refuse('gh_bad_output', `gh_bad_output: ${label} did not answer with JSON`)
  }
}

// ---------- normalizing what the API says ----------

const str = v => (typeof v === 'string' ? v : null)

// A run as the tools use it, or null when a field is missing or not plain.
export function normalizeRun(r) {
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
    repo: str(r.repository?.full_name),
  }
  if (!Number.isSafeInteger(run.id) || run.id <= 0 || !Number.isSafeInteger(run.attempt) || run.attempt < 1) return null
  if (!run.head_sha || !SHA.test(run.head_sha) || !run.status || !ISO.test(run.created_at ?? '') || !ISO.test(run.started_at ?? '')) return null
  // A workflow path may carry @<ref> for some runs; the file is what counts.
  if (run.path) run.path = run.path.replace(/@.*$/, '')
  return run
}

export function normalizeArtifact(a) {
  if (!a || typeof a !== 'object') return null
  const art = { id: a.id, name: str(a.name), size: a.size_in_bytes, expired: a.expired === true, created_at: str(a.created_at) }
  if (!Number.isSafeInteger(art.id) || !art.name || !Number.isSafeInteger(art.size) || art.size < 0 || !ISO.test(art.created_at ?? '')) return null
  return art
}

// ---------- the client ----------

const api = (repo, endpoint) => ['api', '--hostname', HOST, '--method', 'GET', `repos/${repo}/${endpoint}`]
const workflowId = workflow => encodeURIComponent(path.posix.basename(workflow))

// The gh calls the fetch tool makes, bound to one repo.
export function makeClient({ repo, env = process.env, limits = {}, deadline } = {}) {
  if (typeof repo !== 'string' || !/^[^/\s]+\/[^/\s]+$/.test(repo)) throw refuse('not_github', 'not_github: no repo to talk to')
  const L = { ...DEFAULT_LIMITS, ...limits }
  const childEnv = ghEnv(env)
  const call = (args, timeoutMs) => runGh(args, { env: childEnv, parent: env, timeoutMs, termGraceMs: L.termGraceMs, deadline })
  const getJson = async endpoint => parseJson(await call(api(repo, endpoint), L.ghMs), `gh api ${endpoint.split('?')[0]}`)

  return {
    // Runs of one workflow file on one branch. headSha: the runs for that commit (one page);
    // else the newest successful runs created on or after `since` (YYYY-MM-DD), up to 3 pages.
    // The API's filters only narrow the list: the caller checks every field again.
    async listRuns({ workflow, branch, headSha, since }) {
      const base = `actions/workflows/${workflowId(workflow)}/runs?branch=${encodeURIComponent(branch)}`
      const runs = []
      if (headSha) {
        const j = await getJson(`${base}&head_sha=${headSha}&per_page=100`)
        if (!Array.isArray(j?.workflow_runs)) throw refuse('gh_bad_output', 'gh_bad_output: the runs list has no workflow_runs')
        return j.workflow_runs.map(normalizeRun).filter(Boolean)
      }
      for (let page = 1; page <= MAX_PAGES; page++) {
        const j = await getJson(`${base}&status=success&created=${encodeURIComponent(`>=${since}`)}&per_page=100&page=${page}`)
        if (!Array.isArray(j?.workflow_runs)) throw refuse('gh_bad_output', 'gh_bad_output: the runs list has no workflow_runs')
        runs.push(...j.workflow_runs.map(normalizeRun).filter(Boolean))
        if (j.workflow_runs.length < 100) break
      }
      return runs
    },
    // Every artifact of a run, all attempts.
    async runArtifacts(runId) {
      const j = await getJson(`actions/runs/${Number(runId)}/artifacts?per_page=100`)
      if (!Array.isArray(j?.artifacts)) throw refuse('gh_bad_output', 'gh_bad_output: the artifacts list has no artifacts')
      return j.artifacts.map(normalizeArtifact).filter(Boolean)
    },
    // The jobs of a run's latest attempt: { name, status, conclusion }.
    async runJobs(runId) {
      const j = await getJson(`actions/runs/${Number(runId)}/jobs?filter=latest&per_page=100`)
      if (!Array.isArray(j?.jobs)) throw refuse('gh_bad_output', 'gh_bad_output: the jobs list has no jobs')
      return j.jobs.filter(x => x && typeof x.name === 'string').map(x => ({ name: x.name, status: str(x.status), conclusion: str(x.conclusion) }))
    },
    // Downloads one artifact by its exact name into dir (which must exist and be empty).
    async downloadArtifact({ runId, name, dir }) {
      if (!Number.isSafeInteger(runId) || runId <= 0) throw refuse('gh_bad_output', 'gh_bad_output: a run id that is not a number')
      if (!PLAIN.test(name) || name.startsWith('-')) throw refuse('gh_bad_output', 'gh_bad_output: an artifact name that is not plain')
      await call(['run', 'download', String(runId), '--repo', `${HOST}/${repo}`, '--name', name, '--dir', dir], L.downloadMs)
    },
  }
}

// For the simulator tool (U4): is a run of the iPhone workflow queued or in progress in this
// repo, on any branch and for any event? Two calls (in_progress, queued). Returns
// { in_progress, runs: [{ id, status, head_branch, event }] }.
export async function iphoneRunsInProgress({ repoDir, workflow, env = process.env, limits = {} } = {}) {
  const repo = repoFromOrigin(repoDir, { env })
  const L = { ...DEFAULT_LIMITS, ...limits }
  const childEnv = ghEnv(env)
  const runs = []
  for (const status of ['in_progress', 'queued']) {
    const endpoint = `actions/workflows/${workflowId(workflow)}/runs?status=${status}&per_page=100`
    const j = parseJson(await runGh(api(repo, endpoint), { env: childEnv, parent: env, timeoutMs: L.ghMs, termGraceMs: L.termGraceMs }), `gh api ${endpoint.split('?')[0]}`)
    if (!Array.isArray(j?.workflow_runs)) throw refuse('gh_bad_output', 'gh_bad_output: the runs list has no workflow_runs')
    for (const r of j.workflow_runs.map(normalizeRun).filter(Boolean))
      if (r.status !== 'completed' && (!r.path || r.path === workflow) && !runs.some(x => x.id === r.id))
        runs.push({ id: r.id, status: r.status, head_branch: r.head_branch, event: r.event })
  }
  return { in_progress: runs.length > 0, runs }
}
