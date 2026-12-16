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
// the nearest earlier successful run that uploaded a screenshot set, downloads only those
// two sets with gh, takes the named PNG files and records them as before and after pictures
// (source ci_screenshots) through lib/manifest.mjs. The product's full suite no longer runs
// on every push, so a merge commit may have no run of its own. Its after set then comes from
// the earliest successful default-branch scheduled or dispatched run of that workflow whose
// head commit contains the merge commit; merges in one window share that run's set.
//
// NAMES. A screenshot's name is its file name with the trailing run of `.png` removed, then
// CI's `_<n>_<UUID>` suffix, then any trailing `.png` again; names compare in any letter
// case. A name is at most 186 characters, so `iphone-<name>-before` fits the picture
// library's 200. Pictures are recorded as `iphone-<name>-after` and `iphone-<name>-before`.
//
// OUTPUT. One JSON object, exit 0 or 1; 128 plus the signal's number when stopped by a signal.
//   { ok: true, tool, config, repo, merge_commit, dir, device, after, before, passed_over,
//     screenshots: [{ name, status, after, before, before_key_ignored? }], seconds }
//   { ok: false, code, message, retryable, seconds, reason?, conclusion?, run_id?,
//     run_latest_attempt?, call?, passed_over? }
// after and before: { run_id, run_latest_attempt, commit (the run's head commit), artifact,
// started_at, ignored_files? }; before may be null, or carry unreadable. An after from a
// later run that contains the merge commit adds event (schedule or workflow_dispatch) and
// contains_merge: true, its pictures' details carry contains_merge: true, and
// passed_over.after counts the runs passed over on the way (empty for a run of the merge
// commit itself).
// A shot's status: pair, after_only, screenshot_missing, ambiguous, unreadable.
// A before that is not a picture gives its reason: not_named, new_screen, launch (with the
// merge commit's first parent; the caller may know a better commit for a group pull
// request), no_earlier_set, search_capped, earlier_missing (the --before-of name is not in
// the earlier set), earlier_ambiguous, before_unreadable (with the library's code).
// ci_pending reasons: no_run (no run of the merge commit, and no later scheduled or
// dispatched run that contains it, yet), in_progress, not_success (with the run's
// `conclusion`), no_set_yet (also when the earliest later run that contains the merge commit
// finished under 10 minutes ago). ci_unavailable reasons: too_old, job_skipped,
// job_not_found, no_set.
// Retryable codes (retryable: true; try again later): ci_pending, gh_failed, gh_auth,
// gh_timeout, gh_bad_output, timeout, no_gh, interrupted, disk_full. Every other code is
// permanent for that call.
//
// WHAT IT TRUSTS. The parent environment (the cleaning below only stops accidents), GitHub's
// API through the user's own gh sign-in for which runs exist and what they hold, and the
// product repo's local git: origin's URL, the default branch as origin last told it, and
// which commits are ancestors. It runs nothing from the product or from a set.
//
// What each guard does, and does not do:
//   - Environment: at entry, and for every git and ps call and library call, PATH keeps only
//     absolute entries and every GIT_* name is dropped, so a `git` planted in the repo or a
//     stray GIT_DIR is not used. gh gets an allow-list on top (lib/github.mjs).
//   - Which repo: owner/name comes from origin's URL in the repo's own git config, on
//     github.com only (lib/github.mjs). No flag can name another repo or host. A repo whose
//     origin points at another github.com repo is fetched from there.
//   - Which commit: refused (not_on_default_branch), before any gh call, unless the merge
//     commit is an ancestor of refs/remotes/origin/<default branch> in the local repo (the
//     full ref, and only when that exact ref exists, so a tag or local branch named
//     "origin/main" or "refs/remotes/origin/main" cannot stand in; lib/config.mjs).
//   - Which runs: a run counts only when its repo is this one, its branch is the default
//     branch, its workflow file is the block's, its event is push, schedule or
//     workflow_dispatch, and its head commit is the merge commit (after) or a strict ancestor
//     of it (before). Only when no run of the merge commit itself has that shape, and the
//     merge commit is under 7 days old (else too_old, as before), a schedule or
//     workflow_dispatch run (not push) whose head commit has the merge commit as a strict
//     ancestor gives the after: the earliest by creation time that succeeded and holds a set.
//     Ancestry is local: one `git rev-list --topo-order` of the merge commit for the before,
//     and one `git merge-base --is-ancestor` per head commit for a later after. Earlier runs
//     are tried nearest ancestor first (fewest commits away in that list; the run's start
//     time only breaks a tie between runs of one commit). The API's filters only
//     narrow the lists; every field is checked again here. The tool fetches nothing from git:
//     a run whose head commit is not known locally is passed over, and the result counts
//     what was passed over and why. The pictures block is read from the default branch
//     (lib/config.mjs); --config may not be a symlink.
//   - Which set: only from a run whose latest attempt succeeded, the newest unexpired
//     artifact by creation time whose name matches the block's pattern (normally the latest
//     attempt's). Two live matching artifacts with that one name are refused (ambiguous_set),
//     since gh could download either.
//   - The before search reads up to 3 pages of 100 runs created before the after run, and
//     the artifact lists of up to 60 candidates. Ending at either cap without a set gives
//     search_capped, not no_earlier_set. The later-run search reads up to 3 pages of 100
//     successful runs created since the day before the merge commit's date (8 days back at
//     most), and the artifact lists of up to 60 candidates, earliest first; ending at a cap
//     is named in passed_over's capped_by.
//   - Downloads are untrusted data. Before a set is downloaded, its size from the API must be
//     at most 256 MB. Each set goes into its own new empty folder, gh's TMPDIR is a folder of
//     the work folder, and while gh runs the folder is watched: past 512 MB or 2000 entries
//     gh's group is killed. gh still unpacks the zip itself, so a hostile set can write that
//     much before it is stopped. After the download nothing but the set's folder may sit
//     beside it, and the set is walked with lstat: a symlink, a folder, anything not a
//     regular file, a name holding `..`, a slash or a backslash, or more than 500 entries
//     refuses the whole set. Other regular files are counted and never read. A named .png
//     over 8 MB, or one the library's cleaner refuses, makes only that name unreadable.
//     Nothing in a set is run or unpacked further.
//   - A problem with the before set alone does not lose the afters: a permanent one
//     (unsafe_set, too_many_files, set_too_large, ambiguous_set) records the afters with
//     before_unreadable; a retryable one fails the call, so the next try gets the pair.
//   - Reused --out: each picture records its merge commit. A folder holding this tool's
//     picture for a named shot from another merge commit (checked before any gh call), or
//     one this call would leave beside new pictures without rewriting it, is refused
//     (name_taken); nothing is recorded. Use a fresh --out, or remove the folder. Another
//     tool's picture of the same name (the simulator's launch before) is left to the
//     library, which refuses only a picture this call would overwrite.
//   - Clean-up: the work folder under $TMPDIR has an owner file and is removed on every exit
//     path, signals included. At start, a work folder whose owner is gone, or whose owner
//     file is older than the overall limit plus an hour, is swept, and a `gh run download`
//     into it is killed with its group; no other process is touched.
//   - Time: every gh call stops at its own timeout and at the overall limit (10 minutes).
//     The git calls, the walk and the recording are not bounded by it.
//
// Error codes: bad_arg, bad_name, repo_refused, config_symlink, not_on_default_branch,
// name_taken, ci_pending, ci_unavailable, ambiguous_set, set_too_large, unsafe_set,
// too_many_files, disk_full, io_error, interrupted; those of lib/github.mjs (not_github,
// bad_endpoint, no_gh, gh_auth, gh_failed, gh_timeout, gh_bad_output, timeout),
// lib/config.mjs (bad_config, cannot_open, config_in_repo, no_default_branch),
// lib/export.mjs (bad_commit, not_repo_root), lib/png.mjs, lib/scratch.mjs and
// lib/manifest.mjs.

import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { spawnSync } from 'node:child_process'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { defaultBranch, iphoneSettings, readPicturesConfig } from './lib/config.mjs'
import { git, requireRepoRoot, resolveCommit } from './lib/export.mjs'
import * as realGithub from './lib/github.mjs'
import { readRun, recordPictures } from './lib/manifest.mjs'
import { MAX_BYTES, cleanPng } from './lib/png.mjs'
import { checkOutputDir } from './lib/scratch.mjs'

const TOOL = 'phone-ci-fetch'
// downloadMaxBytes / downloadMaxEntries: the watch on a running download. A real set unpacks
// to about 9 MB in 28 files.
const DEFAULT_LIMITS = Object.freeze({ ...realGithub.DEFAULT_LIMITS, totalMs: 10 * 60_000, downloadMaxBytes: 512 * 1024 * 1024, downloadMaxEntries: 2000 })
const DAY_MS = 24 * 60 * 60 * 1000
// How long GitHub keeps a screenshot set. Assumed to be 7 days (the retention the product's
// upload step sets), not read from the API.
const CI_SET_RETENTION_MS = 7 * DAY_MS
// A set is about 8 MB zipped; 256 MB leaves room and still refuses a runaway upload.
const MAX_SET_BYTES = 256 * 1024 * 1024
// A real set holds 28 files; 500 is far past any.
const MAX_FILES = 500
// D8: three pairs at most per item per platform.
const MAX_SHOTS = 3
// Earlier runs whose artifact lists are read, at most, nearest first. Each is one API call,
// so the search stays near a minute.
const MAX_BEFORE_RUNS = 60
// A run that finished this recently may not list its set yet.
const SET_SETTLE_MS = 10 * 60_000
// A fetch's owner file older than its overall limit plus this is stale, whatever its pid says
// (the pid may have been reused).
const STALE_SLACK_MS = 60 * 60_000
const EVENTS = new Set(['push', 'schedule', 'workflow_dispatch'])
// A later run that contains a merge commit with no run of its own: a scheduled or dispatched
// run only. The product's full suite no longer runs on every push.
const LATER_EVENTS = new Set(['schedule', 'workflow_dispatch'])
const WORK_DIR = /^phone-ci-fetch-[A-Za-z0-9]{6}$/
const OWNER = 'owner.json'
// A work folder with no owner file is left a day, in case its fetch is still starting.
const STALE_UNOWNED_MS = DAY_MS

const REPO_FLAGS = new Set(['repo', 'r', 'hostname', 'host', 'owner', 'api-url', 'gh', 'token', 'github', 'remote'])
const VALUE_FLAGS = new Set(['commit', 'shot', 'before-of', 'out', 'config'])
const SHOT = /^[A-Za-z0-9][A-Za-z0-9._-]{0,185}$/
const TRAILING_PNG = /(?:\.png)+$/i
const UUID_SUFFIX = /_\d+_[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/
const SHA = /^[0-9a-f]{40}$/
const SAFE_FILE = /^[A-Za-z0-9 ._()-]{1,255}$/
const RETRYABLE = new Set(['ci_pending', 'gh_failed', 'gh_auth', 'gh_timeout', 'gh_bad_output', 'timeout', 'no_gh', 'interrupted', 'disk_full'])
const PERMANENT_SET = new Set(['unsafe_set', 'too_many_files', 'set_too_large', 'ambiguous_set'])

const refuse = (code, message, extra) => Object.assign(new Error(message), { code, ...(extra ? { extra } : {}) })

// ---------- names ----------

const reduce = s => s.replace(TRAILING_PNG, '').replace(UUID_SUFFIX, '').replace(TRAILING_PNG, '')

// A set's file name as a screenshot name, or null for a file that is not a .png or does not
// reduce to a plain name.
export function screenshotName(file) {
  if (typeof file !== 'string' || !/\.png$/i.test(file)) return null
  const name = reduce(file)
  return SHOT.test(name) ? name : null
}

function checkShot(name, what) {
  if (typeof name !== 'string' || !SHOT.test(name) || reduce(name) !== name)
    throw refuse('bad_name', `bad_name: ${what} "${String(name).slice(0, 200)}" is not a screenshot name: letters, digits, dot, dash, underscore, 186 at most, without .png or CI's _<n>_<UUID> suffix`)
  return name
}

// ---------- arguments ----------

function parseArgs(argv) {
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
  return { commit: o.commit, out: o.out, config: o.config, shots: o.shots, beforeOf: before }
}

// --config may not be a symlink (the library's work-tree check reads where the link sits).
function checkConfigPath(configFile, repoDir) {
  let st
  try {
    st = fs.lstatSync(path.resolve(repoDir, configFile))
  } catch {
    return
  }
  if (st.isSymbolicLink()) throw refuse('config_symlink', `config_symlink: --config ${configFile} is a symlink; give the file itself`)
}

// ---------- git ----------

// Whether commit a (already resolved) is b or an ancestor of it.
const isAncestor = (repoDir, a, b, env) => git(repoDir, ['merge-base', '--is-ancestor', a, b], { env }).status === 0

function commitTimeMs(repoDir, sha, env) {
  const r = git(repoDir, ['show', '-s', '--no-show-signature', '--format=%ct', sha], { env })
  const s = Number(r.stdout.trim())
  return r.status === 0 && s > 0 ? s * 1000 : null
}

function firstParent(repoDir, sha, env) {
  const r = git(repoDir, ['rev-parse', '--verify', '--quiet', `${sha}^1`], { env })
  return r.status === 0 && SHA.test(r.stdout.trim()) ? r.stdout.trim() : null
}

// The merge commit's ancestors, nearest first: commit -> place in `git rev-list --topo-order`.
function ancestry(repoDir, merge, env) {
  const r = git(repoDir, ['rev-list', '--topo-order', merge], { env })
  const order = new Map()
  if (r.status === 0) r.stdout.split('\n').forEach((sha, i) => { if (sha) order.set(sha, i) })
  return order
}

// Which of these commit ids the repo knows, in one call.
function knownCommits(repoDir, shas, env) {
  const known = new Set()
  const ids = shas.filter(s => SHA.test(s))
  if (!ids.length) return known
  const r = git(repoDir, ['cat-file', '--batch-check=%(objectname) %(objecttype)'], { env, input: `${ids.join('\n')}\n` })
  for (const line of r.stdout.split('\n')) {
    const [sha, type] = line.split(' ')
    if (type === 'commit') known.add(sha)
  }
  return known
}

// ---------- choosing runs ----------

const startedMs = run => Date.parse(run.started_at)
const newestFirst = runs => [...runs].sort((x, y) => startedMs(y) - startedMs(x))
const count = (tally, reason) => { tally[reason] = (tally[reason] ?? 0) + 1 }

// The reason a run's shape rules it out, or null. Checked here whatever the API filtered.
function shapeReason(run, { repo, branch, workflow }) {
  if (!run.repo || run.repo.toLowerCase() !== repo.toLowerCase()) return 'other_repo'
  if (run.head_branch !== branch) return 'other_branch'
  if (run.path !== workflow) return 'other_workflow'
  if (!EVENTS.has(run.event)) return 'other_event'
  return null
}

// The block's artifact pattern as a regex: runs of * collapse to one, and three at most, so
// matching stays linear.
function patternRegex(pattern) {
  const collapsed = pattern.replace(/\*+/g, '*')
  if ((collapsed.match(/\*/g) ?? []).length > 3) throw refuse('bad_config', `bad_config: iphone.artifact_pattern "${pattern}" has more than three *`)
  return new RegExp(`^${collapsed.split('*').map(p => p.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('[A-Za-z0-9._-]*')}$`)
}

// The newest unexpired artifact matching the pattern, whether another live one shares its
// name, and whether an expired one matched.
function pickSet(artifacts, re) {
  const matching = artifacts.filter(a => re.test(a.name))
  const live = matching.filter(a => !a.expired).sort((x, y) => Date.parse(y.created_at) - Date.parse(x.created_at))
  const art = live[0] ?? null
  return { art, ambiguous: !!art && live.filter(a => a.name === art.name).length > 1, expired: matching.some(a => a.expired) }
}

const runFacts = run => ({ run_id: run.id, run_latest_attempt: run.attempt })

// The reason a later run cannot give a merge commit's after set, or null. The repo's
// ancestry check runs last, once per head commit (memo).
function laterReason(run, ctx, known, now, memo) {
  const shape = shapeReason(run, ctx)
  if (shape) return shape
  if (!LATER_EVENTS.has(run.event)) return 'other_event'
  if (run.status !== 'completed' || run.conclusion !== 'success') return 'not_success'
  if (!known.has(run.head_sha)) return 'unknown_commit'
  if (now - startedMs(run) > CI_SET_RETENTION_MS) return 'too_old'
  if (!memo.has(run.head_sha)) memo.set(run.head_sha, isAncestor(ctx.repoDir, ctx.merge, run.head_sha, ctx.env))
  return memo.get(run.head_sha) ? null : 'not_descendant'
}

// A merge commit with no run of its own: the earliest successful default-branch scheduled or
// dispatched run whose head commit has the merge commit as a strict ancestor, and that holds
// a set. Merges in one window share it. Counts what it passes over into `passed`.
async function findLater({ client, ctx, ip, re, now, passed }) {
  const t = commitTimeMs(ctx.repoDir, ctx.merge, ctx.env)
  const since = new Date(Math.max(t ?? 0, now - CI_SET_RETENTION_MS) - DAY_MS).toISOString().slice(0, 10)
  const listed = await client.listRuns({ workflow: ip.workflow, branch: ctx.branch, since })
  if (listed.capped) passed.capped_by = 'run_pages'
  const runs = listed.runs.filter(r => r.head_sha !== ctx.merge)
  const known = knownCommits(ctx.repoDir, [...new Set(runs.map(r => r.head_sha))], ctx.env)
  const memo = new Map()
  const candidates = []
  for (const run of runs) {
    const why = laterReason(run, ctx, known, now, memo)
    if (why) count(passed, why)
    else candidates.push(run)
  }
  candidates.sort((x, y) => Date.parse(x.created_at) - Date.parse(y.created_at) || x.id - y.id)
  for (const [i, run] of candidates.entries()) {
    if (i === MAX_BEFORE_RUNS) { passed.capped_by = 'artifact_lists'; break }
    const set = pickSet(await client.runArtifacts(run.id), re)
    if (set.ambiguous) throw refuse('ambiguous_set', `ambiguous_set: run ${run.id} holds two live artifacts named ${set.art.name}; gh could download either`, runFacts(run))
    if (set.art) return { run, art: set.art, passed, later: true }
    if (set.expired) { count(passed, 'too_old'); continue }
    // The earliest run may still list its set: wait for it, rather than take a later one.
    if (now - Date.parse(run.updated_at ?? run.started_at) < SET_SETTLE_MS)
      throw refuse('ci_pending', `ci_pending: run ${run.id}, the earliest later run that contains the merge commit, finished under ${SET_SETTLE_MS / 60_000} minutes ago and lists no set yet`, { reason: 'no_set_yet', ...runFacts(run), passed_over: passed })
    count(passed, 'no_set')
  }
  return null
}

async function findAfter({ client, ctx, ip, re, now }) {
  const passed = {}
  const runs = []
  for (const run of (await client.listRuns({ workflow: ip.workflow, branch: ctx.branch, headSha: ctx.merge })).runs) {
    if (run.head_sha !== ctx.merge) continue
    const why = shapeReason(run, ctx)
    if (why) count(passed, why)
    else runs.push(run)
  }
  if (!runs.length) {
    const t = commitTimeMs(ctx.repoDir, ctx.merge, ctx.env)
    if (t !== null && now - t > CI_SET_RETENTION_MS)
      throw refuse('ci_unavailable', 'ci_unavailable: no CI run for the merge commit, and it is over 7 days old: its sets are gone', { reason: 'too_old', passed_over: passed })
    const later = await findLater({ client, ctx, ip, re, now, passed })
    if (later) return later
    throw refuse('ci_pending', 'ci_pending: no CI run of the iPhone workflow for the merge commit, nor a later scheduled or dispatched run that contains it, yet; try again later', { reason: 'no_run', passed_over: passed })
  }
  const seen = {}
  const jobOf = async run => (await client.runJobs(run.id)).find(j => j.name === ip.job)
  for (const run of newestFirst(runs)) {
    if (run.status !== 'completed') { seen.pending ??= run; continue }
    // Its set is gone, and a failed run that old cannot come back.
    if (now - startedMs(run) > CI_SET_RETENTION_MS) continue
    if (run.conclusion !== 'success') {
      // Failed in another job with the iPhone job skipped: no attempt will make a set.
      if ((await jobOf(run))?.conclusion === 'skipped') seen.skipped ??= run
      else seen.notSuccess ??= run
      continue
    }
    const set = pickSet(await client.runArtifacts(run.id), re)
    if (set.ambiguous) throw refuse('ambiguous_set', `ambiguous_set: run ${run.id} holds two live artifacts named ${set.art.name}; gh could download either`, runFacts(run))
    if (set.art) return { run, art: set.art, passed }
    if (set.expired) continue
    const job = await jobOf(run)
    if (!job) seen.missingJob ??= run
    else if (job.conclusion === 'skipped') seen.skipped ??= run
    else if (now - Date.parse(run.updated_at ?? run.started_at) < SET_SETTLE_MS) seen.settling ??= run
    else seen.noSet ??= run
  }
  const extra = (reason, run, more = {}) => ({ reason, ...more, ...(run ? runFacts(run) : {}), passed_over: passed })
  const { pending, settling, notSuccess, skipped, missingJob, noSet } = seen
  if (pending) throw refuse('ci_pending', `ci_pending: run ${pending.id} for the merge commit is ${pending.status}; try again later`, extra('in_progress', pending))
  if (settling) throw refuse('ci_pending', `ci_pending: run ${settling.id} finished under ${SET_SETTLE_MS / 60_000} minutes ago and lists no set yet`, extra('no_set_yet', settling))
  if (notSuccess) throw refuse('ci_pending', `ci_pending: run ${notSuccess.id} for the merge commit ended ${notSuccess.conclusion}; a later attempt may upload the set`, extra('not_success', notSuccess, { conclusion: notSuccess.conclusion }))
  if (skipped) throw refuse('ci_unavailable', `ci_unavailable: the job "${ip.job}" was skipped for the merge commit (run ${skipped.id})`, extra('job_skipped', skipped))
  if (missingJob) throw refuse('ci_unavailable', `ci_unavailable: run ${missingJob.id} has no job named "${ip.job}"`, extra('job_not_found', missingJob))
  if (noSet) throw refuse('ci_unavailable', `ci_unavailable: run ${noSet.id} succeeded but uploaded no set matching ${ip.artifact_pattern}`, extra('no_set', noSet))
  // Only runs past retention, or with an expired set, are left.
  throw refuse('ci_unavailable', 'ci_unavailable: the merge commit\'s runs are over 7 days old: their sets are gone', extra('too_old', null))
}

function beforeReason(run, ctx, order, known, now) {
  const shape = shapeReason(run, ctx)
  if (shape) return shape
  if (run.status !== 'completed' || run.conclusion !== 'success') return 'not_success'
  if (!order.has(run.head_sha)) return known.has(run.head_sha) ? 'not_ancestor' : 'unknown_commit'
  if (now - startedMs(run) > CI_SET_RETENTION_MS) return 'too_old'
  return null
}

async function findBefore({ client, ctx, ip, re, now, until, afterId }) {
  const passed = {}
  const since = new Date(now - CI_SET_RETENTION_MS - DAY_MS).toISOString().slice(0, 10)
  const listed = await client.listRuns({ workflow: ip.workflow, branch: ctx.branch, since, until })
  // A later after run is not counted as a before passed over.
  const runs = listed.runs.filter(r => r.head_sha !== ctx.merge && r.id !== afterId)
  const order = ancestry(ctx.repoDir, ctx.merge, ctx.env)
  const known = knownCommits(ctx.repoDir, [...new Set(runs.map(r => r.head_sha).filter(s => !order.has(s)))], ctx.env)
  const candidates = []
  for (const run of runs) {
    const why = beforeReason(run, ctx, order, known, now)
    if (why) count(passed, why)
    else candidates.push(run)
  }
  candidates.sort((x, y) => order.get(x.head_sha) - order.get(y.head_sha) || startedMs(y) - startedMs(x))
  for (const [i, run] of candidates.entries()) {
    if (i === MAX_BEFORE_RUNS) return { run: null, art: null, passed, capped: 'artifact_lists' }
    const set = pickSet(await client.runArtifacts(run.id), re)
    if (set.ambiguous) return { run, art: set.art, passed, error: 'ambiguous_set' }
    if (set.art) return { run, art: set.art, passed }
    count(passed, 'no_set')
  }
  return { run: null, art: null, passed, capped: listed.capped ? 'run_pages' : null }
}

// ---------- reading a set ----------

// The set's folder must be the only thing in its jail after the download.
function checkJail(jail) {
  const extra = fs.readdirSync(jail).filter(n => n !== 'set')
  if (extra.length) throw refuse('unsafe_set', `unsafe_set: the download wrote outside the set's folder (${extra.length} entr${extra.length === 1 ? 'y' : 'ies'})`)
}

// Bytes and entries under dir, symlinks not followed; stops counting past the limits.
function measure(dir, maxBytes, maxEntries) {
  let bytes = 0
  let entries = 0
  const walk = d => {
    let names = []
    try {
      names = fs.readdirSync(d)
    } catch {
      return
    }
    for (const n of names) {
      if (bytes > maxBytes || entries > maxEntries) return
      entries++
      let st
      try {
        st = fs.lstatSync(path.join(d, n))
      } catch {
        continue
      }
      bytes += st.size
      if (st.isDirectory()) walk(path.join(d, n))
    }
  }
  walk(dir)
  return { bytes, entries }
}

// Walks a downloaded set with lstat. Returns { byKey: Map(lower name -> [{ file, name, code? }]),
// ignored }. A named .png over the size limit is kept with code file_too_large.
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
    const name = screenshotName(file)
    if (!name) { ignored++; continue }
    const key = name.toLowerCase()
    if (!byKey.has(key)) byKey.set(key, [])
    byKey.get(key).push({ file, name, ...(st.size > MAX_BYTES ? { code: 'file_too_large' } : {}) })
  }
  return { byKey, ignored }
}

// ---------- the before decision ----------

// Decides one shot from its hits, pure. `after`: the after set's hits for the shot.
// `before`: { hits: name => hits } when the earlier set was read, else { reason, code? }.
// A hit carrying `code` could not be read. Returns { name, status, after, before,
// before_key_ignored? }, where after and before are { hit, from? } or a reason object.
export function resolveShot({ shot, key, after, before, launchCommit }) {
  if (after.length > 1) return { name: shot, status: 'ambiguous', after: { reason: 'ambiguous', files: after.length }, before: null }
  if (!after.length) return { name: shot, status: 'screenshot_missing', after: { reason: 'screenshot_missing' }, before: null }
  if (after[0].code) return { name: shot, status: 'unreadable', after: { reason: 'unreadable', code: after[0].code }, before: null }
  const done = (b, more = {}) => ({ name: shot, status: b.hit ? 'pair' : 'after_only', after: { hit: after[0] }, before: b, ...more })
  const fromHits = (hits, from) => {
    const f = from ? { from } : {}
    if (hits.length > 1) return { reason: 'earlier_ambiguous', files: hits.length, ...f }
    if (hits[0].code) return { reason: 'before_unreadable', code: hits[0].code, ...f }
    return { hit: hits[0], ...f }
  }
  if (before.hits) {
    const same = before.hits(shot)
    if (same.length) return done(fromHits(same), key !== undefined ? { before_key_ignored: true } : {})
  }
  if (key === 'none') return done({ reason: 'new_screen' })
  if (key === 'launch') return done({ reason: 'launch', commit: launchCommit })
  if (!before.hits) return done({ reason: before.reason, ...(before.code ? { code: before.code } : {}) })
  if (key === undefined) return done({ reason: 'not_named' })
  const other = before.hits(key)
  if (!other.length) return done({ reason: 'earlier_missing', from: key })
  return done(fromHits(other, key))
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

// The `gh run download` processes whose --dir is inside dir: [{ pid, pgid }].
function downloadsInto(dir, env) {
  const r = spawnSync('ps', ['-A', '-ww', '-o', 'pid=', '-o', 'pgid=', '-o', 'command='], { encoding: 'utf8', env, maxBuffer: 16 * 1024 * 1024 })
  if (r.status !== 0) return { found: [], own: null }
  const found = []
  let own = null
  for (const line of r.stdout.split('\n')) {
    const m = /^\s*(\d+)\s+(\d+)\s+(.*)$/.exec(line)
    if (!m) continue
    const [pid, pgid, cmd] = [Number(m[1]), Number(m[2]), m[3]]
    if (pid === process.pid) own = pgid
    if (!/(?:^|[\s/])gh run download\s/.test(cmd)) continue
    const at = cmd.lastIndexOf(' --dir ')
    if (at < 0) continue
    const target = cmd.slice(at + ' --dir '.length)
    if (target === dir || target.startsWith(`${dir}/`)) found.push({ pid, pgid })
  }
  return { found, own }
}

// Removes work folders an earlier fetch left: its owner is gone, its owner file is older
// than maxAgeMs, or (no owner file) it is over 24 hours old. A `gh run download` into it is
// killed with its whole group; no other process is touched. Returns the folders removed.
export function sweepWorkDirs(tmp = os.tmpdir(), { env = process.env, maxAgeMs = DEFAULT_LIMITS.totalMs + STALE_SLACK_MS } = {}) {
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
    if (owner) {
      const age = Date.now() - Date.parse(owner.started)
      if (Number.isInteger(owner.pid) && pidAlive(owner.pid) && !(age > maxAgeMs)) continue
    } else if (Date.now() - st.mtimeMs < STALE_UNOWNED_MS) continue
    for (const real of new Set([dir, fs.realpathSync.native(dir)])) {
      const { found, own } = downloadsInto(real, env)
      for (const { pid, pgid } of found) {
        try {
          if (pgid > 1 && pgid !== own) process.kill(-pgid, 'SIGKILL')
          else process.kill(pid, 'SIGKILL')
        } catch {}
      }
    }
    try {
      fs.rmSync(dir, { recursive: true, force: true })
      removed.push(dir)
    } catch {}
  }
  return removed
}

// ---------- the command ----------

let signalled = false
let printed = false

export async function run(argv, { cwd = process.cwd(), env = process.env, github = realGithub, stdout = process.stdout, stderr = process.stderr, limits = {}, now, tmpdir } = {}) {
  const started = Date.now()
  let result
  try {
    result = await fetchPictures(argv, { cwd, env: realGithub.cleanEnv(env), github, stderr, limits: { ...DEFAULT_LIMITS, ...limits }, now: now ?? started, started, tmp: tmpdir ?? os.tmpdir() })
    result.seconds = Math.round((Date.now() - started) / 100) / 10
  } catch (e) {
    let code = e.code ?? 'error'
    let message = e.code ? e.message : `error: ${e.message}`
    if (code === 'ENOSPC' || code === 'EDQUOT') {
      code = 'disk_full'
      message = `disk_full: ${e.message}`
    } else if (/^E[A-Z]+$/.test(code)) {
      message = `io_error: ${e.message}`
      code = 'io_error'
    }
    result = { ok: false, code, message, ...(e.extra ?? {}), retryable: RETRYABLE.has(code), seconds: Math.round((Date.now() - started) / 100) / 10 }
    stderr.write(`${TOOL}: ${result.message}\n`)
  }
  if (!signalled) {
    stdout.write(`${JSON.stringify(result, null, 2)}\n`)
    printed = true
  }
  return { exitCode: result.ok ? 0 : 1, result }
}

function earlierPictures(out) {
  try {
    return readRun(out).pictures
  } catch (e) {
    if (e.code === 'no_marker') return []
    throw e
  }
}

const sideNames = shot => ['after', 'before'].map(s => `iphone-${shot}-${s}`.toLowerCase())
const nameTaken = (out, name, why) => refuse('name_taken', `name_taken: ${out} already holds ${name}, ${why}; use a fresh --out, or remove the folder`)

async function fetchPictures(argv, { cwd, env, github, stderr, limits, now, started, tmp }) {
  const o = parseArgs(argv)
  sweepWorkDirs(tmp, { env, maxAgeMs: limits.totalMs + STALE_SLACK_MS })
  checkOutputDir(o.out)
  const repoDir = requireRepoRoot(cwd, { env })
  if (o.config) checkConfigPath(o.config, repoDir)
  const config = readPicturesConfig({ repoDir, configFile: o.config })
  if (config.source.from === 'file')
    stderr.write(`${TOOL}: pictures block read from --config ${config.source.path}, not the default branch (for the tools' own checks only)\n`)
  const ip = iphoneSettings(config)
  const re = patternRegex(ip.artifact_pattern)
  const merge = resolveCommit(repoDir, o.commit, { env })
  const branch = defaultBranch(repoDir)
  if (!isAncestor(repoDir, merge, branch.fullRef, env))
    throw refuse('not_on_default_branch', `not_on_default_branch: ${merge.slice(0, 12)} is not on ${branch.fullRef} as this repo knows it; fetch origin, or name the merge commit on the default branch`)

  // A reused --out: refuse before any gh call when it holds a named shot from elsewhere.
  // Another tool's picture under one of these names is the library's to refuse.
  const earlier = earlierPictures(o.out).filter(p => p.tool === TOOL)
  for (const shot of o.shots)
    for (const p of earlier)
      if (sideNames(shot).includes(p.name.toLowerCase()) && p.details?.merge_commit !== merge)
        throw nameTaken(o.out, p.name, 'from another merge commit')

  const repo = github.repoFromOrigin(repoDir, { env })
  const client = github.makeClient({ repo, env, limits, deadline: started + limits.totalMs })
  const ctx = { repoDir, env, repo, merge, branch: branch.name, workflow: ip.workflow }

  const after = await findAfter({ client, ctx, ip, re, now })
  const before = await findBefore({ client, ctx, ip, re, now, until: after.run.created_at, afterId: after.run.id })
  if (before.capped) before.passed.capped_by = before.capped
  if (after.art.size > MAX_SET_BYTES)
    throw refuse('set_too_large', `set_too_large: ${after.art.name} is ${after.art.size} bytes; ${MAX_SET_BYTES} at most`, runFacts(after.run))
  let beforeState = null
  if (before.error) beforeState = { reason: 'before_unreadable', code: before.error }
  else if (before.art && before.art.size > MAX_SET_BYTES) beforeState = { reason: 'before_unreadable', code: 'set_too_large' }
  else if (!before.art) beforeState = { reason: before.capped ? 'search_capped' : 'no_earlier_set' }

  const work = fs.realpathSync(fs.mkdtempSync(path.join(tmp, `${TOOL}-`)))
  live.dirs.add(work)
  try {
    fs.writeFileSync(path.join(work, OWNER), JSON.stringify({ pid: process.pid, started: new Date().toISOString() }), { mode: 0o600 })
    const ghTmp = path.join(work, 'ghtmp')
    fs.mkdirSync(ghTmp, { mode: 0o700 })
    const download = async (side, pick) => {
      const jail = path.join(work, side)
      const dir = path.join(jail, 'set')
      fs.mkdirSync(jail, { mode: 0o700 })
      fs.mkdirSync(dir, { mode: 0o700 })
      const watch = () => {
        const { bytes, entries } = measure(jail, limits.downloadMaxBytes, limits.downloadMaxEntries)
        if (bytes > limits.downloadMaxBytes) return refuse('set_too_large', `set_too_large: ${pick.art.name} unpacked past ${limits.downloadMaxBytes} bytes; gh was stopped`, runFacts(pick.run))
        if (entries > limits.downloadMaxEntries) return refuse('too_many_files', `too_many_files: ${pick.art.name} unpacked past ${limits.downloadMaxEntries} entries; gh was stopped`, runFacts(pick.run))
        return null
      }
      await client.downloadArtifact({ runId: pick.run.id, name: pick.art.name, dir, tmpDir: ghTmp, watch })
      checkJail(jail)
      return { ...readSet(dir), dir, run: pick.run, art: pick.art }
    }
    const A = await download('after', after)
    let B = null
    if (!beforeState) {
      try {
        B = await download('before', before)
      } catch (e) {
        if (!PERMANENT_SET.has(e.code)) throw e
        beforeState = { reason: 'before_unreadable', code: e.code }
      }
    }
    return record({ o, ip, A, B, beforeState, beforePick: before, afterPick: after, earlier, config, repo, merge, launchCommit: firstParent(repoDir, merge, env) })
  } finally {
    try {
      fs.rmSync(work, { recursive: true, force: true })
    } catch {}
    live.dirs.delete(work)
  }
}

// Reads and checks each hit that a named shot or --before-of name may use: a hit the
// library's cleaner refuses gets that code.
function checkHits(set, names) {
  if (!set) return
  for (const name of names) {
    const hits = set.byKey.get(name.toLowerCase()) ?? []
    if (hits.length !== 1 || hits[0].code) continue
    const bytes = fs.readFileSync(path.join(set.dir, hits[0].file))
    try {
      cleanPng(bytes)
      hits[0].png = bytes
    } catch (e) {
      hits[0].code = e.code ?? 'broken_png'
    }
  }
}

function record({ o, ip, A, B, beforeState, beforePick, afterPick, earlier, config, repo, merge, launchCommit }) {
  const device = `${ip.device_type}, ${ip.runtime}`
  const names = [...o.shots, ...[...o.beforeOf.values()].filter(v => v !== 'launch' && v !== 'none')]
  checkHits(A, names)
  checkHits(B, names)
  const hitsIn = set => name => set.byKey.get(name.toLowerCase()) ?? []
  const plans = o.shots.map(shot => resolveShot({
    shot,
    key: o.beforeOf.get(shot.toLowerCase()),
    after: hitsIn(A)(shot),
    before: B ? { hits: hitsIn(B) } : beforeState,
    launchCommit,
  }))

  const pictures = []
  const picture = (side, shot, set, hit, more) => {
    const run = set.run
    const p = {
      name: `iphone-${shot}-${side}`,
      png: hit.png,
      source: 'ci_screenshots',
      commit: run.head_sha,
      clock: run.started_at.replace(/\.\d+Z$/, 'Z'),
      device,
      details: {
        side, screenshot: shot, merge_commit: merge, run_id: run.id, run_latest_attempt: run.attempt, artifact: set.art.name,
        workflow: ip.workflow, clock_from: 'run_started_at', device_from: 'pictures_block',
        ...(side === 'after' && afterPick.later ? { contains_merge: true } : {}), ...more,
        ...(SAFE_FILE.test(hit.file) ? { file: hit.file } : {}),
      },
    }
    pictures.push(p)
    return p
  }
  for (const s of plans) {
    if (!s.after.hit) continue
    s.afterPic = picture('after', s.name, A, s.after.hit, s.before.hit ? {} : { before: s.before.reason })
    if (s.before.hit) s.beforePic = picture('before', s.name, B, s.before.hit, s.before.from ? { before_from: s.before.from } : {})
  }

  // A reused --out: every picture it holds for a named shot must be one this call rewrites.
  const writing = new Set(pictures.map(p => p.name.toLowerCase()))
  for (const shot of o.shots)
    for (const p of earlier)
      if (sideNames(shot).includes(p.name.toLowerCase()) && !writing.has(p.name.toLowerCase()))
        throw nameTaken(o.out, p.name, 'and this call would leave it beside new pictures without rewriting it')

  const recorded = pictures.length ? recordPictures({ dir: o.out, tool: TOOL, pictures }) : null
  const found = p => {
    const r = recorded.pictures.find(x => x.name.toLowerCase() === p.name.toLowerCase())
    return { picture: r.name, path: r.path, sha256: r.sha256, commit: p.commit, run_id: p.details.run_id, ...(p.details.file ? { file: p.details.file } : {}) }
  }
  const screenshots = plans.map(s => {
    if (!s.afterPic) return { name: s.name, status: s.status, after: s.after, before: s.before }
    const before = s.beforePic ? { ...found(s.beforePic), ...(s.before.from ? { from: s.before.from } : {}) } : s.before
    return { name: s.name, status: s.status, after: found(s.afterPic), before, ...(s.before_key_ignored ? { before_key_ignored: true } : {}) }
  })
  const facts = (run, art) => ({ run_id: run.id, run_latest_attempt: run.attempt, commit: run.head_sha, artifact: art.name, started_at: run.started_at })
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
    after: {
      ...facts(A.run, A.art), ...(A.ignored ? { ignored_files: A.ignored } : {}),
      ...(afterPick.later ? { event: A.run.event, contains_merge: true } : {}),
    },
    before: B
      ? { ...facts(B.run, B.art), ...(B.ignored ? { ignored_files: B.ignored } : {}) }
      : beforePick.run && beforePick.art ? { ...facts(beforePick.run, beforePick.art), unreadable: beforeState.code } : null,
    passed_over: { after: afterPick.later ? afterPick.passed : {}, before: beforePick.passed },
    screenshots,
  }
}

// ---------- entry ----------

const isMain = process.argv[1] && pathToFileURL(fs.realpathSync(process.argv[1])).href === pathToFileURL(fileURLToPath(import.meta.url)).href
if (isMain) {
  // Library calls read process.env: clean it before anything runs.
  for (const k of Object.keys(process.env)) if (k.startsWith('GIT_')) delete process.env[k]
  process.env.PATH = realGithub.absolutePath(process.env.PATH)
  const processStart = Date.now()
  for (const sig of ['SIGINT', 'SIGTERM', 'SIGHUP']) {
    process.on(sig, () => {
      if (signalled) return
      signalled = true
      realGithub.killAllGh()
      for (const dir of live.dirs) try { fs.rmSync(dir, { recursive: true, force: true }) } catch {}
      if (!printed)
        process.stdout.write(`${JSON.stringify({ ok: false, code: 'interrupted', message: `interrupted: stopped by ${sig}`, retryable: true, seconds: Math.round((Date.now() - processStart) / 100) / 10 }, null, 2)}\n`)
      process.exit(128 + os.constants.signals[sig])
    })
  }
  const { exitCode } = await run(process.argv.slice(2))
  process.exitCode = exitCode
}
