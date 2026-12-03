#!/usr/bin/env node
// iPhone before pictures from a fresh simulator: the screen the app opens on, at the commit
// before a merge, on stub data (Picture taking plan, "iPhone before from a simulator (U4)",
// D10, D11, D14). Run it from a product repo's root:
//
//   node phone-sim-before.mjs --commit <the commit before the merge> --shot <name>
//        [--shot <name>]... (three at most) --out $TMPDIR/pictures/<repo>/<issue> [--config <file>]
//
// It exports the app at that commit, builds it for the simulator (xcodebuild build, Debug, no
// tests), installs it on the tool's own simulator, launches it with the pictures block's stub
// launch settings, fixes the status bar, captures the screen until it holds still, checks the
// app is still running, records the capture once per --shot as `iphone-<name>-before` (source
// simulator) through lib/manifest.mjs, and shuts the simulator down. One build and one capture
// serve every --shot. A name follows the fetch tool's grammar (a letter or digit first, then
// letters, digits, dot, dash, underscore; 186 at most; no .png or CI suffix).
//
// ---------- OUTPUT ----------
//
// One JSON object on standard output. Exit 0 (pass), 1 (fail), or 128 plus the signal's
// number (interrupted: 130 SIGINT, 143 SIGTERM, 129 SIGHUP). `timings` is always present.
//
// Pass:
//   { ok: true, tool, config, repo, commit, dir, device, udid, device_created,
//     devices_deleted: [udid], bundle_id, packages_pinned, sources_retimed, clock,
//     captures_taken, pressure: { start, build, boot, screenshot },
//     pictures: [{ name, picture, path, sha256, commit }], swept,
//     timings: { export, build, boot, install_launch, screenshot }, seconds,
//     cleanup?: [note], device_left_booted?: true }
//   clock: the capture's time, UTC, to the second ("2026-01-02T03:04:05Z"), the manifest's.
//   swept: { work: [repo], apps: [name], devices: [udid], builds: [pid] }, what a dead run left.
//
// Fail:
//   { ok: false, code, message, retryable, seconds, timings, step,
//     reason?, at?, call?, exit?, cause?, level?, pids?, runs?, job?, run_reasons?, free_gb?,
//     captures_taken?, cache_reset?, udid?, device_created?, devices_deleted?, swept?,
//     cleanup?, device_left_booted? }
//   step: what was running: start, export, build, boot, install, launch, settle or record.
//   swept once the sweep has run; udid, device_created, devices_deleted once the device is
//   known. cleanup: free-text notes when clean-up could not do something; device_left_booted
//   when it could not shut the device down.
//
// Interrupted: { ok: false, code: 'interrupted', message, retryable: true, seconds, timings, step }
//
// Codes, with retryable (a retry of the same call may pass):
//   busy (yes)                 the Mac is in use; reasons below
//   timeout (yes)              reason step (one child over its limit) or overall (the run's)
//   interrupted (yes)          a signal stopped the run
//   disk_full (yes)            the disk filled during the run
//   io_error                   a file-system error: yes with reason transient (EBUSY, EAGAIN,
//                              EMFILE, ENFILE, ENOTEMPTY), else no
//   device_failed (yes)        simctl could not change the device; reason device_gone when
//                              something deleted it
//   boot_failed (yes), install_failed (yes), launch_failed (yes), screenshot_failed (yes)
//   app_not_running (yes)      after the capture, the launched app's process was gone, or not
//                              on this device; nothing is recorded
//   not_settled (yes)          no three captures in a row matched; carries captures_taken
//   build_failed               reason infra or packages: yes; pins or compile: no
//   bad_arg, bad_name, device_refused, launch_refused, release_refused, config_symlink,
//   not_on_default_branch, name_taken, pair_mismatch, cache_refused, runtime_missing,
//   device_type_missing, project_missing, app_missing, app_ambiguous, app_unreadable,
//   bad_bundle_id, file_too_large, no_xcode, error (no)
//   and, all permanent: lib/github.mjs not_github; lib/config.mjs bad_config,
//   no_default_branch, cannot_open, config_in_repo; lib/export.mjs bad_commit, export_failed,
//   not_repo_root, symlink_refused, symlink; lib/fixtures.mjs fixture_missing, bad_fixture;
//   lib/png.mjs not_png, image_too_large and its other refusals; lib/scratch.mjs and
//   lib/manifest.mjs refusals of the output folder (bad_field, ...).
//   probe_failed never reaches the output: an unreadable probe is busy (pressure_unknown,
//   processes_unknown) or app_not_running.
//   error: anything without a code of its own (Node's ERR_* codes are kept in the message).
//
// busy reasons, and the points (`at`) each can come from:
//   another_run          start              another run holds the lock
//   memory_pressure      start build boot screenshot   carries level
//   pressure_unknown     start build boot screenshot   carries cause
//   processes_unknown    start build boot screenshot   carries cause
//   runner_job           start build boot screenshot   carries pids (Runner.Worker)
//   xcodebuild           start build boot screenshot   carries pids
//   ci_run               start build boot screenshot   carries runs, job, run_reasons
//   ci_unknown           start build boot screenshot   carries cause (gh_auth and no_gh need
//                                                      a person: sign gh in, install it)
//   disk_low             build                         carries free_gb
//   output_taken         record                        another capture took the --out folder
//
// launch_refused reasons: flag (a command-line flag that would add a setting),
// simctl_child_in_env (the environment holds SIMCTL_CHILD_*), refused_name (a block setting
// named DYLD_* or SIMCTL_*), argument, name, value (lib/simulator.mjs: a launch argument, a
// setting's name or its value it does not pass). device_refused and release_refused from a
// flag carry reason flag too.
//
// ---------- WHAT A CALLER MUST DO ----------
//
//   - Give it at least its total limit (45 minutes) plus 5 minutes, and stop it with TERM
//     before KILL: a KILL leaves the build and the booted device until the next run's sweep.
//   - Cap attempts per item: several retryable answers (busy, not_settled, build_failed infra)
//     can repeat for a fixed commit.
//   - Fetch origin first: a stale origin answers not_on_default_branch, which is permanent.
//   - Never run it inside a CI runner job on this Mac: it would count its own runner as busy.
//   - One --out folder per item and merge commit (name_taken, pair_mismatch).
//
// ---------- WHAT IT TRUSTS ----------
//
// The pictured commit's code is built and its build steps run as the user, with the user's
// files and network in reach: package resolution clones the app's declared packages, and
// package plugins and build scripts run. There is no sandbox. Use it only for commits as
// trusted as the owner's own code: so the commit must be on the default branch as the repo
// knows it (no fetch). The tool also trusts the parent environment (the cleaning below stops
// accidents and keeps keys out of the build), GitHub's answer about runs, and `ps` and
// `sysctl`.
//
// ---------- WHAT EACH GUARD DOES, AND DOES NOT DO ----------
//
//   - The commit: refused (not_on_default_branch) unless it is an ancestor of
//     refs/remotes/origin/<default branch> in the local repo (the full ref, so a tag or local
//     branch named "origin/main" cannot stand in). The pictures block is read from that
//     branch (lib/config.mjs), never from the pictured commit; --config may not be a symlink
//     and, per the library, may not sit in a git work tree. When --out holds an iPhone after
//     recorded by the fetch tool, --commit must be the first parent of that after's merge
//     commit (git rev-parse <merge>^1, local), else pair_mismatch.
//   - The device: one simulator named pulse-pictures, found by that exact name. No flag can
//     name a device (--device, --udid, ... are refused with device_refused). The block's
//     runtime and device type, by name or identifier, must be installed and available
//     (runtime_missing, device_type_missing; nothing is downloaded or substituted); of two
//     runtimes that match, an available one is used. A missing device is created; one with
//     another device type or runtime, or unavailable, is deleted and created again; when more
//     than one device carries the name, every one is deleted and one is created. Each run
//     shuts it down, erases it, boots it and installs, so no sign-in or earlier data can be
//     on it. When the erase or the boot fails (not a timeout), clean-up deletes the device,
//     so the next run makes a fresh one. lib/simulator.mjs refuses any change to a device
//     whose listed name is not pulse-pictures. It does not stop another program from using
//     the device by its name meanwhile.
//   - Launch settings: arguments and environment come only from the block. The command has no
//     flag that adds one, and a parent environment holding any SIMCTL_CHILD_* name (which
//     simctl would pass to the app) is refused outright. Block names starting DYLD_ or SIMCTL_
//     are refused. A { fixture_body, encoding } value is built here from that file in the
//     exported commit's fixtures folder: the folder must be a plain path with no symlink on
//     the way, the file a regular file there (lib/fixtures.mjs), base64 or json as the block
//     says. The flag lists below only choose the error code; the allow-list of flags is the
//     control.
//   - The build: always Debug, ad-hoc signed, no index store; --configuration and --release
//     are refused (release_refused), and the block has no key for it. When the commit holds
//     the project's Package.resolved the build passes -onlyUsePackageVersionsFromResolvedFile,
//     so package versions cannot drift from it; without one they float and the pass says
//     packages_pinned: false. A warm build reuses the cache: the export lands at a fixed path
//     and git gives each file the commit's time, so when the cache's last finished build was
//     another commit (or none), every exported file's time is set to now first, so a file
//     that changed between two commits made in the same second is rebuilt
//     (sources_retimed: true). A failed build answers by reason: packages deletes the cached
//     package clones first, a corrupt module cache deletes the derived data first (both in
//     cache_reset).
//   - The app: after the build, exactly one .app folder must sit in the products folder
//     (every .app there is deleted before the build), else app_missing or app_ambiguous; a
//     symlink is app_ambiguous, no Info.plist app_unreadable. Its bundle id comes from its
//     Info.plist and must be plain reverse-DNS.
//   - The picture: the status bar is overridden (9:41, full battery and signal). After 3 s,
//     the screen is captured once a second until three captures in a row have the same pixels
//     after the library's cleaner, at most 15; else not_settled. Then the launched app's pid
//     must be alive with its executable under this device's folder (/Devices/<udid>/), else
//     app_not_running. A capture over the library's size limit is refused before it is read.
//     The manifest's clock is the moment of the capture (clock_from: capture_time). What it
//     does not do: a system alert, or a launch screen that holds still for the whole window,
//     can still be recorded; the block's launch settings are what must prevent them.
//   - The shared Mac: checked at the start, right before the build, right before the boot and
//     right before the screenshot. Busy when:
//       memory pressure (sysctl kern.memorystatus_vm_pressure_level) is not 1 at the start and
//       before the build; before the boot (right after the tool's own build) a level of 2 is
//       read again every 5 s for up to a minute and the run goes on once it is 1; before the
//       screenshot (the tool's own simulator is up) only a level of 4, or an unknown level,
//       is busy. Level 4 is busy at once everywhere. Unreadable: pressure_unknown.
//       the process list shows a Runner.Worker (a CI runner's job) or any xcodebuild but this
//       process (the check counts every xcodebuild and relies on no child of this run being
//       alive at check time; at each point none is). Runner.Listener (an idle runner) is not
//       busy. Unreadable: processes_unknown.
//       GitHub lists a run of the block's iPhone workflow holding or waiting for a runner (one
//       call per waiting state), and in that run the block's job (matched by exact name, as
//       the fetch tool does) is not listed yet or is not completed (one call per run). A job
//       completed with any conclusion, skipped included, is not busy. More than 10 such runs
//       is busy without reading jobs. Any error: ci_unknown.
//       before the build, the volume holding the cache has less than 10 GB free (disk_low).
//     On busy it stops, shuts the device down, deletes its work and answers busy. There is no
//     flag to skip a check.
//   - One run at a time: a lock file in the cache root holds the holder's pid and its process
//     start time (ps lstart). It is stale only when that pid is gone, or the pid's start time
//     now differs (the pid was reused); never by age, so a Mac that slept keeps its lock. A
//     start time that cannot be read counts as live. A lock with no readable pid (half
//     written) is stale after 60 s by its file time. A second run answers busy (another_run).
//   - The cache: derived data and cloned packages live in ~/Library/Caches/phone-sim-before/
//     <owner>__<name>/, kept between runs so only the first build is cold. Refused
//     (cache_refused) unless ~/Library/Caches is a real folder at that place, nothing below it
//     on the way is a symlink or a file or another user's, and no part of it is in a git work
//     tree or under cloud storage. The export sits at a fixed path in it (run/src); it and the
//     captures exist only during a run.
//   - Clean-up: pass or fail, the pictures are recorded first, then the device is shut down,
//     the export and captures are deleted, every .app in the products folder is deleted, and
//     the lock is released; on SIGINT, SIGTERM or SIGHUP too, after the children's groups are
//     killed. At start, under the lock, it sweeps what a dead run left: its work folder, its
//     .app, a booted pulse-pictures device, and an xcodebuild building into this cache folder
//     (killed with its group). No other process is touched.
//   - Time: every child stops at its own timeout and at the overall limit (45 minutes);
//     clean-up runs after it with its own limits. The git calls and the export are not bounded.
//
// ---------- LIMITS IT DOES NOT COVER ----------
//
//   - Nothing is checked while the build itself runs: a CI job that starts mid-build shares
//     the Mac until the next check.
//   - Load the checks cannot see (an IDE build, `swift build`, another booted simulator, a
//     browser test run) is caught only by memory pressure.
//   - Package versions float when the commit holds no resolved file (packages_pinned: false).
//   - The lock lives under HOME while the device is shared: two HOMEs are two locks.
//   - The block is read from today's default branch while the app is the pictured commit: a
//     change that renamed a launch setting gives a before on wrong data.

import crypto from 'node:crypto'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { defaultBranch, iphoneSettings, readPicturesConfig } from './lib/config.mjs'
import { exportCommit, git, insideExport, inWorkTree, requireRepoRoot, resolveCommit } from './lib/export.mjs'
import { readFixtureBody } from './lib/fixtures.mjs'
import * as realGithub from './lib/github.mjs'
import { readRun, recordPictures } from './lib/manifest.mjs'
import { MAX_BYTES, cleanPng } from './lib/png.mjs'
import { checkOutputDir } from './lib/scratch.mjs'
import * as realSim from './lib/simulator.mjs'

const TOOL = 'phone-sim-before'
const FETCH_TOOL = 'phone-ci-fetch'
const CACHE_NAME = 'phone-sim-before'
// totalMs: the whole run. settleFirstMs: the wait after launch before the first capture.
// captureIntervalMs: between captures. maxCaptures: captures before not_settled. ghMs: one
// GitHub call of the busy check. pressureWaitMs / pressurePollMs: before the boot, how long
// a level of 2 is waited out, read again how often. minFreeBytes: free disk the build needs.
const DEFAULT_LIMITS = Object.freeze({
  ...realSim.DEFAULT_LIMITS, ghMs: realGithub.DEFAULT_LIMITS.ghMs, totalMs: 45 * 60_000,
  settleFirstMs: 3000, captureIntervalMs: 1000, maxCaptures: 15,
  pressureWaitMs: 60_000, pressurePollMs: 5000, minFreeBytes: 10 * 1024 ** 3,
})
// D8: three pairs at most per item per platform.
const MAX_SHOTS = 3
// Captures in a row with the same pixels: two intervals of stillness.
const SETTLE_RUN = 3
// Runs whose jobs are read at one check; past this the check is busy without reading them.
const MAX_RUNS_READ = 10
// A lock file with no readable pid is a half-written one; a writer takes milliseconds.
const HALF_WRITTEN_MS = 60_000
// Taking over a stale lock is tried this often before answering busy.
const TAKEOVER_TRIES = 3
// A takeover guard older than this was left by a taker that died mid-takeover.
const TAKEOVER_GUARD_MS = 5000
const LOCK = 'run.lock'
const TAKEOVER = 'run.lock-takeover'
const RUN_DIR = 'run'
// The commit whose build last finished in this repo's cache.
const BUILT = 'built-commit'

// These lists only choose the error code for a flag; parseArgs accepts only VALUE_FLAGS.
const DEVICE_FLAGS = new Set(['device', 'udid', 'simulator', 'sim', 'destination', 'device-name', 'device-id', 'device-type', 'runtime', 'booted'])
const LAUNCH_FLAGS = new Set(['env', 'environment', 'setenv', 'launch-env', 'launch-environment', 'launch-arg', 'launch-args', 'launch-argument', 'arg', 'args', 'argument', 'arguments', 'fixture', 'fixture-body', 'stub'])
const RELEASE_FLAGS = new Set(['configuration', 'release', 'build-configuration', 'archive'])
const VALUE_FLAGS = new Set(['commit', 'shot', 'out', 'config'])
const SHOT = /^[A-Za-z0-9][A-Za-z0-9._-]{0,185}$/
const TRAILING_PNG = /(?:\.png)+$/i
const UUID_SUFFIX = /_\d+_[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/
const SHA = /^[0-9a-f]{40}$/
const RETRYABLE = new Set(['busy', 'timeout', 'interrupted', 'disk_full', 'device_failed', 'boot_failed', 'install_failed', 'launch_failed', 'screenshot_failed', 'app_not_running', 'not_settled'])
const TRANSIENT_FS = new Set(['EBUSY', 'EAGAIN', 'EMFILE', 'ENFILE', 'ENOTEMPTY'])
const AT_WORDS = { start: 'at the start', build: 'before the build', boot: 'before the boot', screenshot: 'before the screenshot' }

const refuse = (code, message, extra) => Object.assign(new Error(message), { code, ...(extra ? { extra } : {}) })
const sleep = ms => new Promise(r => setTimeout(r, ms))
const secs = ms => Math.round(ms / 100) / 10
export const isRetryable = (code, reason) => RETRYABLE.has(code) ||
  (code === 'build_failed' && (reason === 'packages' || reason === 'infra')) ||
  (code === 'io_error' && reason === 'transient')

// ---------- arguments ----------

const reduce = s => s.replace(TRAILING_PNG, '').replace(UUID_SUFFIX, '').replace(TRAILING_PNG, '')

export function parseArgs(argv) {
  // Anything that could name a device, add a launch setting or ask for another build gets
  // its own code first, whatever else is passed.
  const flags = argv.map(a => /^--?([A-Za-z-]+)(?:=|$)/.exec(a)?.[1]?.toLowerCase()).filter(Boolean)
  for (const [set, code, why] of [
    [DEVICE_FLAGS, 'device_refused', 'the tool uses only its own simulator, pulse-pictures; no flag can name a device'],
    [LAUNCH_FLAGS, 'launch_refused', 'launch arguments and environment come only from the pictures block'],
    [RELEASE_FLAGS, 'release_refused', 'the tool builds Debug only; there is no other configuration'],
  ]) {
    const hit = flags.find(f => set.has(f))
    if (hit) throw refuse(code, `${code}: --${hit}: ${why}`, { reason: 'flag' })
  }
  const o = { shots: [] }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    const m = /^--([a-z-]+)(?:=([\s\S]*))?$/.exec(a)
    if (!m) throw refuse('bad_arg', `bad_arg: unexpected argument "${String(a).slice(0, 200)}"`)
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
    } else if (o[flag] !== undefined) throw refuse('bad_arg', `bad_arg: --${flag} given twice`)
    else o[flag] = value
  }
  if (!o.commit) throw refuse('bad_arg', 'bad_arg: --commit <the commit before the merge> is required')
  if (!o.shots.length) throw refuse('bad_arg', 'bad_arg: give at least one --shot <screenshot name>')
  if (!o.out) throw refuse('bad_arg', 'bad_arg: --out <scratch folder> is required')
  if (o.shots.length > MAX_SHOTS) throw refuse('bad_arg', `bad_arg: ${o.shots.length} shots; three at most per call`)
  for (const s of o.shots)
    if (!SHOT.test(s) || reduce(s) !== s)
      throw refuse('bad_name', `bad_name: --shot "${s.slice(0, 200)}" is not a screenshot name: a letter or digit first, then letters, digits, dot, dash, underscore, 186 at most, without .png or CI's _<n>_<UUID> suffix`)
  return o
}

// simctl passes SIMCTL_CHILD_<NAME> from its own environment to the app, so a parent that
// holds one is trying to set a launch setting from outside the block.
function refuseOutsideSettings(env) {
  const names = Object.keys(env).filter(k => k.toUpperCase().startsWith('SIMCTL_CHILD_')).sort()
  if (names.length)
    throw refuse('launch_refused', `launch_refused: the environment holds ${names.join(', ').slice(0, 300)}; launch settings come only from the pictures block. Unset ${names.length === 1 ? 'it' : 'them'} and run again`, { reason: 'simctl_child_in_env' })
}

function checkBlockNames(ip) {
  for (const name of Object.keys(ip.launch.environment))
    if (realSim.REFUSED_ENV.test(name)) throw refuse('launch_refused', `launch_refused: the block's launch setting ${name} starts with DYLD_ or SIMCTL_; the tool does not pass such settings`, { reason: 'refused_name' })
}

function checkConfigPath(configFile, repoDir) {
  let st
  try {
    st = fs.lstatSync(path.resolve(repoDir, configFile))
  } catch {
    return
  }
  if (st.isSymbolicLink()) throw refuse('config_symlink', `config_symlink: --config ${configFile} is a symlink; give the file itself`)
}

// ---------- the cache folder ----------

const realOrNull = p => {
  try {
    return fs.realpathSync.native(p)
  } catch {
    return null
  }
}
const inside = (child, parent) => child === parent || child.startsWith(parent + path.sep)
// Where macOS keeps cloud and iCloud folders, as parts of a path, in any letter case.
const CLOUD_PARTS = /\/Library\/(?:CloudStorage|Mobile Documents)\//i

// Opens ~/Library/Caches/<CACHE_NAME>[/<sub>], made owner-only. Refused unless
// ~/Library/Caches resolves to exactly <real home>/Library/Caches (so no symlink leads it
// elsewhere, cloud storage included), its real path holds no Library/CloudStorage or
// Library/Mobile Documents part, no level below it is a symlink, a file or another user's,
// and it is in no git work tree. Returns its real path. uid: exported for the tests.
export function openCache(home, sub, { uid = process.getuid?.() } = {}) {
  const bad = why => refuse('cache_refused', `cache_refused: ${why}; the cache must be a plain folder under ~/Library/Caches, outside git and cloud storage`)
  if (typeof home !== 'string' || !path.isAbsolute(home)) throw bad('HOME is not an absolute path')
  const homeReal = realOrNull(home)
  if (!homeReal) throw bad(`${home} does not exist`)
  const caches = path.join(home, 'Library', 'Caches')
  const cachesReal = realOrNull(caches)
  if (!cachesReal) throw bad(`${caches} does not exist`)
  if (cachesReal !== path.join(homeReal, 'Library', 'Caches')) throw bad(`${caches} leads somewhere else (${cachesReal})`)
  // A home folder that itself lives in a synced folder.
  if (CLOUD_PARTS.test(`${cachesReal}/`)) throw bad(`${cachesReal} is under cloud storage`)
  let at = caches
  for (const part of [CACHE_NAME, ...(sub ? [sub] : [])]) {
    at = path.join(at, part)
    let st = fs.lstatSync(at, { throwIfNoEntry: false })
    if (!st) {
      // Two first runs can both find it missing: the second one's EEXIST is fine.
      try {
        fs.mkdirSync(at, { mode: 0o700 })
      } catch (e) {
        if (e.code !== 'EEXIST') throw e
      }
      st = fs.lstatSync(at)
    }
    if (st.isSymbolicLink()) throw bad(`${at} is a symlink`)
    if (!st.isDirectory()) throw bad(`${at} is not a folder`)
    if (uid !== undefined && st.uid !== uid) throw bad(`${at} belongs to another user`)
    fs.chmodSync(at, 0o700)
  }
  const real = realOrNull(at)
  if (!real || !inside(real, cachesReal) || real === cachesReal) throw bad(`${at} is not under ${cachesReal}`)
  const tree = inWorkTree(path.join(real, 'probe'))
  if (tree) throw bad(`${real} is inside the git work tree ${tree}`)
  return real
}

const repoKey = slug => slug.replace('/', '__')

// ---------- one run at a time ----------

const pidAlive = pid => {
  try {
    process.kill(pid, 0)
    return true
  } catch (e) {
    // EPERM: a process of another user holds that pid; it is alive.
    return e.code === 'EPERM'
  }
}

function readLock(file) {
  try {
    const st = fs.lstatSync(file)
    const text = fs.readFileSync(file, 'utf8')
    let j = null
    try {
      j = JSON.parse(text)
    } catch {}
    return { text, mtimeMs: st.mtimeMs, pid: j?.pid, start: j?.start }
  } catch (e) {
    if (e.code === 'ENOENT') return null
    throw e
  }
}

// Stale only when its holder is gone: the pid is dead, or the pid now belongs to a process
// that started at another time. Never by age.
function lockStale(held, startOf) {
  if (!held) return false
  if (!Number.isInteger(held.pid) || held.pid <= 0) return Date.now() - held.mtimeMs > HALF_WRITTEN_MS
  if (!pidAlive(held.pid)) return true
  if (typeof held.start !== 'string') return false
  let now = null
  try {
    now = startOf(held.pid)
  } catch {}
  return typeof now === 'string' && now !== held.start
}

// Takes the run lock in the cache root, or answers busy (another_run). startOf(pid): the
// process's start time or null. beforeTakeover: exported for the tests, called once the
// takeover guard is held.
export function takeRunLock(root, { startOf, beforeTakeover } = {}) {
  const file = path.join(root, LOCK)
  const token = crypto.randomBytes(8).toString('hex')
  let mine = null
  try {
    mine = startOf(process.pid)
  } catch {}
  const text = JSON.stringify({ pid: process.pid, start: mine, started: new Date().toISOString(), token })
  for (let attempt = 0; attempt < TAKEOVER_TRIES; attempt++) {
    try {
      fs.writeFileSync(file, text, { flag: 'wx', mode: 0o600 })
      const held = () => readLock(file)?.text === text
      return { held, release: () => { if (held()) fs.rmSync(file, { force: true }) } }
    } catch (e) {
      if (e.code !== 'EEXIST') throw e
    }
    const held = readLock(file)
    if (held && !lockStale(held, startOf))
      throw refuse('busy', `busy: another run (pid ${held.pid}) holds the simulator and the cache; try again later`, { reason: 'another_run', at: 'start' })
    // One taker at a time removes a stale lock, and only the one it judged stale.
    const guard = path.join(root, TAKEOVER)
    try {
      fs.writeFileSync(guard, `${process.pid}\n`, { flag: 'wx', mode: 0o600 })
    } catch (e) {
      if (e.code !== 'EEXIST') throw e
      const st = fs.lstatSync(guard, { throwIfNoEntry: false })
      if (st && Date.now() - st.mtimeMs > TAKEOVER_GUARD_MS) fs.rmSync(guard, { force: true })
      continue
    }
    try {
      beforeTakeover?.(attempt)
      const again = readLock(file)
      if (again && again.text === held?.text && lockStale(again, startOf)) fs.rmSync(file, { force: true })
    } finally {
      fs.rmSync(guard, { force: true })
    }
  }
  throw refuse('busy', 'busy: another run is taking the lock; try again later', { reason: 'another_run', at: 'start' })
}

// ---------- the work ----------

const PRODUCTS = ['Build', 'Products', `${realSim.CONFIGURATION}-iphonesimulator`]

function removeApps(products) {
  let names = []
  try {
    names = fs.readdirSync(products)
  } catch {
    return []
  }
  const removed = []
  for (const n of names.filter(n => n.toLowerCase().endsWith('.app'))) {
    fs.rmSync(path.join(products, n), { recursive: true, force: true })
    removed.push(n)
  }
  return removed
}

// The one .app folder the build left in the products folder.
function findApp(products) {
  let names = []
  try {
    names = fs.readdirSync(products)
  } catch {}
  const apps = names.filter(n => n.toLowerCase().endsWith('.app'))
  if (!apps.length) throw refuse('app_missing', `app_missing: the build left no .app in ${products}`)
  if (apps.length > 1) throw refuse('app_ambiguous', `app_ambiguous: the build left ${apps.length} .app folders (${apps.slice(0, 5).join(', ')}); the tool pictures only a scheme that builds one app`)
  const app = path.join(products, apps[0])
  const st = fs.lstatSync(app)
  if (st.isSymbolicLink() || !st.isDirectory()) throw refuse('app_ambiguous', `app_ambiguous: ${apps[0]} is not a plain folder`)
  if (!fs.lstatSync(path.join(app, 'Info.plist'), { throwIfNoEntry: false })?.isFile())
    throw refuse('app_unreadable', `app_unreadable: ${apps[0]} has no Info.plist`)
  return app
}

// The block's launch environment, with each fixture body built from the exported commit.
function launchSettings(ip, src) {
  const out = {}
  let dir = null
  for (const [name, value] of Object.entries(ip.launch.environment)) {
    if (typeof value === 'string') {
      out[name] = value
      continue
    }
    if (!dir) {
      dir = insideExport(src, ip.fixtures_dir)
      const st = fs.lstatSync(dir, { throwIfNoEntry: false })
      if (!st?.isDirectory()) throw refuse('fixture_missing', `fixture_missing: the fixtures folder ${ip.fixtures_dir} is not in the commit`)
    }
    const json = JSON.stringify(readFixtureBody(dir, value.fixture_body))
    out[name] = value.encoding === 'base64' ? Buffer.from(json, 'utf8').toString('base64') : json
  }
  return out
}

// The commit whose build last finished in this cache, or null.
function readBuilt(cache) {
  try {
    const s = fs.readFileSync(path.join(cache, BUILT), 'utf8').trim()
    return SHA.test(s) ? s : null
  } catch {
    return null
  }
}

// Every regular file under dir gets now as its time; symlinks are left alone.
function retimeTree(dir, now = new Date()) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name)
    if (e.isDirectory()) retimeTree(p, now)
    else if (e.isFile()) fs.utimesSync(p, now, now)
  }
}

function readCapture(file) {
  const st = fs.lstatSync(file, { throwIfNoEntry: false })
  if (!st?.isFile()) throw refuse('screenshot_failed', 'screenshot_failed: simctl wrote no screenshot file')
  if (st.size > MAX_BYTES) throw refuse('file_too_large', `file_too_large: the screenshot is ${st.size} bytes; ${MAX_BYTES} at most`)
  return fs.readFileSync(file)
}

// Captures until SETTLE_RUN in a row have the same pixels after the cleaner.
async function settle(client, udid, dir, limits) {
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 })
  await sleep(limits.settleFirstMs)
  let prev = null
  let same = 0
  for (let n = 1; n <= limits.maxCaptures; n++) {
    const file = path.join(dir, `capture-${n}.png`)
    await client.screenshot(udid, file)
    const png = readCapture(file)
    fs.rmSync(file, { force: true })
    const clean = cleanPng(png)
    same = prev && prev.pixelsSha256 === clean.pixelsSha256 ? same + 1 : 1
    if (same >= SETTLE_RUN) return { png, captures: n, at: Date.now() }
    prev = clean
    if (n < limits.maxCaptures) await sleep(limits.captureIntervalMs)
  }
  throw refuse('not_settled', `not_settled: ${limits.maxCaptures} captures and no ${SETTLE_RUN} in a row the same; the screen kept changing`, { captures_taken: limits.maxCaptures })
}

// The launched app must still be running, as this device's process.
async function checkAppRunning(client, pid, udid) {
  const marker = `/Devices/${udid}/`
  let procs
  try {
    procs = await client.processes()
  } catch (e) {
    throw refuse('app_not_running', `app_not_running: the process list could not be read to find the app (${e.code}); nothing was recorded`, { cause: e.code ?? 'error' })
  }
  const p = procs.find(x => x.pid === pid)
  if (!p) throw refuse('app_not_running', `app_not_running: the app (pid ${pid}) is not running after the capture; it may have crashed; nothing was recorded`)
  if (!p.name.includes(marker) && !p.command.includes(marker))
    throw refuse('app_not_running', `app_not_running: pid ${pid} is not an app on this device; nothing was recorded`)
}

// The tool's device for the block's device type and runtime, made when missing. Shut down.
async function ensureDevice(client, ip) {
  const matches = (await client.listRuntimes()).filter(r => r.identifier === ip.runtime || r.name === ip.runtime)
  const rt = matches.find(r => r.isAvailable) ?? matches[0]
  if (!rt || !rt.isAvailable)
    throw refuse('runtime_missing', `runtime_missing: the runtime "${ip.runtime}" is ${rt ? 'not available' : 'not installed'} on this Mac; install it in Xcode (the tool downloads nothing)`)
  const ty = (await client.listDeviceTypes()).find(t => t.identifier === ip.device_type || t.name === ip.device_type)
  if (!ty) throw refuse('device_type_missing', `device_type_missing: no device type "${ip.device_type}" on this Mac`)
  if (rt.supportedDeviceTypes && !rt.supportedDeviceTypes.includes(ty.identifier))
    throw refuse('device_type_missing', `device_type_missing: the runtime "${ip.runtime}" does not support "${ip.device_type}"`)
  const mine = (await client.listDevices()).filter(d => d.name === realSim.DEVICE_NAME)
  const fits = d => d.isAvailable && d.runtime === rt.identifier && d.deviceType === ty.identifier
  if (mine.length === 1 && fits(mine[0])) {
    await client.shutdown(mine[0].udid)
    return { udid: mine[0].udid, created: false, deleted: [], label: `${ty.name}, ${rt.name}` }
  }
  const deleted = []
  for (const d of mine) {
    try {
      await client.shutdown(d.udid)
    } catch {}
    await client.deleteDevice(d.udid)
    deleted.push(d.udid)
  }
  return { udid: await client.create(ty.identifier, rt.identifier), created: true, deleted, label: `${ty.name}, ${rt.name}` }
}

// ---------- the shared Mac ----------

const exeName = p => path.basename(p.name)

// Is the memory pressure level acceptable at this point? See the header.
const levelOk = (at, level) => (at === 'screenshot' ? level === 1 || level === 2 : level === 1)

async function busyCheck(at, { client, github, repo, repoDir, ip, env, limits, deadline, levels }) {
  const busy = (reason, words, more = {}) => refuse('busy', `busy: ${words} (checked ${AT_WORDS[at]}); try again later`, { reason, at, ...more })
  const readLevel = async () => {
    try {
      return await client.pressure()
    } catch (e) {
      throw busy('pressure_unknown', `the Mac's memory pressure could not be read (${e.code})`, { cause: e.code ?? 'error' })
    }
  }
  let level = await readLevel()
  if (at === 'boot' && level === 2) {
    // Right after the tool's own build: give the Mac a minute to settle.
    for (const end = Date.now() + limits.pressureWaitMs; level === 2 && Date.now() < end;) {
      await sleep(Math.min(limits.pressurePollMs, Math.max(0, end - Date.now())))
      level = await readLevel()
    }
  }
  if (!levelOk(at, level)) throw busy('memory_pressure', `the Mac reports memory pressure level ${level} (1 is normal)`, { level })
  levels[at] = level
  let procs
  try {
    procs = await client.processes()
  } catch (e) {
    throw busy('processes_unknown', `the process list could not be read (${e.code})`, { cause: e.code ?? 'error' })
  }
  // Every xcodebuild but this process counts: at each check no child of this run is alive.
  const others = procs.filter(p => p.pid !== process.pid)
  const jobs = others.filter(p => exeName(p) === 'Runner.Worker')
  if (jobs.length) throw busy('runner_job', `a CI runner is running a job (Runner.Worker, pid ${jobs.map(p => p.pid).join(', ')})`, { pids: jobs.map(p => p.pid) })
  const builds = others.filter(p => exeName(p) === 'xcodebuild')
  if (builds.length) throw busy('xcodebuild', `an xcodebuild this run did not start is running (pid ${builds.map(p => p.pid).join(', ')})`, { pids: builds.map(p => p.pid) })
  const ghLimits = { ghMs: limits.ghMs, termGraceMs: limits.termGraceMs }
  let ci
  try {
    ci = await github.iphoneRunsInProgress({ repoDir, workflow: ip.workflow, env, limits: ghLimits, deadline })
  } catch (e) {
    throw busy('ci_unknown', `GitHub could not say whether an iPhone CI run is in progress (${e.code})`, { cause: e.code ?? 'error' })
  }
  if (typeof ci?.in_progress !== 'boolean' || !Array.isArray(ci.runs) || (ci.in_progress && !ci.runs.length))
    throw busy('ci_unknown', 'GitHub gave no answer about iPhone CI runs', { cause: 'no_answer' })
  if (!ci.in_progress) return
  const ids = ci.runs.map(r => r.id)
  if (ids.length > MAX_RUNS_READ)
    throw busy('ci_run', `${ids.length} runs of the iPhone workflow are holding or waiting for a runner`, { runs: ids, job: ip.job, run_reasons: Object.fromEntries(ids.map(id => [id, 'too_many_runs'])) })
  const gh = github.makeClient({ repo, env, limits: ghLimits, deadline })
  const reasons = {}
  for (const id of ids) {
    let jobs
    try {
      jobs = await gh.runJobs(id)
    } catch (e) {
      throw busy('ci_unknown', `GitHub could not list the jobs of run ${id} (${e.code})`, { cause: e.code ?? 'error', runs: ids, job: ip.job })
    }
    const job = jobs.find(j => j.name === ip.job)
    if (!job) reasons[id] = 'job_not_listed'
    else if (job.status !== 'completed') reasons[id] = `job_${job.status ?? 'unknown'}`
  }
  const counted = Object.keys(reasons).map(Number)
  if (counted.length)
    throw busy('ci_run', `the job "${ip.job}" of an iPhone CI run is holding or waiting for a runner (run ${counted.join(', ')})`, { runs: counted, job: ip.job, run_reasons: reasons })
}

function checkDisk(cache, limits) {
  const s = fs.statfsSync(cache)
  const free = s.bavail * s.bsize
  if (free < limits.minFreeBytes) {
    const freeGb = Math.round(free / 1024 ** 3 * 10) / 10
    throw refuse('busy', `busy: ${freeGb} GB free on the disk holding the cache, ${Math.round(limits.minFreeBytes / 1024 ** 3 * 10) / 10} GB needed (checked before the build); free some space or try again later`, { reason: 'disk_low', at: 'build', free_gb: freeGb })
  }
}

// What a dead earlier run left. Called holding the lock, so nothing here is a live run's.
async function sweep(root, client) {
  const swept = { work: [], apps: [], devices: [], builds: [] }
  for (const name of fs.readdirSync(root)) {
    const dir = path.join(root, name)
    const st = fs.lstatSync(dir, { throwIfNoEntry: false })
    if (!st?.isDirectory() || st.isSymbolicLink()) continue
    const work = path.join(dir, RUN_DIR)
    if (fs.lstatSync(work, { throwIfNoEntry: false })) {
      fs.rmSync(work, { recursive: true, force: true })
      swept.work.push(name)
    }
    swept.apps.push(...removeApps(path.join(dir, 'DerivedData', ...PRODUCTS)))
  }
  // An xcodebuild building into this cache: the tool's own, from a run that died.
  let procs = []
  try {
    procs = await client.processes()
  } catch {}
  const ownGroup = procs.find(p => p.pid === process.pid)?.pgid
  const marker = `-derivedDataPath ${root}${path.sep}`
  for (const p of procs) {
    if (p.pid === process.pid || exeName(p) !== 'xcodebuild' || !p.command.includes(marker)) continue
    try {
      if (p.pgid === p.pid && p.pgid > 1 && p.pgid !== ownGroup) process.kill(-p.pgid, 'SIGKILL')
      else process.kill(p.pid, 'SIGKILL')
    } catch {}
    swept.builds.push(p.pid)
  }
  // A killed build is gone within milliseconds; two seconds at most.
  for (let i = 0; i < 80 && swept.builds.some(pidAlive); i++) await sleep(25)
  for (const d of (await client.listDevices()).filter(d => d.name === realSim.DEVICE_NAME && d.state !== 'Shutdown')) {
    if (await client.shutdown(d.udid)) swept.devices.push(d.udid)
  }
  return swept
}

// ---------- the command ----------

let signalled = false
let printed = false
// What a signal handler must clean up. Each field of st is set before the thing it names is
// made (udid before the device is changed, runDir before the export, products before the
// build), so clean-up never misses one.
const live = { state: null }

export async function run(argv, { cwd = process.cwd(), env: rawEnv = process.env, sim = realSim, github = realGithub, stdout = process.stdout, stderr = process.stderr, limits = {} } = {}) {
  const started = Date.now()
  const L = { ...DEFAULT_LIMITS, ...limits }
  const env = entryEnv(rawEnv)
  const st = { timings: {}, step: 'start', devicesDeleted: [] }
  live.state = st
  let result
  try {
    result = await take(argv, { cwd, rawEnv, env, sim, github, stderr, limits: L, started, st })
  } catch (e) {
    result = failure(e, st)
    stderr.write(`${TOOL}: ${result.message}\n`)
  } finally {
    const notes = await cleanUp(st, { env, limits: L, sim })
    if (notes.length) result.cleanup = notes
    if (st.leftBooted) result.device_left_booted = true
    if (st.udid) result.devices_deleted = st.devicesDeleted
    live.state = null
  }
  result.seconds = secs(Date.now() - started)
  if (!signalled) {
    stdout.write(`${JSON.stringify(result, null, 2)}\n`)
    printed = true
  }
  return { exitCode: result.ok ? 0 : 1, result }
}

function failure(e, st) {
  let code = e.code ?? 'error'
  let message = e.code ? e.message : `error: ${e.message}`
  const extra = { ...(e.extra ?? {}) }
  if (code === 'ENOSPC' || code === 'EDQUOT') {
    code = 'disk_full'
    message = `disk_full: ${e.message}`
  } else if (/^E[A-Z]+$/.test(code)) {
    if (TRANSIENT_FS.has(code)) extra.reason = 'transient'
    message = `io_error: ${e.message}`
    code = 'io_error'
  } else if (/^ERR_/.test(code)) {
    message = `error: ${code}: ${e.message}`
    code = 'error'
  }
  return {
    ...extra,
    ok: false,
    code,
    message,
    retryable: isRetryable(code, extra.reason),
    step: st.step,
    timings: st.timings,
    ...(st.swept ? { swept: st.swept } : {}),
    ...(st.udid ? { udid: st.udid, device_created: st.deviceCreated, devices_deleted: st.devicesDeleted } : {}),
  }
}

// The parent environment as every child starts from it: PATH cut to absolute entries, every
// GIT_* name dropped (lib/github.mjs cleanEnv), and every DYLD_* name dropped too, so a
// library a shell injects reaches neither git nor Xcode.
export function entryEnv(env) {
  const out = realGithub.cleanEnv(env)
  for (const k of Object.keys(out)) if (k.startsWith('DYLD_')) delete out[k]
  return out
}

// Pass or fail: the device shut down (and deleted when it would not erase or boot), the work
// and the app deleted, the lock released.
async function cleanUp(st, { env, limits, sim }) {
  const notes = []
  if (st.udid) {
    // A client of its own, with no overall deadline: clean-up runs even after it.
    const client = sim.makeSimulator({ env, limits })
    try {
      await client.shutdown(st.udid)
    } catch (e) {
      if (e.extra?.reason !== 'device_gone') {
        notes.push(`the device was not shut down: ${e.code}`)
        st.leftBooted = true
      }
    }
    if (st.deleteDevice) {
      try {
        await client.deleteDevice(st.udid)
        st.devicesDeleted.push(st.udid)
      } catch (e) {
        notes.push(`the device that would not erase or boot was not deleted: ${e.code}`)
      }
    }
  }
  if (st.runDir) try { fs.rmSync(st.runDir, { recursive: true, force: true }) } catch (e) { notes.push(`the work folder was not deleted: ${e.code}`) }
  if (st.products) try { removeApps(st.products) } catch (e) { notes.push(`the built app was not deleted: ${e.code}`) }
  if (st.lock) try { st.lock.release() } catch {}
  return notes
}

function cleanUpSync(st, sim, env, limits) {
  if (!st) return
  if (st.udid) try { sim.makeSimulator({ env, limits }).shutdownSync(st.udid) } catch {}
  if (st.runDir) try { fs.rmSync(st.runDir, { recursive: true, force: true }) } catch {}
  if (st.products) try { removeApps(st.products) } catch {}
  if (st.lock) try { st.lock.release() } catch {}
}

function earlierPictures(out) {
  try {
    return readRun(out).pictures
  } catch (e) {
    if (e.code === 'no_marker') return []
    throw e
  }
}

// A reused --out: a picture of one of these names from another tool or another commit, or an
// after from a merge this commit is not the first parent of, is refused before any work.
function checkOutput(o, commit, repoDir, env) {
  const earlier = earlierPictures(o.out)
  const names = new Set(o.shots.map(s => `iphone-${s}-before`.toLowerCase()))
  for (const p of earlier)
    if (names.has(p.name.toLowerCase()) && (p.tool !== TOOL || p.commit !== commit))
      throw refuse('name_taken', `name_taken: ${o.out} already holds ${p.name} ${p.tool !== TOOL ? `from ${p.tool}` : 'from another commit'}; use a fresh --out, or remove the folder`)
  for (const p of earlier) {
    if (p.tool !== FETCH_TOOL || !/^iphone-.+-after$/i.test(p.name)) continue
    const merge = p.details?.merge_commit ?? p.commit
    const r = typeof merge === 'string' && SHA.test(merge) ? git(repoDir, ['rev-parse', '--verify', '--quiet', `${merge}^1`], { env }) : null
    const parent = r?.status === 0 ? r.stdout.trim() : null
    if (parent !== commit)
      throw refuse('pair_mismatch', `pair_mismatch: ${o.out} holds ${p.name} from merge ${String(merge).slice(0, 12)}, whose first parent is ${parent ? parent.slice(0, 12) : 'not known here'}, not ${commit.slice(0, 12)}; use the merge's first parent, or a fresh --out`)
  }
}

const isAncestor = (repoDir, a, b, env) => git(repoDir, ['merge-base', '--is-ancestor', a, b], { env }).status === 0

async function take(argv, { cwd, rawEnv, env, sim, github, stderr, limits, started, st }) {
  const o = parseArgs(argv)
  refuseOutsideSettings(rawEnv)
  checkOutputDir(o.out)
  const repoDir = requireRepoRoot(cwd, { env })
  if (o.config) checkConfigPath(o.config, repoDir)
  const config = readPicturesConfig({ repoDir, configFile: o.config })
  if (config.source.from === 'file')
    stderr.write(`${TOOL}: pictures block read from --config ${config.source.path}, not the default branch (for the tools' own checks only)\n`)
  const ip = iphoneSettings(config)
  checkBlockNames(ip)
  const commit = resolveCommit(repoDir, o.commit, { env })
  const branchRef = `refs/remotes/${defaultBranch(repoDir).ref}`
  if (!isAncestor(repoDir, commit, branchRef, env))
    throw refuse('not_on_default_branch', `not_on_default_branch: ${commit.slice(0, 12)} is not on ${branchRef} as this repo knows it; the tool builds only commits on the default branch (fetch origin first)`)
  checkOutput(o, commit, repoDir, env)

  const repo = github.repoFromOrigin(repoDir, { env })
  const home = env.HOME || os.homedir()
  const root = openCache(home)
  const cache = openCache(home, repoKey(repo))
  const deadline = started + limits.totalMs
  const client = sim.makeSimulator({ env, limits, deadline })

  st.lock = takeRunLock(root, { startOf: pid => client.processStart(pid) })
  st.swept = await sweep(root, client)
  const levels = {}
  const check = at => busyCheck(at, { client, github, repo, repoDir, ip, env, limits, deadline, levels })
  await check('start')

  const device = await ensureDevice(client, ip)
  st.udid = device.udid
  st.deviceCreated = device.created
  st.devicesDeleted.push(...device.deleted)

  const t = { at: Date.now() }
  const lap = name => {
    const now = Date.now()
    st.timings[name] = secs(now - t.at)
    t.at = now
  }
  st.step = 'export'
  st.runDir = path.join(cache, RUN_DIR)
  fs.rmSync(st.runDir, { recursive: true, force: true })
  fs.mkdirSync(st.runDir, { mode: 0o700 })
  const src = path.join(st.runDir, 'src')
  try {
    exportCommit({ repoDir, commit, dest: src, env })
  } catch (e) {
    if (e.code === 'export_failed' && realSim.DISK_WORDS.test(e.message)) throw refuse('disk_full', `disk_full: ${e.message}`)
    throw e
  }
  const builtFile = path.join(cache, BUILT)
  const retimed = readBuilt(cache) !== commit
  if (retimed) retimeTree(src)
  const settings = launchSettings(ip, src)
  const project = insideExport(src, ip.project)
  if (!fs.lstatSync(project, { throwIfNoEntry: false })?.isDirectory())
    throw refuse('project_missing', `project_missing: ${ip.project} is not in ${commit.slice(0, 12)}`)
  const pinned = !!fs.lstatSync(realSim.resolvedFileOf(project), { throwIfNoEntry: false })?.isFile()
  lap('export')

  st.step = 'build'
  checkDisk(cache, limits)
  await check('build')
  t.at = Date.now()
  const derivedData = path.join(cache, 'DerivedData')
  const packages = path.join(cache, 'SourcePackages')
  st.products = path.join(derivedData, ...PRODUCTS)
  fs.rmSync(builtFile, { force: true })
  removeApps(st.products)
  try {
    await client.build({ project, scheme: ip.scheme, udid: device.udid, derivedData, packages, pinned })
  } catch (e) {
    if (e.code === 'build_failed') resetCaches(e, { derivedData, packages })
    throw e
  }
  const app = findApp(st.products)
  const bundleId = await client.bundleId(app)
  fs.writeFileSync(builtFile, `${commit}\n`, { mode: 0o600 })
  lap('build')

  st.step = 'boot'
  await check('boot')
  t.at = Date.now()
  await client.shutdown(device.udid)
  try {
    await client.erase(device.udid)
    await client.boot(device.udid)
  } catch (e) {
    // A device that will not erase or boot is deleted in clean-up; the next run makes one.
    if ((e.code === 'device_failed' || e.code === 'boot_failed') && e.extra?.reason !== 'device_gone' && !String(e.extra?.call).startsWith('simctl list'))
      st.deleteDevice = true
    throw e
  }
  lap('boot')
  st.step = 'install'
  await client.install(device.udid, app)
  st.step = 'launch'
  await client.statusBar(device.udid)
  const pid = await client.launch(device.udid, bundleId, ip.launch.arguments, settings)
  lap('install_launch')

  st.step = 'settle'
  await check('screenshot')
  t.at = Date.now()
  const shot = await settle(client, device.udid, path.join(st.runDir, 'captures'), limits)
  await checkAppRunning(client, pid, device.udid)
  lap('screenshot')

  // Recorded before the device is shut down: a hiccup in the shutdown cannot lose it.
  st.step = 'record'
  // The installed type's and runtime's names, even when the block names them by identifier.
  const deviceName = device.label
  const clock = new Date(shot.at).toISOString().replace(/\.\d+Z$/, 'Z')
  const pictures = o.shots.map(s => ({
    name: `iphone-${s}-before`,
    png: shot.png,
    source: 'simulator',
    commit,
    clock,
    device: deviceName,
    details: {
      side: 'before', screenshot: s, from: 'launch', bundle_id: bundleId, scheme: ip.scheme, configuration: realSim.CONFIGURATION,
      status_bar_time: realSim.STATUS_BAR_TIME, clock_from: 'capture_time', device_from: 'pictures_block', packages_pinned: pinned,
      sources_retimed: retimed, captures_taken: shot.captures,
    },
  }))
  let recorded
  try {
    recorded = recordPictures({ dir: o.out, tool: TOOL, pictures })
  } catch (e) {
    if (e.code === 'busy') e.extra = { ...(e.extra ?? {}), reason: 'output_taken', at: 'record' }
    throw e
  }
  return {
    ok: true,
    tool: TOOL,
    config: config.source.from === 'file'
      ? { ...config.source, note: "read from --config, not the default branch: for the tools' own checks only" }
      : config.source,
    repo,
    commit,
    dir: recorded.dir,
    device: deviceName,
    udid: device.udid,
    device_created: device.created,
    devices_deleted: st.devicesDeleted,
    bundle_id: bundleId,
    packages_pinned: pinned,
    sources_retimed: retimed,
    clock,
    captures_taken: shot.captures,
    pressure: levels,
    pictures: o.shots.map(s => {
      const r = recorded.pictures.find(p => p.name.toLowerCase() === `iphone-${s}-before`.toLowerCase())
      return { name: s, picture: r.name, path: r.path, sha256: r.sha256, commit }
    }),
    swept: st.swept,
    timings: st.timings,
  }
}

// Before answering a failed build: packages clones afresh next time, a corrupt module cache
// builds afresh.
function resetCaches(e, { derivedData, packages }) {
  const reset = []
  const extra = e.extra ?? (e.extra = {})
  if (extra.reason === 'packages') {
    fs.rmSync(packages, { recursive: true, force: true })
    reset.push('SourcePackages')
  }
  if (extra.stale_modules) {
    fs.rmSync(derivedData, { recursive: true, force: true })
    reset.push('DerivedData')
  }
  delete extra.stale_modules
  if (reset.length) extra.cache_reset = reset
}

// ---------- entry ----------

const isMain = process.argv[1] && pathToFileURL(fs.realpathSync(process.argv[1])).href === pathToFileURL(fileURLToPath(import.meta.url)).href
if (isMain) {
  // Library calls read process.env: clean it before anything runs. The raw environment is
  // kept for the SIMCTL_CHILD_ refusal.
  const rawEnv = { ...process.env }
  const clean = entryEnv(rawEnv)
  for (const k of Object.keys(process.env)) if (!(k in clean)) delete process.env[k]
  Object.assign(process.env, clean)
  const processStart = Date.now()
  for (const sig of ['SIGINT', 'SIGTERM', 'SIGHUP']) {
    process.on(sig, () => {
      if (signalled) return
      signalled = true
      realSim.killAllChildren()
      realGithub.killAllGh()
      const st = live.state
      cleanUpSync(st, realSim, clean, DEFAULT_LIMITS)
      if (!printed)
        process.stdout.write(`${JSON.stringify({ ok: false, code: 'interrupted', message: `interrupted: stopped by ${sig}`, retryable: true, seconds: secs(Date.now() - processStart), timings: st?.timings ?? {}, step: st?.step ?? 'start' }, null, 2)}\n`)
      process.exit(128 + os.constants.signals[sig])
    })
  }
  const { exitCode } = await run(process.argv.slice(2), { env: rawEnv })
  process.exitCode = exitCode
}
