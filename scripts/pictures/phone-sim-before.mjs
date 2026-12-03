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
// launch settings, fixes the status bar, takes one screenshot once the screen has settled,
// shuts the simulator down, and records the screenshot once per --shot as
// `iphone-<name>-before` (source simulator) through lib/manifest.mjs. One build and one
// screenshot serve every --shot. A name follows the fetch tool's grammar (letters, digits,
// dot, dash, underscore, 186 at most, no .png or CI suffix).
//
// OUTPUT. One JSON object, exit 0 or 1; 128 plus the signal's number when stopped by a signal.
//   { ok: true, tool, config, repo, commit, dir, device, udid, device_created, bundle_id,
//     packages_pinned, clock, shots_taken, pictures: [{ shot, picture, path, sha256 }],
//     swept, timings: { export, build, boot, install_launch, screenshot }, seconds }
//   { ok: false, code, message, retryable, seconds, reason?, at?, call?, timings?, ... }
// busy reasons (at: start, build, boot or screenshot): ci_run, ci_unknown, runner_job,
// xcodebuild, memory_pressure, pressure_unknown, processes_unknown, another_run.
// build_failed reasons: compile, packages. timeout reasons: step, overall.
// Retryable codes (retryable: true; try again later): busy, timeout, interrupted, disk_full,
// boot_failed, device_failed, install_failed, screenshot_failed, not_settled, and
// build_failed with reason packages. Every other code is permanent for that call.
//
// WHAT IT TRUSTS. The pictured commit's code is built and its build steps run as the user,
// with the user's files and network in reach: package resolution clones the app's declared
// packages from the network on a cold cache, and package plugins and build scripts run.
// There is no sandbox. Use it only for commits as trusted as the owner's own code: so the
// commit must be on the default branch as the repo knows it (no fetch). The tool also
// trusts the parent environment (the cleaning below stops accidents and keeps keys out of
// the build), GitHub's answer about runs in progress, and `ps` and `sysctl`.
//
// What each guard does, and does not do:
//   - The commit: refused (not_on_default_branch) unless it is an ancestor of origin's
//     default branch in the local repo. The pictures block is read from that branch
//     (lib/config.mjs), never from the pictured commit; --config may not be a symlink and,
//     per the library, may not sit in a git work tree.
//   - The device: one simulator named pulse-pictures, found by that exact name. No flag can
//     name a device (--device, --udid, --simulator, --destination, ... are refused with
//     device_refused before anything else). The block's runtime and device type must be
//     installed and available (runtime_missing, device_type_missing; nothing is downloaded or
//     substituted). A missing device is created; one with another device type or runtime, or
//     unavailable, is deleted and created again; when more than one device carries the name,
//     every one is deleted and one is created. Each run shuts it down, erases it, boots it and
//     installs, so no sign-in or earlier data can be on it. lib/simulator.mjs refuses any
//     change to a device whose listed name is not pulse-pictures. It does not stop another
//     program from using the device by its name meanwhile.
//   - Launch settings: arguments and environment come only from the block. The command has no
//     flag that adds one (--env, --launch-arg, ... are refused with launch_refused), and a
//     parent environment holding any SIMCTL_CHILD_* name (which simctl would pass to the app)
//     is refused outright. Block names starting DYLD_ or SIMCTL_ are refused. A
//     { fixture_body, encoding } value is built here from that file in the exported commit's
//     fixtures folder: the folder must be a plain path with no symlink on the way, the file a
//     regular file there (lib/fixtures.mjs), base64 or json as the block says.
//   - The build: always Debug, ad-hoc signed (CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-);
//     --configuration and --release are refused (release_refused), and the block has no key
//     for it. When the commit holds the project's Package.resolved the build passes
//     -onlyUsePackageVersionsFromResolvedFile, so package versions cannot drift from it;
//     without one it resolves freely and says packages_pinned: false. xcodebuild gets an
//     allow-listed environment (lib/simulator.mjs): HOME stays, so the user's git and Xcode
//     settings (and any git credential helper) apply to package clones.
//   - The app: after the build, exactly one .app folder must sit in the products folder
//     (every .app there is deleted before the build), else app_missing or app_ambiguous. Its
//     bundle id comes from its Info.plist and must be plain reverse-DNS.
//   - The picture: the status bar is overridden (9:41, full battery and signal) before the
//     screenshot. Screenshots are taken until two in a row have the same pixels after the
//     library's cleaner, at most 15; else not_settled. A screenshot over the library's size
//     limit is refused. The manifest's clock is the moment of the screenshot (clock_from:
//     capture_time): the app's own clock is whatever its stub settings pin.
//   - The shared Mac: busy at the start, right before the build, right before the boot and
//     right before the screenshot, when the Mac's memory pressure level is not 1 (normal) or
//     cannot be read, when any process named Runner.Worker (a CI runner's job) or xcodebuild
//     that this run did not start is running, or when GitHub lists a run of the block's
//     iPhone workflow holding or waiting for a runner (or cannot say). Runner.Listener (an
//     idle runner) is not busy. On busy it stops, shuts the device down, deletes its work and
//     answers busy. There is no flag to skip a check. Each check costs five GitHub calls.
//   - One run at a time: a lock file in the cache folder (pid and start time), stale when its
//     pid is gone or it is older than the overall limit plus an hour. A second run answers
//     busy (another_run).
//   - The cache: derived data and cloned packages live in ~/Library/Caches/phone-sim-before/
//     <owner>__<name>/, kept between runs so only the first build is cold. Refused
//     (cache_refused) unless ~/Library/Caches is a real folder at that place, nothing below it
//     on the way is a symlink, and no part of it is in a git work tree or under cloud storage.
//     The export sits at a fixed path in it (run/src), so the build stays warm; it and the
//     screenshots exist only during a run.
//   - Clean-up: pass or fail, the device is shut down, the export and screenshots are
//     deleted, every .app in the products folder is deleted, and the lock is released; on
//     SIGINT, SIGTERM or SIGHUP too, after the children's groups are killed. At start, under
//     the lock, it sweeps what a dead run left: its work folder, its .app, a booted
//     pulse-pictures device, and an xcodebuild building into this cache folder (killed with
//     its group). No other process is touched.
//   - Time: every child stops at its own timeout and at the overall limit (45 minutes). The
//     git calls and the export are not bounded by it.
//
// Error codes: bad_arg, bad_name, device_refused, launch_refused, release_refused,
// config_symlink, not_on_default_branch, name_taken, busy, cache_refused, runtime_missing,
// device_type_missing, project_missing, app_missing, app_ambiguous, not_settled, disk_full,
// io_error, interrupted; those of lib/simulator.mjs (device_failed, boot_failed,
// install_failed, launch_failed, screenshot_failed, build_failed, bad_bundle_id,
// app_unreadable, no_xcode, timeout), lib/github.mjs (not_github), lib/config.mjs,
// lib/export.mjs (bad_commit, export_failed, not_repo_root, symlink_refused),
// lib/fixtures.mjs (fixture_missing, bad_fixture), lib/png.mjs, lib/scratch.mjs and
// lib/manifest.mjs.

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
const CACHE_NAME = 'phone-sim-before'
// totalMs: the whole run. settleFirstMs: the wait after launch before the first screenshot.
// shotIntervalMs: between screenshots. maxShots: screenshots before not_settled. ghMs: one
// GitHub call of the busy check.
const DEFAULT_LIMITS = Object.freeze({
  ...realSim.DEFAULT_LIMITS, ghMs: 30_000, totalMs: 45 * 60_000, settleFirstMs: 2000, shotIntervalMs: 1000, maxShots: 15,
})
// D8: three pairs at most per item per platform.
const MAX_SHOTS = 3
const STALE_SLACK_MS = 60 * 60_000
const LOCK = 'run.lock'
const TAKEOVER = 'run.lock-takeover'
const RUN_DIR = 'run'
const STATUS_BAR_TIME = '9:41'

const DEVICE_FLAGS = new Set(['device', 'udid', 'simulator', 'sim', 'destination', 'device-name', 'device-id', 'device-type', 'runtime', 'booted'])
const LAUNCH_FLAGS = new Set(['env', 'environment', 'setenv', 'launch-env', 'launch-environment', 'launch-arg', 'launch-args', 'launch-argument', 'arg', 'args', 'argument', 'arguments', 'fixture', 'fixture-body', 'stub'])
const RELEASE_FLAGS = new Set(['configuration', 'release', 'build-configuration', 'archive'])
const VALUE_FLAGS = new Set(['commit', 'shot', 'out', 'config'])
const SHOT = /^[A-Za-z0-9][A-Za-z0-9._-]{0,185}$/
const TRAILING_PNG = /(?:\.png)+$/i
const UUID_SUFFIX = /_\d+_[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/
const REFUSED_ENV = /^(?:DYLD_|SIMCTL_)/
const RETRYABLE = new Set(['busy', 'timeout', 'interrupted', 'disk_full', 'boot_failed', 'device_failed', 'install_failed', 'screenshot_failed', 'not_settled'])
const AT_WORDS = { start: 'at the start', build: 'before the build', boot: 'before the boot', screenshot: 'before the screenshot' }

const refuse = (code, message, extra) => Object.assign(new Error(message), { code, ...(extra ? { extra } : {}) })
const sleep = ms => new Promise(r => setTimeout(r, ms))
const secs = ms => Math.round(ms / 100) / 10
export const isRetryable = (code, reason) => RETRYABLE.has(code) || (code === 'build_failed' && reason === 'packages')

// ---------- arguments ----------

const reduce = s => s.replace(TRAILING_PNG, '').replace(UUID_SUFFIX, '').replace(TRAILING_PNG, '')

export function parseArgs(argv) {
  // Anything that could name a device, add a launch setting or ask for another build is
  // refused first, whatever else is passed.
  const flags = argv.map(a => /^--?([A-Za-z-]+)(?:=|$)/.exec(a)?.[1]?.toLowerCase()).filter(Boolean)
  for (const [set, code, why] of [
    [DEVICE_FLAGS, 'device_refused', 'the tool uses only its own simulator, pulse-pictures; no flag can name a device'],
    [LAUNCH_FLAGS, 'launch_refused', 'launch arguments and environment come only from the pictures block'],
    [RELEASE_FLAGS, 'release_refused', 'the tool builds Debug only; there is no other configuration'],
  ]) {
    const hit = flags.find(f => set.has(f))
    if (hit) throw refuse(code, `${code}: --${hit}: ${why}`)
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
      throw refuse('bad_name', `bad_name: --shot "${s.slice(0, 200)}" is not a screenshot name: letters, digits, dot, dash, underscore, 186 at most, without .png or CI's _<n>_<UUID> suffix`)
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
    if (REFUSED_ENV.test(name)) throw refuse('launch_refused', `launch_refused: the block's launch setting ${name} starts with DYLD_ or SIMCTL_; the tool does not pass such settings`, { reason: 'refused_name' })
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
// Library/Mobile Documents part, no level below it is a symlink or not a folder, and it is
// in no git work tree. Returns its real path.
export function openCache(home, sub) {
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
    let st
    try {
      st = fs.lstatSync(at)
    } catch (e) {
      if (e.code !== 'ENOENT') throw e
      fs.mkdirSync(at, { mode: 0o700 })
      st = fs.lstatSync(at)
    }
    if (st.isSymbolicLink()) throw bad(`${at} is a symlink`)
    if (!st.isDirectory()) throw bad(`${at} is not a folder`)
    if (process.getuid && st.uid !== process.getuid()) throw bad(`${at} belongs to another user`)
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
    return { text, mtimeMs: st.mtimeMs, pid: j?.pid, started: j?.started }
  } catch (e) {
    if (e.code === 'ENOENT') return null
    throw e
  }
}

function lockStale(held, staleMs) {
  if (!held) return false
  if (!Number.isInteger(held.pid) || held.pid <= 0) return Date.now() - held.mtimeMs > 60_000
  if (!pidAlive(held.pid)) return true
  const started = Date.parse(held.started)
  return !(Date.now() - (Number.isNaN(started) ? held.mtimeMs : started) <= staleMs)
}

// Takes the run lock in the cache root, or answers busy (another_run).
export function takeRunLock(root, staleMs) {
  const file = path.join(root, LOCK)
  const token = crypto.randomBytes(8).toString('hex')
  const text = JSON.stringify({ pid: process.pid, started: new Date().toISOString(), token })
  for (let attempt = 0; attempt < 3; attempt++) {
    try {
      fs.writeFileSync(file, text, { flag: 'wx', mode: 0o600 })
      const held = () => readLock(file)?.text === text
      return { held, release: () => { if (held()) fs.rmSync(file, { force: true }) } }
    } catch (e) {
      if (e.code !== 'EEXIST') throw e
    }
    const held = readLock(file)
    if (held && !lockStale(held, staleMs))
      throw refuse('busy', `busy: another run (pid ${held.pid}) holds the simulator and the cache; try again later`, { reason: 'another_run', at: 'start' })
    // One taker at a time removes a stale lock.
    const guard = path.join(root, TAKEOVER)
    try {
      fs.writeFileSync(guard, `${process.pid}\n`, { flag: 'wx', mode: 0o600 })
    } catch (e) {
      if (e.code !== 'EEXIST') throw e
      const st = fs.lstatSync(guard, { throwIfNoEntry: false })
      if (st && Date.now() - st.mtimeMs > 5000) fs.rmSync(guard, { force: true })
      continue
    }
    try {
      const again = readLock(file)
      if (again && again.text === held?.text && lockStale(again, staleMs)) fs.rmSync(file, { force: true })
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
export function findApp(products) {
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
export function launchSettings(ip, src) {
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

function readShot(file) {
  const st = fs.lstatSync(file, { throwIfNoEntry: false })
  if (!st?.isFile()) throw refuse('screenshot_failed', 'screenshot_failed: simctl wrote no screenshot file')
  if (st.size > MAX_BYTES) throw refuse('file_too_large', `file_too_large: the screenshot is ${st.size} bytes; ${MAX_BYTES} at most`)
  return fs.readFileSync(file)
}

// Screenshots until two in a row have the same pixels after the cleaner.
async function settle(client, udid, dir, limits) {
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 })
  await sleep(limits.settleFirstMs)
  let prev = null
  for (let n = 1; n <= limits.maxShots; n++) {
    const file = path.join(dir, `shot-${n}.png`)
    await client.screenshot(udid, file)
    const png = readShot(file)
    fs.rmSync(file, { force: true })
    const clean = cleanPng(png)
    if (prev && prev.pixelsSha256 === clean.pixelsSha256) return { png, shots: n, at: Date.now() }
    prev = clean
    if (n < limits.maxShots) await sleep(limits.shotIntervalMs)
  }
  throw refuse('not_settled', `not_settled: ${limits.maxShots} screenshots and no two in a row the same; the screen kept changing`, { shots: limits.maxShots })
}

// The tool's device for the block's device type and runtime, made when missing. Shut down.
async function ensureDevice(client, ip) {
  const rt = (await client.listRuntimes()).find(r => r.identifier === ip.runtime || r.name === ip.runtime)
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
    return { udid: mine[0].udid, created: false, deleted: [] }
  }
  const deleted = []
  for (const d of mine) {
    try {
      await client.shutdown(d.udid)
    } catch {}
    await client.deleteDevice(d.udid)
    deleted.push(d.udid)
  }
  return { udid: await client.create(ty.identifier, rt.identifier), created: true, deleted }
}

// ---------- the shared Mac ----------

const base = p => path.basename(p.name)

async function busyCheck(at, { client, github, repoDir, ip, env, limits, deadline }) {
  const busy = (reason, words, more = {}) => refuse('busy', `busy: ${words} (checked ${AT_WORDS[at]}); try again later`, { reason, at, ...more })
  let level
  try {
    level = await client.pressure()
  } catch (e) {
    throw busy('pressure_unknown', `the Mac's memory pressure could not be read (${e.code})`)
  }
  if (level !== 1) throw busy('memory_pressure', `the Mac reports memory pressure level ${level} (1 is normal)`, { level })
  let procs
  try {
    procs = await client.processes()
  } catch (e) {
    throw busy('processes_unknown', `the process list could not be read (${e.code})`)
  }
  const others = procs.filter(p => p.pid !== process.pid)
  const jobs = others.filter(p => base(p) === 'Runner.Worker')
  if (jobs.length) throw busy('runner_job', `a CI runner is running a job (Runner.Worker, pid ${jobs.map(p => p.pid).join(', ')})`, { pids: jobs.map(p => p.pid) })
  const builds = others.filter(p => base(p) === 'xcodebuild')
  if (builds.length) throw busy('xcodebuild', `an xcodebuild this run did not start is running (pid ${builds.map(p => p.pid).join(', ')})`, { pids: builds.map(p => p.pid) })
  let ci
  try {
    ci = await github.iphoneRunsInProgress({ repoDir, workflow: ip.workflow, env, limits: { ghMs: limits.ghMs, termGraceMs: limits.termGraceMs }, deadline })
  } catch (e) {
    throw busy('ci_unknown', `GitHub could not say whether an iPhone CI run is in progress (${e.code})`)
  }
  if (ci?.in_progress === true) throw busy('ci_run', `an iPhone CI run is holding or waiting for a runner (run ${ci.runs.map(r => r.id).join(', ')})`, { runs: ci.runs.map(r => r.id) })
  if (ci?.in_progress !== false) throw busy('ci_unknown', 'GitHub gave no answer about iPhone CI runs')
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
    if (p.pid === process.pid || base(p) !== 'xcodebuild' || !p.command.includes(marker)) continue
    try {
      if (p.pgid === p.pid && p.pgid > 1 && p.pgid !== ownGroup) process.kill(-p.pgid, 'SIGKILL')
      else process.kill(p.pid, 'SIGKILL')
    } catch {}
    swept.builds.push(p.pid)
  }
  for (let i = 0; i < 80 && swept.builds.some(pidAlive); i++) await sleep(25)
  for (const d of (await client.listDevices()).filter(d => d.name === realSim.DEVICE_NAME && d.state !== 'Shutdown')) {
    if (await client.shutdown(d.udid)) swept.devices.push(d.udid)
  }
  return swept
}

// ---------- the command ----------

let signalled = false
let printed = false
// What a signal handler must clean up: { client, udid, runDir, products, lock }.
const live = { state: null }

export async function run(argv, { cwd = process.cwd(), env = process.env, sim = realSim, github = realGithub, stdout = process.stdout, stderr = process.stderr, limits = {} } = {}) {
  const started = Date.now()
  const L = { ...DEFAULT_LIMITS, ...limits }
  const st = { timings: {} }
  live.state = st
  let result
  try {
    result = await take(argv, { cwd, rawEnv: env, env: entryEnv(env), sim, github, stderr, limits: L, started, st })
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
    const extra = e.extra ?? {}
    result = { ok: false, code, message, ...extra, retryable: isRetryable(code, extra.reason), timings: st.timings }
    stderr.write(`${TOOL}: ${result.message}\n`)
  } finally {
    const notes = await cleanUp(st, { env: entryEnv(env), limits: L, sim })
    if (notes.length) (result ??= {}).cleanup = notes
    live.state = null
  }
  result.seconds = secs(Date.now() - started)
  if (!signalled) {
    stdout.write(`${JSON.stringify(result, null, 2)}\n`)
    printed = true
  }
  return { exitCode: result.ok ? 0 : 1, result }
}

// The parent environment as every child starts from it: PATH cut to absolute entries, every
// GIT_* name dropped (lib/github.mjs cleanEnv), and every DYLD_* name dropped too, so a
// library a shell injects reaches neither git nor Xcode.
export function entryEnv(env) {
  const out = realGithub.cleanEnv(env)
  for (const k of Object.keys(out)) if (k.startsWith('DYLD_')) delete out[k]
  return out
}

// Pass or fail: the device shut down, the work and the app deleted, the lock released.
async function cleanUp(st, { env, limits, sim }) {
  const notes = []
  if (st.udid) {
    try {
      // A client of its own, with no overall deadline: clean-up runs even after it.
      await sim.makeSimulator({ env, limits }).shutdown(st.udid)
    } catch (e) {
      notes.push(`the device was not shut down: ${e.code}`)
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
  const branch = defaultBranch(repoDir)
  if (!isAncestor(repoDir, commit, branch.ref, env))
    throw refuse('not_on_default_branch', `not_on_default_branch: ${commit.slice(0, 12)} is not on ${branch.ref} as this repo knows it; the tool builds only commits on the default branch`)

  // A reused --out: a picture of one of these names from another tool or another commit is
  // refused before anything is built.
  const names = new Set(o.shots.map(s => `iphone-${s}-before`.toLowerCase()))
  for (const p of earlierPictures(o.out))
    if (names.has(p.name.toLowerCase()) && (p.tool !== TOOL || p.commit !== commit))
      throw refuse('name_taken', `name_taken: ${o.out} already holds ${p.name} ${p.tool !== TOOL ? `from ${p.tool}` : 'from another commit'}; use a fresh --out, or remove the folder`)

  const repo = github.repoFromOrigin(repoDir, { env })
  const home = env.HOME || os.homedir()
  const root = openCache(home)
  const cache = openCache(home, repoKey(repo))
  const deadline = started + limits.totalMs
  const client = sim.makeSimulator({ env, limits, deadline })

  st.lock = takeRunLock(root, limits.totalMs + STALE_SLACK_MS)
  const swept = await sweep(root, client)
  const check = at => busyCheck(at, { client, github, repoDir, ip, env, limits, deadline })
  await check('start')

  const device = await ensureDevice(client, ip)
  st.udid = device.udid

  const t = { at: Date.now() }
  const lap = name => {
    const now = Date.now()
    st.timings[name] = secs(now - t.at)
    t.at = now
  }
  st.runDir = path.join(cache, RUN_DIR)
  fs.rmSync(st.runDir, { recursive: true, force: true })
  fs.mkdirSync(st.runDir, { mode: 0o700 })
  const src = path.join(st.runDir, 'src')
  exportCommit({ repoDir, commit, dest: src, env })
  const settings = launchSettings(ip, src)
  const project = insideExport(src, ip.project)
  if (!fs.lstatSync(project, { throwIfNoEntry: false })?.isDirectory())
    throw refuse('project_missing', `project_missing: ${ip.project} is not in ${commit.slice(0, 12)}`)
  const resolved = insideExport(src, path.relative(src, realSim.resolvedFileOf(project)))
  const pinned = !!fs.lstatSync(resolved, { throwIfNoEntry: false })?.isFile()
  lap('export')

  await check('build')
  t.at = Date.now()
  const derivedData = path.join(cache, 'DerivedData')
  st.products = path.join(derivedData, ...PRODUCTS)
  removeApps(st.products)
  await client.build({ project, scheme: ip.scheme, udid: device.udid, derivedData, packages: path.join(cache, 'SourcePackages'), pinned })
  const app = findApp(st.products)
  const bundleId = await client.bundleId(app)
  if (!realSim.BUNDLE_ID.test(bundleId)) throw refuse('bad_bundle_id', 'bad_bundle_id: the app\'s bundle id is not plain reverse-DNS')
  lap('build')

  await check('boot')
  t.at = Date.now()
  await client.shutdown(device.udid)
  await client.erase(device.udid)
  await client.boot(device.udid)
  lap('boot')
  await client.install(device.udid, app)
  await client.statusBar(device.udid)
  await client.launch(device.udid, bundleId, ip.launch.arguments, settings)
  lap('install_launch')

  await check('screenshot')
  t.at = Date.now()
  const shot = await settle(client, device.udid, path.join(st.runDir, 'shots'), limits)
  lap('screenshot')
  await client.shutdown(device.udid)

  const deviceName = `${ip.device_type}, ${ip.runtime}`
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
      status_bar_time: STATUS_BAR_TIME, clock_from: 'capture_time', device_from: 'pictures_block', packages_pinned: pinned, shots_taken: shot.shots,
    },
  }))
  const recorded = recordPictures({ dir: o.out, tool: TOOL, pictures })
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
    ...(device.deleted.length ? { devices_deleted: device.deleted } : {}),
    bundle_id: bundleId,
    packages_pinned: pinned,
    clock,
    shots_taken: shot.shots,
    pictures: o.shots.map(s => {
      const r = recorded.pictures.find(p => p.name.toLowerCase() === `iphone-${s}-before`.toLowerCase())
      return { shot: s, picture: r.name, path: r.path, sha256: r.sha256 }
    }),
    swept,
    timings: st.timings,
  }
}

// ---------- entry ----------

const isMain = process.argv[1] && pathToFileURL(fs.realpathSync(process.argv[1])).href === pathToFileURL(fileURLToPath(import.meta.url)).href
if (isMain) {
  // Library calls read process.env: clean it before anything runs. The raw environment is
  // kept for the SIMCTL_CHILD_ refusal.
  const rawEnv = { ...process.env }
  for (const k of Object.keys(process.env)) if (k.startsWith('GIT_') || k.startsWith('DYLD_')) delete process.env[k]
  process.env.PATH = realGithub.absolutePath(process.env.PATH)
  const processStart = Date.now()
  for (const sig of ['SIGINT', 'SIGTERM', 'SIGHUP']) {
    process.on(sig, () => {
      if (signalled) return
      signalled = true
      realSim.killAllChildren()
      realGithub.killAllGh()
      cleanUpSync(live.state, realSim, entryEnv(rawEnv), DEFAULT_LIMITS)
      if (!printed)
        process.stdout.write(`${JSON.stringify({ ok: false, code: 'interrupted', message: `interrupted: stopped by ${sig}`, retryable: true, seconds: secs(Date.now() - processStart) }, null, 2)}\n`)
      process.exit(128 + os.constants.signals[sig])
    })
  }
  const { exitCode } = await run(process.argv.slice(2), { env: rawEnv })
  process.exitCode = exitCode
}
