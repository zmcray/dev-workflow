#!/usr/bin/env node
// iPhone pictures from CI screenshot sets: the before and after of named screenshots around
// one merge (Picture taking plan, "iPhone from CI (U3)", D1, D2, D10, D11). Run it from a
// product repo's root:
//
//   node phone-ci-fetch.mjs --commit <merge commit> --shot <name> [--shot <name>]... (three at most)
//        [--before-of <name>=<earlier name>|launch|none]... --out $TMPDIR/pictures/<repo>/<issue>
//        [--config <file>]
//
// It finds the default branch's run of the block's iPhone workflow for the merge commit and
// the newest earlier successful run that uploaded a screenshot set, downloads only those two
// sets with gh, takes the named PNG files and records them as before and after pictures
// (source ci_screenshots) through lib/manifest.mjs. A screenshot's name is its file name with
// CI's per-run `_<n>_<UUID>` suffix and every `.png` removed, compared in any letter case.
//
// Other scripts call it as a child process and read the one JSON object it prints:
// { ok: true, ... } or { ok: false, code, message, ... }. Exit 0 or 1; 128 plus the signal's
// number when stopped by a signal ({ ok: false, code: "interrupted" }).
//
// WHAT IT TRUSTS. GitHub's API, reached through the user's own gh sign-in, for which runs
// exist and what they hold; the product repo's local git (origin's URL, the default branch as
// origin last told it, which commits are ancestors). It runs nothing from the product or
// from a set.
//
// What each guard does, and does not do:
//   - Which repo: owner/name comes from origin's URL in the repo's own git config, on
//     github.com only (lib/github.mjs). No flag can name another repo or host. It trusts that
//     config: a repo whose origin points at another github.com repo is fetched from there.
//   - gh gets an allow-listed environment (lib/github.mjs) and read-only calls only. The
//     user's GitHub sign-in is what lets it read the repo; the tool never sees the token's
//     value unless the parent passes GH_TOKEN, and never prints it.
//   - Which runs: a run counts only when its repo is this one, its branch is the default
//     branch, its workflow file is the block's, its event is push, schedule or
//     workflow_dispatch, and its head commit is the merge commit (after) or a strict ancestor
//     of it (before), judged by the local `git merge-base --is-ancestor`. The API's own
//     filters narrow the lists; every field is checked again here. The tool fetches nothing
//     from git: a run whose head commit is not known locally is passed over, and the result
//     counts what was passed over and why. The pictures block is read from the default
//     branch (lib/config.mjs), so a change cannot widen its own rules.
//   - A set is used only from a run whose latest attempt succeeded, and is the newest
//     unexpired artifact matching the block's pattern (the highest attempt's).
//   - Downloads are untrusted data. Before a set is downloaded, its size from the API must be
//     at most 256 MB. Each set goes into its own new empty folder inside the work folder, and
//     after the download nothing but that folder may sit beside it. The folder is then
//     walked with lstat: it may hold only regular files, at most 500, none over the picture
//     library's 8 MB limit and none whose name holds `..`, a slash or a backslash. A symlink
//     or a folder in it refuses the whole set. Only the named PNGs are read, and their bytes
//     go through the library's cleaner. Nothing in a set is run or unpacked further. It does
//     not stop gh from unpacking a large set before the walk looks at it.
//   - The work folder sits under $TMPDIR with an owner file, and is removed on every exit
//     path, signals included; one an earlier fetch left when it died is swept at start.
//     Every gh call has its own timeout, and the whole fetch has an overall limit.
//
// It refuses before any gh call: a flag that could point it elsewhere (repo_refused), an
// output folder the scratch rules refuse, a folder that is not the repo's root, a merge
// commit that is not on the default branch (not_on_default_branch), and a repo with no
// pictures.iphone block (cannot_open).
//
// Error codes: bad_arg, bad_name, repo_refused, not_on_default_branch, ci_pending,
// ci_unavailable, set_too_large, unsafe_set, too_many_files, interrupted; those of
// lib/github.mjs (not_github, no_gh, gh_failed, gh_timeout, gh_bad_output, timeout),
// lib/config.mjs, lib/export.mjs (bad_commit, not_repo_root), lib/png.mjs, lib/scratch.mjs
// and lib/manifest.mjs.

import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { spawnSync } from 'node:child_process'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { defaultBranch, iphoneSettings, readPicturesConfig } from './lib/config.mjs'
import { git, requireRepoRoot, resolveCommit } from './lib/export.mjs'
import * as realGithub from './lib/github.mjs'
import { recordPictures } from './lib/manifest.mjs'
import { MAX_BYTES } from './lib/png.mjs'
import { checkOutputDir } from './lib/scratch.mjs'

const TOOL = 'phone-ci-fetch'
const DEFAULT_LIMITS = { ghMs: 30_000, downloadMs: 120_000, totalMs: 10 * 60_000, termGraceMs: 3000 }
const DAY_MS = 24 * 60 * 60 * 1000
const MAX_AGE_MS = 7 * DAY_MS
const MAX_SET_BYTES = 256 * 1024 * 1024
const MAX_FILES = 500
const MAX_SHOTS = 3
// Earlier runs whose artifacts are listed, at most, while looking for the before set.
const MAX_BEFORE_RUNS = 25
const EVENTS = new Set(['push', 'schedule', 'workflow_dispatch'])
const WORK_DIR = /^phone-ci-fetch-[A-Za-z0-9]{6}$/
const OWNER = 'owner.json'
const STALE_UNOWNED_MS = DAY_MS

const REPO_FLAGS = new Set(['repo', 'r', 'hostname', 'host', 'owner', 'api-url', 'gh', 'token', 'github', 'remote'])
const VALUE_FLAGS = new Set(['commit', 'shot', 'before-of', 'out', 'config'])
const SHOT = /^[A-Za-z0-9][A-Za-z0-9._-]{0,149}$/
const UUID_SUFFIX = /_\d+_[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/
const SHA = /^[0-9a-f]{40}$/
const SAFE_FILE = /^[A-Za-z0-9 ._()-]{1,255}$/

const refuse = (code, message, extra) => Object.assign(new Error(message), { code, ...(extra ? { extra } : {}) })

// ---------- names ----------

const reduce = s => s.replace(/\.png/gi, '').replace(UUID_SUFFIX, '')

// A set's file name as a screenshot name: every .png and the per-run suffix removed. Null
// for a file that is not a .png or does not reduce to a plain name.
export function screenshotName(file) {
  if (typeof file !== 'string' || !/\.png$/i.test(file)) return null
  const name = reduce(file)
  return SHOT.test(name) ? name : null
}

function checkShot(name, what) {
  if (typeof name !== 'string' || !SHOT.test(name) || reduce(name) !== name)
    throw refuse('bad_name', `bad_name: ${what} "${name}" is not a screenshot name: letters, digits, dot, dash, underscore, without .png or CI's _<n>_<UUID> suffix`)
  return name
}

// ---------- arguments ----------

export function parseArgs(argv) {
  // Any flag that could point gh at another repo or host is refused first.
  for (const a of argv) {
    const m = /^--?([A-Za-z-]+)(?:=|$)/.exec(a)
    if (m && REPO_FLAGS.has(m[1].toLowerCase()))
      throw refuse('repo_refused', `repo_refused: ${a.split('=')[0]}: the repo comes from origin in the product repo's own git config, never from a flag`)
  }
  const o = { shots: [], beforeOf: new Map() }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    const m = /^--([a-z-]+)(?:=([\s\S]*))?$/.exec(a)
    if (!m) throw refuse('bad_arg', `bad_arg: unexpected argument "${a}"`)
    const [, flag, inline] = m
    if (!VALUE_FLAGS.has(flag)) throw refuse('bad_arg', `bad_arg: unknown flag --${flag}`)
    let value = inline
    if (value === undefined) {
      if (i + 1 >= argv.length) throw refuse('bad_arg', `bad_arg: --${flag} needs a value`)
      value = argv[++i]
    }
    if (flag === 'shot') {
      if (o.shots.some(s => s.toLowerCase() === value.toLowerCase())) throw refuse('bad_arg', `bad_arg: --shot ${value} given twice`)
      o.shots.push(value)
    } else if (flag === 'before-of') {
      const eq = value.indexOf('=')
      if (eq < 1) throw refuse('bad_arg', `bad_arg: --before-of takes <name>=<earlier name>|launch|none, not "${value}"`)
      const key = value.slice(0, eq)
      if (o.beforeOf.has(key.toLowerCase())) throw refuse('bad_arg', `bad_arg: --before-of ${key} given twice`)
      o.beforeOf.set(key.toLowerCase(), { key, value: value.slice(eq + 1) })
    } else if (o[flag] !== undefined) throw refuse('bad_arg', `bad_arg: --${flag} given twice`)
    else o[flag] = value
  }
  if (!o.commit) throw refuse('bad_arg', 'bad_arg: --commit <merge commit> is required')
  if (!o.shots.length) throw refuse('bad_arg', 'bad_arg: give at least one --shot <screenshot name>')
  if (!o.out) throw refuse('bad_arg', 'bad_arg: --out <scratch folder> is required')
  if (o.shots.length > MAX_SHOTS) throw refuse('bad_arg', `bad_arg: ${o.shots.length} shots; three at most per call`)
  for (const s of o.shots) checkShot(s, '--shot')
  const before = new Map()
  for (const [low, { key, value }] of o.beforeOf) {
    if (!o.shots.some(s => s.toLowerCase() === low)) throw refuse('bad_arg', `bad_arg: --before-of ${key}: ${key} is not named by a --shot`)
    if (value !== 'launch' && value !== 'none') {
      checkShot(value, `--before-of ${key}=`)
      if (value.toLowerCase() === low) throw refuse('bad_arg', `bad_arg: --before-of ${key}=${value} names the screenshot itself`)
    }
    before.set(low, value)
  }
  o.beforeOf = before
  delete o['before-of']
  return o
}

// ---------- git ----------

// true, false, or null when a commit is not known locally.
function isAncestor(repoDir, a, b, env) {
  if (!SHA.test(a)) return null
  if (git(repoDir, ['cat-file', '-e', `${a}^{commit}`], { env }).status !== 0) return null
  const r = git(repoDir, ['merge-base', '--is-ancestor', a, b], { env })
  return r.status === 0 ? true : r.status === 1 ? false : null
}

function commitTimeMs(repoDir, sha, env) {
  const r = git(repoDir, ['show', '-s', '--format=%ct', sha], { env })
  const s = Number(r.stdout.trim())
  return r.status === 0 && s > 0 ? s * 1000 : null
}

function firstParent(repoDir, sha, env) {
  const r = git(repoDir, ['rev-parse', '--verify', '--quiet', `${sha}^1`], { env })
  return r.status === 0 && SHA.test(r.stdout.trim()) ? r.stdout.trim() : null
}

// ---------- choosing runs ----------

const startedMs = run => Date.parse(run.started_at)
const newestFirst = runs => [...runs].sort((x, y) => startedMs(y) - startedMs(x))
const count = (tally, reason) => { tally[reason] = (tally[reason] ?? 0) + 1 }

// The reason a run is not a candidate, or null. Checked here whatever the API filtered.
function shapeReason(run, { repo, branch, workflow }) {
  if (!run.repo || run.repo.toLowerCase() !== repo.toLowerCase()) return 'other_repo'
  if (run.head_branch !== branch) return 'other_branch'
  if (run.path !== workflow) return 'other_workflow'
  if (!EVENTS.has(run.event)) return 'other_event'
  return null
}

function patternRegex(pattern) {
  return new RegExp(`^${pattern.split('*').map(p => p.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('[A-Za-z0-9._-]*')}$`)
}

// The newest unexpired artifact matching the pattern (the highest attempt's), and whether an
// expired one matched.
function pickSet(artifacts, pattern) {
  const re = patternRegex(pattern)
  const matching = artifacts.filter(a => re.test(a.name))
  const live = matching.filter(a => !a.expired).sort((x, y) => Date.parse(y.created_at) - Date.parse(x.created_at))
  return { art: live[0] ?? null, expired: matching.some(a => a.expired) }
}

async function findAfter({ client, ctx, ip, now }) {
  const passed = {}
  const runs = []
  for (const run of await client.listRuns({ workflow: ip.workflow, branch: ctx.branch, headSha: ctx.merge })) {
    if (run.head_sha !== ctx.merge) continue
    const why = shapeReason(run, ctx)
    if (why) count(passed, why)
    else runs.push(run)
  }
  if (!runs.length) {
    const t = commitTimeMs(ctx.repoDir, ctx.merge, ctx.env)
    if (t !== null && now - t > MAX_AGE_MS)
      throw refuse('ci_unavailable', 'ci_unavailable: no CI run for the merge commit, and it is over 7 days old: its sets are gone', { reason: 'too_old', passed_over: passed })
    throw refuse('ci_pending', 'ci_pending: no CI run of the iPhone workflow for the merge commit yet; try again later', { reason: 'no_run', passed_over: passed })
  }
  let pending = null
  let failedRun = null
  let old = false
  let skipped = null
  let missingJob = null
  let noSet = null
  for (const run of newestFirst(runs)) {
    if (run.status !== 'completed') { pending ??= run; continue }
    if (now - startedMs(run) > MAX_AGE_MS) { old = true; continue }
    if (run.conclusion !== 'success') { failedRun ??= run; continue }
    const { art, expired } = pickSet(await client.runArtifacts(run.id), ip.artifact_pattern)
    if (art) return { run, art, passed }
    if (expired) { old = true; continue }
    const job = (await client.runJobs(run.id)).find(j => j.name === ip.job)
    if (!job) missingJob ??= run
    else if (job.conclusion === 'skipped') skipped ??= run
    else noSet ??= run
  }
  const extra = (reason, run) => ({ reason, ...(run ? { run_id: run.id, attempt: run.attempt } : {}), passed_over: passed })
  if (pending) throw refuse('ci_pending', `ci_pending: run ${pending.id} for the merge commit is ${pending.status}; try again later`, extra('in_progress', pending))
  if (failedRun) throw refuse('ci_pending', `ci_pending: run ${failedRun.id} for the merge commit ended ${failedRun.conclusion}; a later attempt may upload the set`, extra(failedRun.conclusion ?? 'failure', failedRun))
  if (skipped) throw refuse('ci_unavailable', `ci_unavailable: the job "${ip.job}" was skipped for the merge commit (run ${skipped.id})`, extra('job_skipped', skipped))
  if (missingJob && !noSet) throw refuse('ci_unavailable', `ci_unavailable: run ${missingJob.id} has no job named "${ip.job}"`, extra('job_not_found', missingJob))
  if (noSet) throw refuse('ci_unavailable', `ci_unavailable: run ${noSet.id} succeeded but uploaded no set matching ${ip.artifact_pattern}`, extra('no_set', noSet))
  throw refuse('ci_unavailable', 'ci_unavailable: the merge commit\'s run is over 7 days old: its set is gone', extra('too_old', null))
}

async function findBefore({ client, ctx, ip, now }) {
  const passed = {}
  const since = new Date(now - MAX_AGE_MS - DAY_MS).toISOString().slice(0, 10)
  const candidates = []
  for (const run of await client.listRuns({ workflow: ip.workflow, branch: ctx.branch, since })) {
    if (run.head_sha === ctx.merge) continue
    const why = shapeReason(run, ctx)
      ?? (run.status !== 'completed' || run.conclusion !== 'success' ? 'not_success' : null)
      ?? (() => {
        const anc = isAncestor(ctx.repoDir, run.head_sha, ctx.merge, ctx.env)
        return anc === null ? 'unknown_commit' : anc ? null : 'not_ancestor'
      })()
      ?? (now - startedMs(run) > MAX_AGE_MS ? 'too_old' : null)
    if (why) count(passed, why)
    else candidates.push(run)
  }
  let looked = 0
  for (const run of newestFirst(candidates)) {
    if (++looked > MAX_BEFORE_RUNS) break
    const { art } = pickSet(await client.runArtifacts(run.id), ip.artifact_pattern)
    if (art) return { run, art, passed }
    count(passed, 'no_set')
  }
  return { run: null, art: null, passed }
}

// ---------- reading a set ----------

// The set's folder must be the only thing in its jail after the download.
function checkJail(jail) {
  const extra = fs.readdirSync(jail).filter(n => n !== 'set')
  if (extra.length) throw refuse('unsafe_set', `unsafe_set: the download wrote outside the set's folder (${extra.length} entr${extra.length === 1 ? 'y' : 'ies'})`)
}

// Walks a downloaded set with lstat. Returns { byKey: Map(lower name -> [{ file, name }]), ignored }.
export function readSet(dir) {
  const names = fs.readdirSync(dir)
  if (names.length > MAX_FILES) throw refuse('too_many_files', `too_many_files: the set holds ${names.length} entries; ${MAX_FILES} at most`)
  const byKey = new Map()
  let ignored = 0
  for (const file of names) {
    if (file.includes('..')) throw refuse('unsafe_set', 'unsafe_set: a file name in the set holds ..')
    if (/[/\\\0]/.test(file)) throw refuse('unsafe_set', 'unsafe_set: a file name in the set holds a slash or a backslash')
    const st = fs.lstatSync(path.join(dir, file))
    if (st.isSymbolicLink()) throw refuse('unsafe_set', 'unsafe_set: the set holds a symlink')
    if (st.isDirectory()) throw refuse('unsafe_set', 'unsafe_set: the set holds a folder (an entry name with a slash)')
    if (!st.isFile()) throw refuse('unsafe_set', 'unsafe_set: the set holds something that is not a regular file')
    if (st.size > MAX_BYTES) throw refuse('unsafe_set', `unsafe_set: a file in the set is over the size limit (${MAX_BYTES} bytes)`)
    const name = screenshotName(file)
    if (!name) { ignored++; continue }
    const key = name.toLowerCase()
    if (!byKey.has(key)) byKey.set(key, [])
    byKey.get(key).push({ file, name })
  }
  return { byKey, ignored }
}

// ---------- work folders ----------

const live = { dirs: new Set() }

const pidAlive = pid => {
  try {
    process.kill(pid, 0)
    return true
  } catch (e) {
    return e.code === 'EPERM'
  }
}

function processesNaming(dir) {
  const r = spawnSync('ps', ['-A', '-o', 'pid=', '-o', 'command='], { encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 })
  if (r.status !== 0) return []
  return r.stdout.split('\n').map(l => /^\s*(\d+)\s+(.*)$/.exec(l)).filter(m => m && m[2].includes(dir)).map(m => Number(m[1])).filter(p => p !== process.pid)
}

// Removes work folders an earlier fetch left when it died: its owner is gone (or, with no
// owner file, it is over 24 hours old). A process is killed only when its command line names
// that folder (a gh download into it). Returns the folders removed.
export function sweepWorkDirs(tmp = os.tmpdir()) {
  const removed = []
  let names = []
  try {
    names = fs.readdirSync(tmp)
  } catch {
    return removed
  }
  for (const name of names.filter(n => WORK_DIR.test(n))) {
    const dir = path.join(tmp, name)
    let st
    try {
      st = fs.lstatSync(dir)
    } catch {
      continue
    }
    if (!st.isDirectory() || (process.getuid && st.uid !== process.getuid())) continue
    let owner = null
    try {
      owner = JSON.parse(fs.readFileSync(path.join(dir, OWNER), 'utf8'))
    } catch {}
    if (owner && Number.isInteger(owner.pid) && pidAlive(owner.pid)) continue
    if (!owner && Date.now() - st.mtimeMs < STALE_UNOWNED_MS) continue
    for (const real of new Set([dir, fs.realpathSync.native(dir)]))
      for (const pid of processesNaming(real)) try { process.kill(pid, 'SIGKILL') } catch {}
    fs.rmSync(dir, { recursive: true, force: true })
    removed.push(dir)
  }
  return removed
}

// ---------- the command ----------

export async function run(argv, { cwd = process.cwd(), env = process.env, github = realGithub, stdout = process.stdout, stderr = process.stderr, limits = {}, now, tmpdir } = {}) {
  const started = Date.now()
  let result
  try {
    result = await fetchPictures(argv, { cwd, env, github, stderr, limits: { ...DEFAULT_LIMITS, ...limits }, now: now ?? started, started, tmp: tmpdir ?? os.tmpdir() })
    result.seconds = Math.round((Date.now() - started) / 100) / 10
  } catch (e) {
    result = { ok: false, code: e.code ?? 'error', message: e.code ? e.message : `error: ${e.message}`, ...(e.extra ?? {}) }
    stderr.write(`${TOOL}: ${result.message}\n`)
  }
  stdout.write(`${JSON.stringify(result, null, 2)}\n`)
  return { exitCode: result.ok ? 0 : 1, result }
}

const setFacts = (run, art) => ({ run_id: run.id, attempt: run.attempt, commit: run.head_sha, artifact: art.name, started_at: run.started_at })

async function fetchPictures(argv, { cwd, env, github, stderr, limits, now, started, tmp }) {
  const o = parseArgs(argv)
  checkOutputDir(o.out)
  const repoDir = requireRepoRoot(cwd, { env })
  const config = readPicturesConfig({ repoDir, configFile: o.config })
  if (config.source.from === 'file')
    stderr.write(`${TOOL}: pictures block read from --config ${config.source.path}, not the default branch (for the tools' own checks only)\n`)
  const ip = iphoneSettings(config)
  const merge = resolveCommit(repoDir, o.commit, { env })
  const branch = defaultBranch(repoDir)
  if (isAncestor(repoDir, merge, branch.ref, env) !== true)
    throw refuse('not_on_default_branch', `not_on_default_branch: ${merge.slice(0, 12)} is not on ${branch.ref} as this repo knows it; fetch origin, or name the merge commit on the default branch`)
  const repo = github.repoFromOrigin(repoDir, { env })
  const client = github.makeClient({ repo, env, limits, deadline: started + limits.totalMs })
  const ctx = { repoDir, env, repo, merge, branch: branch.name, workflow: ip.workflow }

  const after = await findAfter({ client, ctx, ip, now })
  const before = await findBefore({ client, ctx, ip, now })
  for (const { art } of [after, before])
    if (art && art.size > MAX_SET_BYTES) throw refuse('set_too_large', `set_too_large: ${art.name} is ${art.size} bytes; ${MAX_SET_BYTES} at most`)

  sweepWorkDirs(tmp)
  const work = fs.realpathSync(fs.mkdtempSync(path.join(tmp, `${TOOL}-`)))
  live.dirs.add(work)
  try {
    fs.writeFileSync(path.join(work, OWNER), JSON.stringify({ pid: process.pid, started: new Date().toISOString() }), { mode: 0o600 })
    const sets = {}
    for (const [side, pick] of [['after', after], ['before', before]]) {
      if (!pick.art) continue
      const jail = path.join(work, side)
      const dir = path.join(jail, 'set')
      fs.mkdirSync(jail, { mode: 0o700 })
      fs.mkdirSync(dir, { mode: 0o700 })
      await client.downloadArtifact({ runId: pick.run.id, name: pick.art.name, dir })
      checkJail(jail)
      sets[side] = { ...readSet(dir), dir, run: pick.run, art: pick.art }
    }
    return record({ o, ip, sets, config, repo, merge, repoDir, env, passed: { after: after.passed, before: before.passed } })
  } finally {
    fs.rmSync(work, { recursive: true, force: true })
    live.dirs.delete(work)
  }
}

function record({ o, ip, sets, config, repo, merge, repoDir, env, passed }) {
  const device = `${ip.device_type}, ${ip.runtime}`.slice(0, 80)
  const A = sets.after
  const B = sets.before ?? null
  const pictures = []
  const picture = (side, shot, set, hit, extra) => {
    const run = set.run
    const details = {
      side, screenshot: shot, run_id: run.id, run_attempt: run.attempt, artifact: set.art.name, workflow: ip.workflow,
      clock_from: 'run_started_at', device_from: 'pictures_block', ...extra,
      ...(SAFE_FILE.test(hit.file) ? { file: hit.file } : {}),
    }
    const p = {
      name: `iphone-${shot}-${side}`,
      png: fs.readFileSync(path.join(set.dir, hit.file)),
      source: 'ci_screenshots',
      commit: run.head_sha,
      clock: run.started_at.replace(/\.\d+Z$/, 'Z'),
      device,
      details,
    }
    pictures.push(p)
    return p
  }

  const plan = o.shots.map(shot => {
    const low = shot.toLowerCase()
    const a = A.byKey.get(low) ?? []
    if (a.length > 1) return { name: shot, status: 'ambiguous', after: { reason: 'ambiguous', files: a.length }, before: null }
    if (!a.length) return { name: shot, status: 'screenshot_missing', after: { reason: 'screenshot_missing' }, before: null }
    const key = o.beforeOf.get(low)
    let before
    let beforeHit = null
    let from
    if (!B) {
      before = key === 'none' ? { reason: 'new_screen' } : key === 'launch' ? { reason: 'launch', commit: firstParent(repoDir, merge, env) } : { reason: 'no_earlier_set' }
    } else {
      const same = B.byKey.get(low) ?? []
      if (same.length === 1) beforeHit = same[0]
      else if (same.length > 1) before = { reason: 'ambiguous', files: same.length }
      else if (key === undefined) before = { reason: 'not_named' }
      else if (key === 'none') before = { reason: 'new_screen' }
      else if (key === 'launch') before = { reason: 'launch', commit: B.run.head_sha }
      else {
        from = key
        const other = B.byKey.get(key.toLowerCase()) ?? []
        if (other.length === 1) beforeHit = other[0]
        else before = { reason: other.length ? 'ambiguous' : 'screenshot_missing', from: key, ...(other.length ? { files: other.length } : {}) }
      }
    }
    const afterPic = picture('after', shot, A, a[0], beforeHit ? {} : { before: before.reason })
    const beforePic = beforeHit ? picture('before', shot, B, beforeHit, from ? { before_from: from } : {}) : null
    return {
      name: shot,
      status: beforePic ? 'pair' : 'after_only',
      afterPic, beforePic, from, before,
      ...(beforeHit && key !== undefined && !from ? { before_key_ignored: true } : {}),
    }
  })

  const recorded = pictures.length ? recordPictures({ dir: o.out, tool: TOOL, pictures }) : null
  const found = p => {
    const r = recorded.pictures.find(x => x.name.toLowerCase() === p.name.toLowerCase())
    return { picture: r.name, path: r.path, sha256: r.sha256, commit: p.commit, run_id: p.details.run_id, ...(p.details.file ? { file: p.details.file } : {}) }
  }
  const screenshots = plan.map(s => {
    if (!s.afterPic) return { name: s.name, status: s.status, after: s.after, before: s.before }
    const out = { name: s.name, status: s.status, after: found(s.afterPic) }
    out.before = s.beforePic ? { ...found(s.beforePic), ...(s.from ? { from: s.from } : {}) } : s.before
    if (s.before_key_ignored) out.before_key_ignored = true
    return out
  })
  const facts = set => (set ? { ...setFacts(set.run, set.art), ...(set.ignored ? { ignored_files: set.ignored } : {}) } : null)
  return {
    ok: true,
    tool: TOOL,
    config: config.source.from === 'file'
      ? { ...config.source, note: "read from --config, not the default branch: for the tools' own checks only" }
      : config.source,
    repo,
    merge_commit: merge,
    dir: recorded ? recorded.dir : null,
    device,
    after: facts(A),
    before: facts(B),
    passed_over: passed,
    screenshots,
  }
}

// ---------- entry ----------

const isMain = process.argv[1] && pathToFileURL(fs.realpathSync(process.argv[1])).href === pathToFileURL(fileURLToPath(import.meta.url)).href
if (isMain) {
  for (const sig of ['SIGINT', 'SIGTERM', 'SIGHUP']) {
    process.on(sig, () => {
      realGithub.killAllGh()
      for (const dir of live.dirs) fs.rmSync(dir, { recursive: true, force: true })
      process.stdout.write(`${JSON.stringify({ ok: false, code: 'interrupted', message: `interrupted: stopped by ${sig}` }, null, 2)}\n`)
      process.exit(128 + os.constants.signals[sig])
    })
  }
  const { exitCode } = await run(process.argv.slice(2))
  process.exitCode = exitCode
}
