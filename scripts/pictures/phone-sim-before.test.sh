#!/usr/bin/env bash
# Tests for the iPhone before from a fresh simulator (scripts/pictures/phone-sim-before.mjs)
# and its simulator layer (scripts/pictures/lib/simulator.mjs).
#
# Hermetic: no Xcode, no simulator, no gh, no network. Each case uses a throwaway git repo of
# a made-up product whose origin points at a made-up github.com repo, and a made-up HOME with
# its own ~/Library/Caches. Most cases replace lib/simulator.mjs's client with a stub that
# keeps made-up devices, builds a made-up app and serves made-up captures, and replace the
# GitHub calls with a stub. Others run the real lib/simulator.mjs against fake `xcrun`,
# `xcodebuild`, `plutil`, `ps`, `sysctl` and `gh` executables (first on PATH, as strict as the
# real tools: an unknown subcommand or argument fails) to check argument lists, the
# environment each child gets, the device guard, timeouts, group kills and signals. This repo
# is public: every name, id and value here is made up.
set -euo pipefail
export HERE="$(cd "$(dirname "$0")" && pwd)"
node --input-type=module <<'NODE'
import assert from 'node:assert/strict'
import crypto from 'node:crypto'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import zlib from 'node:zlib'
import { spawn, spawnSync } from 'node:child_process'
import { pathToFileURL } from 'node:url'

const HERE = process.env.HERE
const load = rel => import(pathToFileURL(path.join(HERE, rel)).href)

const T = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'psb-')))
const started = new Set()
process.on('exit', () => {
  for (const pid of started) {
    try { process.kill(-pid, 'SIGKILL') } catch {}
    try { process.kill(pid, 'SIGKILL') } catch {}
  }
  fs.rmSync(T, { recursive: true, force: true })
})
const mk = (...p) => { const d = path.join(T, ...p); fs.mkdirSync(d, { recursive: true }); return d }
const TMP = mk('tmp')
const HOME = mk('home')
mk('home', 'Library', 'Caches')
process.env.TMPDIR = TMP
process.env.HOME = HOME

const tool = await load('phone-sim-before.mjs')
const { run, parseArgs, openCache, takeRunLock, isRetryable } = tool
const simMod = await load('lib/simulator.mjs')
const github = await load('lib/github.mjs')
const { readRun, recordPictures } = await load('lib/manifest.mjs')
const { scratchDir, removeScratchDir } = await load('lib/scratch.mjs')
const { MAX_BYTES, cleanPng } = await load('lib/png.mjs')
const { inWorkTree } = await load('lib/export.mjs')
const { DEVICE_NAME } = simMod

const ROOT = path.join(HOME, 'Library', 'Caches', 'phone-sim-before')
const CACHE = path.join(ROOT, 'example-owner__demo-app')
const PRODUCTS = path.join(CACHE, 'DerivedData', 'Build', 'Products', 'Debug-iphonesimulator')
const LOCKFILE = path.join(ROOT, 'run.lock')

// What a run may never leave behind, pass or fail: the lock, the work folder, a built app.
function leftovers(root = ROOT) {
  const left = []
  if (!fs.existsSync(root)) return left
  if (fs.existsSync(path.join(root, 'run.lock'))) left.push('run.lock')
  for (const n of fs.readdirSync(root)) {
    const d = path.join(root, n)
    if (!fs.lstatSync(d).isDirectory()) continue
    if (fs.existsSync(path.join(d, 'run'))) left.push(`${n}/run`)
    const p = path.join(d, 'DerivedData', 'Build', 'Products', 'Debug-iphonesimulator')
    if (fs.existsSync(p)) for (const a of fs.readdirSync(p)) if (a.endsWith('.app')) left.push(a)
  }
  return left
}
const readMaybe = f => { try { return fs.readFileSync(f, 'utf8') } catch { return null } }

let failures = 0
let passed = 0
async function test(name, fn) {
  const t0 = Date.now()
  try {
    await fn()
    assert.deepEqual(leftovers(), [], 'the case left work behind')
    passed++
    console.log(`ok - ${name}${process.env.PSB_TIMES ? ` (${Date.now() - t0} ms)` : ''}`)
  } catch (e) {
    failures++
    console.log(`not ok - ${name}\n  ${(e.stack || String(e)).split('\n').slice(0, 8).join('\n  ')}`)
  }
  // Each case starts clean.
  fs.rmSync(LOCKFILE, { force: true })
  for (const l of leftovers()) if (l.endsWith('/run')) fs.rmSync(path.join(ROOT, l), { recursive: true, force: true })
  fs.rmSync(PRODUCTS, { recursive: true, force: true })
}
const throwsCode = (fn, code, msg) => assert.throws(fn, e => {
  assert.equal(e.code, code, `wanted ${code}, got ${e.code}: ${e.message}`)
  if (msg) assert.match(e.message, msg)
  return true
})
const rejectsCode = (p, code, msg) => assert.rejects(p, e => {
  assert.equal(e.code, code, `wanted ${code}, got ${e.code}: ${e.message}`)
  if (msg) assert.match(e.message, msg)
  return true
})
const sleep = ms => new Promise(r => setTimeout(r, ms))
const alive = pid => { try { process.kill(pid, 0); return true } catch { return false } }
const waitDead = async (pid, ms = 4000) => { for (let t = 0; t < ms && alive(pid); t += 25) await sleep(25); return !alive(pid) }
const deadPid = Number(spawnSync(process.execPath, ['-e', 'process.stdout.write(String(process.pid))'], { encoding: 'utf8' }).stdout)
const err = (code, extra) => Object.assign(new Error(`${code}: made-up`), { code, ...(extra ? { extra } : {}) })

// ---------- a made-up product in a throwaway git repo ----------

const SLUG = 'example-owner/demo-app'
const ORIGIN = `https://github.com/${SLUG}.git`
const WORKFLOW = '.github/workflows/phone.yml'
const JOB = 'phone tests'
const PROJECT = 'ios/DemoApp.xcodeproj'
const FIXDIR = 'api/fixtures'
const RT_ID = 'com.apple.CoreSimulator.SimRuntime.iOS-99-1'
const OTHER_RT = 'com.apple.CoreSimulator.SimRuntime.iOS-98-0'
const TY_ID = 'com.apple.CoreSimulator.SimDeviceType.iPhone-99'
const OTHER_TY = 'com.apple.CoreSimulator.SimDeviceType.iPhone-98'
const BUNDLE = 'com.example.demoapp'
const ARGS = ['--stub-day', '-demo.skipWelcome', 'YES']
const iphone = (over = {}) => ({
  workflow: WORKFLOW,
  artifact_pattern: 'demo-shots-*',
  job: JOB,
  scheme: 'DemoApp',
  project: PROJECT,
  device_type: 'iPhone 99',
  runtime: 'iOS 99.1',
  fixtures_dir: FIXDIR,
  launch: {
    arguments: ARGS,
    environment: {
      APP_STUB_CLOCK: '1900000000',
      APP_STUB_AGENDA: { fixture_body: 'agenda.get.json', encoding: 'base64' },
      APP_STUB_NOTES: { fixture_body: 'notes.get.json', encoding: 'json' },
    },
  },
  ...over,
})
let cfgCount = 0
const cfgFile = over => { const f = path.join(mk('cfg'), `pictures-${++cfgCount}.json`); fs.writeFileSync(f, JSON.stringify({ pictures: { iphone: iphone(over) } })); return f }
const CFG = cfgFile()

const git = (cwd, args, env = {}) => {
  const r = spawnSync('git', ['-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', '-c', 'commit.gpgsign=false', ...args], { cwd, encoding: 'utf8', env: { ...process.env, ...env } })
  if (r.status !== 0) throw new Error(`git ${args.join(' ')}: ${r.stderr}`)
  return r.stdout.trim()
}

const fixture = (route, body) => JSON.stringify({ request: `GET ${route}`, status: 200, body })
const agenda = day => ({ day, items: [{ title: `made-up item ${day}`, note: 'line one\nline two' }] })
const NOTES = { notes: ['made-up note'] }
// The default branch's block launches with other arguments than the one c0 carries.
const BRANCH_ARGS = ['--from-default-branch']
const RESOLVED = 'ios/DemoApp.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved'
// One commit's tree: path -> text, or { link } for a symlink.
const treeAt = (day, more = {}) => ({
  'ios/DemoApp.xcodeproj/project.pbxproj': `// made-up project ${day}\n`,
  'ios/DemoApp/App.swift': '// made-up source\n',
  [`${FIXDIR}/agenda.get.json`]: fixture('/api/agenda', agenda(day)),
  [`${FIXDIR}/notes.get.json`]: fixture('/api/notes', NOTES),
  '.env.local': 'DEMO_SECRET=made-up\n',
  ...more,
})
function writeTree(dir, files) {
  for (const n of fs.readdirSync(dir)) if (n !== '.git') fs.rmSync(path.join(dir, n), { recursive: true, force: true })
  for (const [rel, v] of Object.entries(files)) {
    if (v === null) continue
    const p = path.join(dir, rel)
    fs.mkdirSync(path.dirname(p), { recursive: true })
    if (typeof v === 'string') fs.writeFileSync(p, v)
    else fs.symlinkSync(v.link, p)
  }
}
// main: c0 (normal, its own block naming other launch arguments), c1 (the agenda fixture is
// a symlink inside the export), c2 (the fixtures folder is a symlink), c3 (no agenda
// fixture), c4 (normal, Package.resolved, the default branch's block), c5 and c6 (the same
// commit time, App.swift changed), then m, a merge of feature (f1) into c6. s1 off c4 is not
// on main.
const SAME_TIME = '2020-01-02T03:04:05Z'
const SAME_SECS = Date.parse(SAME_TIME) / 1000
function makeRepo() {
  const dir = mk('repo')
  git(dir, ['init', '-q', '-b', 'main'])
  git(dir, ['remote', 'add', 'origin', ORIGIN])
  const commit = (n, files, env = {}) => {
    writeTree(dir, files)
    git(dir, ['add', '-A'])
    git(dir, ['commit', '-q', '-m', n], env)
    return git(dir, ['rev-parse', 'HEAD'])
  }
  const evil = { iphone: iphone({ launch: { arguments: ['--evil'], environment: { APP_STUB_EVIL: 'yes' } } }) }
  const good = { iphone: iphone({ launch: { arguments: BRANCH_ARGS, environment: { APP_STUB_AGENDA: { fixture_body: 'agenda.get.json', encoding: 'json' } } } }) }
  const tip = (day, more = {}) => treeAt(day, { [RESOLVED]: '{"pins":[],"version":2}\n', '.linear-project.json': JSON.stringify({ pictures: good }), ...more })
  const c = []
  c.push(commit('c0', treeAt('c0', { '.linear-project.json': JSON.stringify({ pictures: evil }) })))
  c.push(commit('c1', treeAt('c1', { 'api/other/agenda.json': fixture('/api/agenda', agenda('other')), [`${FIXDIR}/agenda.get.json`]: { link: '../other/agenda.json' } })))
  const moved = Object.fromEntries(Object.entries(treeAt('c2')).map(([k, v]) => [k.replace(`${FIXDIR}/`, 'api/stash/'), v]))
  c.push(commit('c2', { ...moved, [FIXDIR]: { link: 'stash' } }))
  c.push(commit('c3', treeAt('c3', { [`${FIXDIR}/agenda.get.json`]: null })))
  c.push(commit('c4', tip('c4')))
  git(dir, ['checkout', '-q', '-b', 'side'])
  const s1 = commit('s1', treeAt('s1'))
  git(dir, ['checkout', '-q', 'main'])
  const same = { GIT_COMMITTER_DATE: SAME_TIME, GIT_AUTHOR_DATE: SAME_TIME }
  c.push(commit('c5', tip('c4', { 'ios/DemoApp/App.swift': '// made-up source five\n' }), same))
  c.push(commit('c6', tip('c4', { 'ios/DemoApp/App.swift': '// made-up source six\n' }), same))
  git(dir, ['checkout', '-q', '-b', 'feature'])
  const f1 = commit('f1', tip('c4', { 'ios/DemoApp/App.swift': '// made-up source six\n', 'ios/DemoApp/Feature.swift': '// made-up feature\n' }))
  git(dir, ['checkout', '-q', 'main'])
  git(dir, ['merge', '-q', '--no-ff', '-m', 'm', 'feature'])
  const m = git(dir, ['rev-parse', 'HEAD'])
  git(dir, ['update-ref', 'refs/remotes/origin/main', m])
  git(dir, ['symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/main'])
  return { dir, c, s1, f1, m }
}
const repo = makeRepo()

// A made-up 1x1 PNG whose colour comes from `seed`, with a text chunk the cleaner drops;
// `total` pads that chunk so the file is exactly that many bytes.
function png(seed, total) {
  const [r, g, b] = crypto.createHash('sha256').update(seed).digest()
  const crcChunk = (type, data) => {
    const body = Buffer.concat([Buffer.from(type, 'latin1'), data])
    const out = Buffer.alloc(12 + data.length)
    out.writeUInt32BE(data.length, 0)
    body.copy(out, 4)
    out.writeUInt32BE(zlib.crc32(body), 8 + data.length)
    return out
  }
  const ihdr = Buffer.alloc(13)
  ihdr.writeUInt32BE(1, 0)
  ihdr.writeUInt32BE(1, 4)
  ihdr.set([8, 6, 0, 0, 0], 8)
  const idat = crcChunk('IDAT', zlib.deflateSync(Buffer.from([0, r, g, b, 255])))
  const fixed = 8 + 25 + idat.length + 12 + 12
  const text = Buffer.from('Comment\0stub', 'latin1')
  const pad = total ? Buffer.concat([text, Buffer.alloc(total - fixed - text.length, 32)]) : text
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), crcChunk('IHDR', ihdr), crcChunk('tEXt', pad), idat, crcChunk('IEND', Buffer.alloc(0))])
}
const A = png('screen a')
const B = png('screen b')
const C = png('screen c')
const pixels = p => cleanPng(p).pixelsSha256

// ---------- the stub layers ----------

const RT = { identifier: RT_ID, name: 'iOS 99.1', version: '99.1', platform: 'iOS', isAvailable: true, supportedDeviceTypes: [TY_ID, OTHER_TY] }
const TYPES = [{ identifier: TY_ID, name: 'iPhone 99' }, { identifier: OTHER_TY, name: 'iPhone 98' }]
let udidSeq = 0
const newUdid = () => `00000000-0000-4000-8000-${(++udidSeq).toString(16).toUpperCase().padStart(12, '0')}`
const device = (extra = {}) => ({ udid: newUdid(), name: DEVICE_NAME, state: 'Shutdown', runtime: RT_ID, deviceType: TY_ID, isAvailable: true, ...extra })
const proc = (pid, name, command = name) => ({ pid, pgid: pid, name, command })
const LAUNCHD = proc(1, '/sbin/launchd')
const LISTENER = proc(4001, '/Users/demo/actions-runner-demo/bin/Runner.Listener')
const WORKER = proc(4002, '/Users/demo/actions runner two/bin/Runner.Worker')
const XCB = proc(4100, '/Applications/Xcode 99.app/Contents/Developer/usr/bin/xcodebuild', 'xcodebuild test -scheme Other')
const appPath = udid => `/Users/demo/Library/Developer/CoreSimulator/Devices/${udid}/data/Containers/Bundle/Application/0A/DemoApp.app/DemoApp`

// world: { devices, runtimes, types, pressure, pressureSeq, procs, ci, jobs, shots, appNames,
//          appLink, noPlist, bundleId, appPid, appGone, appElsewhere, starts, fail: { fn: error },
//          buildError, ciError, jobsError, psError, pressureError, on: { fn: (world, calls) => ... } }
function stub(w = {}) {
  const world = {
    devices: [], runtimes: [RT], types: TYPES, pressure: 1, procs: [LAUNCHD, LISTENER], ci: { in_progress: false, runs: [] }, jobs: {},
    shots: [A], appNames: ['DemoApp.app'], bundleId: BUNDLE, appPid: 5151, starts: {}, fail: {}, ...w,
  }
  const calls = []
  const hook = (fn, args = []) => { calls.push({ fn, args }); world.on?.[fn]?.(world, calls) }
  const failIf = fn => { if (world.fail[fn]) throw world.fail[fn] }
  // As the real layer: a udid no longer listed is gone (retryable); another name, refused.
  const own = (udid, what) => {
    const found = world.devices.filter(x => x.udid === udid)
    if (!found.length) throw err('device_failed', { call: `simctl ${what}`, reason: 'device_gone' })
    if (found.length !== 1 || found[0].name !== DEVICE_NAME) throw err('device_refused', { call: `simctl ${what}` })
    return found[0]
  }
  const booted = (d, what) => assert.equal(d.state, 'Booted', `${what} needs a booted device`)
  let shotN = 0
  const make = deadline => {
    const inTime = call => { if (deadline && Date.now() > deadline) throw err('timeout', { call, reason: 'overall' }) }
    return {
      async listDevices() { inTime('simctl list'); hook('listDevices'); return structuredClone(world.devices) },
      async listRuntimes() { inTime('simctl list'); hook('listRuntimes'); return structuredClone(world.runtimes) },
      async listDeviceTypes() { inTime('simctl list'); hook('listDeviceTypes'); return structuredClone(world.types) },
      async create(type, rt) { inTime('simctl create'); hook('create', [type, rt]); failIf('create'); const d = device({ runtime: rt, deviceType: type }); world.devices.push(d); return d.udid },
      async shutdown(udid) { inTime('simctl shutdown'); const d = own(udid, 'shutdown'); if (d.state === 'Shutdown') return false; hook('shutdown', [udid]); failIf('shutdown'); d.state = 'Shutdown'; world.app = null; return true },
      async erase(udid) { inTime('simctl erase'); const d = own(udid, 'erase'); assert.equal(d.state, 'Shutdown', 'erase needs a shut-down device'); hook('erase', [udid]); failIf('erase') },
      async deleteDevice(udid) { inTime('simctl delete'); own(udid, 'delete'); hook('delete', [udid]); world.devices = world.devices.filter(x => x.udid !== udid) },
      async boot(udid) { inTime('simctl boot'); const d = own(udid, 'boot'); hook('boot', [udid]); failIf('boot'); d.state = 'Booted' },
      async install(udid, app) { inTime('simctl install'); const d = own(udid, 'install'); booted(d, 'install'); hook('install', [udid, app]); failIf('install'); assert.ok(fs.existsSync(path.join(app, 'Info.plist'))) },
      async launch(udid, id, args, settings) {
        inTime('simctl launch')
        simMod.checkLaunch(id, args, settings)
        const d = own(udid, 'launch')
        booted(d, 'launch')
        hook('launch', [udid, id, args, settings])
        failIf('launch')
        world.app = { pid: world.appPid, udid }
        return world.appPid
      },
      async statusBar(udid) { inTime('simctl status_bar'); booted(own(udid, 'status_bar'), 'status bar'); hook('statusBar', [udid]) },
      async screenshot(udid, file) { inTime('simctl io'); booted(own(udid, 'io screenshot'), 'screenshot'); hook('screenshot', [udid, file]); failIf('screenshot'); fs.writeFileSync(file, world.shots[Math.min(shotN++, world.shots.length - 1)]) },
      async build(o) {
        inTime('xcodebuild build')
        hook('build', [o])
        if (world.buildError) throw world.buildError
        const p = path.join(o.derivedData, 'Build', 'Products', 'Debug-iphonesimulator')
        fs.mkdirSync(p, { recursive: true })
        for (const n of world.appNames) {
          if (world.appLink) { fs.symlinkSync(mk('apps-elsewhere', n), path.join(p, n)); continue }
          fs.mkdirSync(path.join(p, n), { recursive: true })
          if (!world.noPlist) fs.writeFileSync(path.join(p, n, 'Info.plist'), 'made-up')
        }
      },
      async bundleId(app) {
        hook('bundleId', [app])
        if (!simMod.BUNDLE_ID.test(world.bundleId)) throw err('bad_bundle_id', { call: 'plutil' })
        return world.bundleId
      },
      async processes() {
        inTime('ps comm')
        hook('processes')
        if (world.psError) throw world.psError
        const list = world.procs.filter(p => !p.real || alive(p.pid))
        const d = world.app && world.devices.find(x => x.udid === world.app.udid)
        if (d?.state === 'Booted' && !world.appGone) list.push(proc(world.app.pid, world.appElsewhere ? '/Applications/Other.app/Contents/MacOS/Other' : appPath(world.app.udid)))
        return structuredClone(list)
      },
      async pressure() {
        inTime('sysctl')
        hook('pressure')
        if (world.pressureError) throw world.pressureError
        return world.pressureSeq?.length ? world.pressureSeq.shift() : world.pressure
      },
      processStart(pid) { calls.push({ fn: 'processStart', args: [pid] }); return pid in world.starts ? world.starts[pid] : `start-${pid}` },
      shutdownSync() { return false },
    }
  }
  const sim = { ...simMod, makeSimulator: opts => { calls.push({ fn: 'makeSimulator', args: [opts.deadline] }); return make(opts.deadline) } }
  const gh = {
    ...github,
    iphoneRunsInProgress: async q => { hook('ci', [q]); if (world.ciError) throw world.ciError; return structuredClone(world.ci) },
    makeClient: o => ({ runJobs: async id => { hook('runJobs', [id, o]); if (world.jobsError) throw world.jobsError; return structuredClone(world.jobs[id] ?? []) } }),
  }
  return { sim, gh, calls, world, make }
}

let outCount = 0
const freshOut = () => scratchDir({ repo: 'demo-app', issue: `DEMO-${++outCount}` })
const sink = () => { let s = ''; return { write: d => { s += d }, text: () => s } }
const FAST = { settleFirstMs: 0, captureIntervalMs: 0, maxCaptures: 6, termGraceMs: 150, totalMs: 60_000, pressureWaitMs: 0, pressurePollMs: 0, minFreeBytes: 1 }
const ENV = { PATH: process.env.PATH, HOME }

// Every run is checked at once: one JSON object printed, nothing left behind (a lock that was
// there before and is unchanged is another run's), and the device shut down.
async function takeWith(w, args, { env = ENV, config = CFG, limits = FAST, cwd = repo.dir, booted = false } = {}) {
  const s = stub(w)
  const stdout = sink()
  const stderr = sink()
  const argv = [...(config ? ['--config', config] : []), ...args]
  const lockBefore = readMaybe(LOCKFILE)
  const res = await run(argv, { cwd, env, sim: s.sim, github: s.gh, stdout, stderr, limits })
  assert.deepEqual(JSON.parse(stdout.text()), res.result, 'one JSON object is printed')
  const left = leftovers().filter(l => !(l === 'run.lock' && lockBefore !== null && readMaybe(LOCKFILE) === lockBefore))
  assert.deepEqual(left, [], `the run left work behind: ${JSON.stringify(res.result).slice(0, 300)}`)
  const d = res.result.udid && s.world.devices.find(x => x.udid === res.result.udid)
  if (d && !booted) assert.equal(d.state, 'Shutdown', `the device was shut down: ${res.result.code ?? 'pass'}`)
  return { ...res, calls: s.calls, world: s.world, fns: s.calls.map(c => c.fn), stderr: stderr.text() }
}

// The two shapes, as the header lists them.
const PASS_KEYS = ['ok', 'tool', 'config', 'repo', 'commit', 'dir', 'device', 'udid', 'device_created', 'devices_deleted', 'bundle_id', 'packages_pinned', 'sources_retimed', 'clock', 'captures_taken', 'pressure', 'pictures', 'swept', 'timings', 'seconds']
const PASS_MAYBE = ['cleanup', 'device_left_booted']
const FAIL_KEYS = ['ok', 'code', 'message', 'retryable', 'seconds', 'timings', 'step']
const FAIL_MAYBE = ['reason', 'at', 'call', 'exit', 'cause', 'level', 'pids', 'runs', 'job', 'run_reasons', 'free_gb', 'captures_taken', 'cache_reset', 'udid', 'device_created', 'devices_deleted', 'swept', 'cleanup', 'device_left_booted']
const STEPS = ['start', 'export', 'build', 'boot', 'install', 'launch', 'settle', 'record']
const shape = (res, need, maybe) => {
  for (const k of need) assert.ok(k in res, `${k} is present`)
  for (const k of Object.keys(res)) assert.ok(need.includes(k) || maybe.includes(k), `${k} is a listed key`)
}
const ok = r => {
  assert.equal(r.exitCode, 0, `wanted ok, got ${JSON.stringify(r.result)}`)
  assert.equal(r.result.ok, true)
  shape(r.result, PASS_KEYS, PASS_MAYBE)
  assert.equal(typeof r.result.seconds, 'number')
  return r.result
}
// The retry rule, written out from the header.
const RETRY_YES = ['busy', 'timeout', 'interrupted', 'disk_full', 'device_failed', 'boot_failed', 'install_failed', 'launch_failed', 'screenshot_failed', 'app_not_running', 'not_settled']
const retryableOf = (code, reason) => RETRY_YES.includes(code) || (code === 'build_failed' && ['packages', 'infra'].includes(reason)) || (code === 'io_error' && reason === 'transient')
const failed = (r, code, reason) => {
  assert.equal(r.exitCode, 1)
  assert.equal(r.result.ok, false)
  assert.equal(r.result.code, code, `wanted ${code}, got ${r.result.code}: ${r.result.message}`)
  if (reason !== undefined) assert.equal(r.result.reason, reason)
  assert.equal(r.result.retryable, retryableOf(code, r.result.reason), `${code}: retryable`)
  shape(r.result, FAIL_KEYS, FAIL_MAYBE)
  assert.ok(STEPS.includes(r.result.step), `step ${r.result.step}`)
  assert.equal(typeof r.result.seconds, 'number')
  return r.result
}
const shot = (out, extra = []) => ['--commit', repo.c[4], '--shot', 'Home-Screen', ...extra, '--out', out]
const has = (r, fn) => r.fns.includes(fn)
const idx = (r, fn) => r.fns.indexOf(fn)
const lastIdx = (r, fn) => r.fns.lastIndexOf(fn)
const b64 = v => Buffer.from(JSON.stringify(v), 'utf8').toString('base64')

// ---------- arguments ----------

await test('a flag that names a device is refused before anything runs', async () => {
  for (const extra of [['--device', 'Demo-Dev'], ['--udid=00000000-0000-4000-8000-000000000001'], ['--simulator', 'x'], ['--destination', 'platform=iOS Simulator,name=Demo-Dev'], ['-destination', 'x'], ['--runtime', 'iOS 99.1'], ['--DEVICE=x']]) {
    const r = await takeWith({}, shot(freshOut(), extra))
    assert.equal(failed(r, 'device_refused', 'flag').step, 'start')
    assert.deepEqual(r.calls, [], `${extra[0]}: nothing ran`)
  }
})

await test('a flag that adds a launch setting is refused; so is any way to ask for a Release build', async () => {
  for (const extra of [['--env', 'APP_STUB_AGENDA=x'], ['--launch-arg', '--real-data'], ['--arg=x'], ['--environment', 'x'], ['--fixture', 'x.json']]) {
    const r = await takeWith({}, shot(freshOut(), extra))
    failed(r, 'launch_refused', 'flag')
    assert.deepEqual(r.calls, [])
  }
  for (const extra of [['--configuration', 'Release'], ['--release'], ['-configuration', 'Release'], ['--configuration=Debug']]) {
    const r = await takeWith({}, shot(freshOut(), extra))
    failed(r, 'release_refused', 'flag')
    assert.deepEqual(r.calls, [])
  }
  // --config is the block override, not a configuration.
  assert.equal(parseArgs(['--config', 'x', '--commit', 'c', '--shot', 'Home', '--out', 'o']).config, 'x')
})

await test('shot names: the fetch tool\'s grammar, three at most, no repeats; the edges pass', async () => {
  for (const name of ['Home.png', `Home_0_${crypto.randomUUID()}`, 'x'.repeat(187), '.hidden', '-dash'])
    failed(await takeWith({}, ['--commit', repo.c[4], `--shot=${name}`, '--out', freshOut()]), 'bad_name')
  failed(await takeWith({}, ['--commit', repo.c[4], ...['a', 'b', 'c', 'd'].flatMap(s => ['--shot', s]), '--out', freshOut()]), 'bad_arg')
  failed(await takeWith({}, ['--commit', repo.c[4], '--shot', 'Home', '--shot', 'home', '--out', freshOut()]), 'bad_arg')
  failed(await takeWith({}, ['--commit', repo.c[4], '--shot', 'Home', '--out', freshOut(), '--skip-busy-check']), 'bad_arg')
  // Exactly three names, and a 186-character name, pass.
  const res = ok(await takeWith({}, ['--commit', repo.c[4], ...['a', 'b', 'x'.repeat(186)].flatMap(s => ['--shot', s]), '--out', freshOut()]))
  assert.deepEqual(res.pictures.map(p => p.name), ['a', 'b', 'x'.repeat(186)])
  removeScratchDir(res.dir)
})

await test('a SIMCTL_CHILD_ setting in the environment is refused outright; other parent settings never reach the launch', async () => {
  const r = await takeWith({}, shot(freshOut()), { env: { ...ENV, SIMCTL_CHILD_APP_STUB_AGENDA_SCRIPT: 'made-up outside script' } })
  failed(r, 'launch_refused', 'simctl_child_in_env')
  assert.match(r.result.message, /SIMCTL_CHILD_APP_STUB_AGENDA_SCRIPT/)
  assert.ok(!r.result.message.includes('made-up outside script'), 'the value is not printed')
  assert.deepEqual(r.calls, [])
  failed(await takeWith({}, shot(freshOut()), { env: { ...ENV, simctl_child_x: '1' } }), 'launch_refused')
  // The same names without the prefix are not passed: the launch gets the block's only.
  const pass = await takeWith({}, shot(freshOut()), { env: { ...ENV, APP_STUB_AGENDA_SCRIPT: 'outside', APP_STUB_CLOCK: '1' } })
  ok(pass)
  const [, , args, settings] = pass.calls.find(c => c.fn === 'launch').args
  assert.deepEqual(args, ARGS)
  assert.deepEqual(Object.keys(settings).sort(), ['APP_STUB_AGENDA', 'APP_STUB_CLOCK', 'APP_STUB_NOTES'])
  assert.equal(settings.APP_STUB_CLOCK, '1900000000')
  removeScratchDir(pass.result.dir)
})

await test('a block launch setting named DYLD_ or SIMCTL_ is refused; a --config that is a symlink is refused', async () => {
  for (const name of ['DYLD_INSERT_LIBRARIES', 'SIMCTL_CHILD_X']) {
    const cfg = cfgFile({ launch: { arguments: [], environment: { [name]: '/made-up/lib' } } })
    const r = await takeWith({}, shot(freshOut()), { config: cfg })
    failed(r, 'launch_refused', 'refused_name')
    assert.ok(!has(r, 'build'))
  }
  const link = path.join(mk('cfg-link'), 'pictures.json')
  fs.symlinkSync(CFG, link)
  const r = await takeWith({}, shot(freshOut()), { config: link })
  failed(r, 'config_symlink')
  assert.deepEqual(r.calls, [])
})

// ---------- the commit and the block ----------

await test('a commit that is not on the default branch is refused before any work, a tag or local branch named like origin/main included', async () => {
  let r = await takeWith({}, ['--commit', repo.s1, '--shot', 'Home', '--out', freshOut()])
  failed(r, 'not_on_default_branch')
  assert.match(r.result.message, /refs\/remotes\/origin\/main/)
  assert.deepEqual(r.calls, [])
  // git resolves a tag, then a local branch, before the remote branch of the same short name.
  for (const [make, drop] of [[['tag', 'origin/main', repo.s1], ['tag', '-d', 'origin/main']], [['branch', 'origin/main', repo.s1], ['branch', '-D', 'origin/main']]]) {
    git(repo.dir, make)
    try {
      r = await takeWith({}, ['--commit', repo.s1, '--shot', 'Home', '--out', freshOut()])
      failed(r, 'not_on_default_branch')
      assert.ok(!has(r, 'build'))
    } finally {
      git(repo.dir, drop)
    }
  }
})

await test('the block comes from the default branch, never from the pictured commit', async () => {
  // c0 carries a block with other launch settings; the default branch's is used.
  const r = await takeWith({}, ['--commit', repo.c[0], '--shot', 'Home', '--out', freshOut()], { config: null })
  const res = ok(r)
  assert.deepEqual(res.config, { from: 'default_branch', ref: 'origin/main' })
  const [, , args, settings] = r.calls.find(c => c.fn === 'launch').args
  assert.deepEqual(args, BRANCH_ARGS)
  assert.deepEqual(settings, { APP_STUB_AGENDA: JSON.stringify(agenda('c0')) })
  removeScratchDir(res.dir)
})

await test('a before beside an after: --commit must be the first parent of the after\'s merge', async () => {
  const after = (out, details) => recordPictures({ dir: out, tool: 'phone-ci-fetch', pictures: [{ name: 'iphone-Home-after', png: B, source: 'ci_screenshots', commit: details ? repo.c[4] : repo.m, clock: '2030-01-01T00:00:00Z', device: 'iPhone 99, iOS 99.1', ...(details ? { details } : {}) }] })
  // With details, the merge commit decides, not the picture's own commit.
  for (const details of [{ side: 'after', merge_commit: repo.m }, null]) {
    const out = freshOut()
    after(out, details)
    let r = await takeWith({}, ['--commit', repo.c[4], '--shot', 'Home', '--out', out])
    failed(r, 'pair_mismatch')
    assert.ok(!has(r, 'build') && !has(r, 'listDevices'), 'refused before the lock and the build')
    r = await takeWith({}, ['--commit', repo.c[6], '--shot', 'Home', '--out', out])
    const res = ok(r)
    assert.deepEqual(readRun(out).pictures.map(p => p.name).sort(), ['iphone-Home-after', 'iphone-Home-before'])
    removeScratchDir(res.dir)
  }
})

// ---------- a whole run ----------

await test('a pass: a missing device is created with the block\'s type and runtime, erased, booted, and pictured once for every shot', async () => {
  const out = freshOut()
  const r = await takeWith({}, ['--commit', repo.c[4], '--shot', 'Home-Screen', '--shot', 'Day.Empty', '--out', out])
  const res = ok(r)
  const create = r.calls.find(c => c.fn === 'create')
  assert.deepEqual(create.args, [TY_ID, RT_ID])
  assert.equal(res.device_created, true)
  assert.deepEqual(res.devices_deleted, [])
  assert.equal(res.udid, r.world.devices[0].udid)
  assert.equal(res.repo, SLUG)
  assert.equal(res.commit, repo.c[4])
  // The order, every time: the pictures are recorded before the shutdown.
  const order = r.fns.filter(f => ['create', 'build', 'erase', 'boot', 'install', 'statusBar', 'launch', 'screenshot', 'shutdown'].includes(f))
  assert.deepEqual(order, ['create', 'build', 'erase', 'boot', 'install', 'statusBar', 'launch', 'screenshot', 'screenshot', 'screenshot', 'shutdown'])
  // One build of the exported commit, Debug only (no key for it), pinned to its resolved file.
  const build = r.calls.find(c => c.fn === 'build').args[0]
  assert.equal(build.project, path.join(CACHE, 'run', 'src', PROJECT))
  assert.equal(build.scheme, 'DemoApp')
  assert.equal(build.udid, res.udid)
  assert.equal(build.derivedData, path.join(CACHE, 'DerivedData'))
  assert.equal(build.packages, path.join(CACHE, 'SourcePackages'))
  assert.equal(build.pinned, true)
  assert.equal(res.packages_pinned, true)
  assert.deepEqual(r.calls.find(c => c.fn === 'install').args, [res.udid, path.join(PRODUCTS, 'DemoApp.app')])
  // The pictures: one capture recorded under both names, source simulator.
  assert.deepEqual(res.pictures.map(p => [p.name, p.picture, p.commit]), [['Home-Screen', 'iphone-Home-Screen-before', repo.c[4]], ['Day.Empty', 'iphone-Day.Empty-before', repo.c[4]]])
  assert.equal(res.pictures[0].sha256, res.pictures[1].sha256)
  const back = readRun(out)
  assert.equal(back.tool, 'phone-sim-before')
  for (const p of back.pictures) {
    assert.equal(p.source, 'simulator')
    assert.equal(p.commit, repo.c[4])
    assert.equal(p.device, 'iPhone 99, iOS 99.1')
    assert.equal(p.pixels_sha256, pixels(A))
    assert.equal(p.clock, res.clock)
    assert.equal(p.details.bundle_id, BUNDLE)
    assert.equal(p.details.configuration, 'Debug')
    assert.equal(p.details.status_bar_time, '9:41')
    assert.equal(p.details.clock_from, 'capture_time')
    assert.equal(p.details.captures_taken, 3)
  }
  assert.match(res.clock, /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/)
  assert.ok(Math.abs(Date.parse(res.clock) - Date.now()) < 60_000)
  assert.equal(res.captures_taken, 3)
  assert.deepEqual(res.pressure, { start: 1, build: 1, boot: 1, screenshot: 1 })
  assert.deepEqual(Object.keys(res.timings).sort(), ['boot', 'build', 'export', 'install_launch', 'screenshot'])
  // The cache stays, outside git; the export and the app are gone (checked after every run).
  assert.ok(fs.existsSync(path.join(CACHE, 'DerivedData')))
  assert.equal(inWorkTree(path.join(CACHE, 'DerivedData', 'x')), null)
  // Four busy checks, each asking about CI runs of the block's workflow.
  const ci = r.calls.filter(c => c.fn === 'ci')
  assert.equal(ci.length, 4)
  for (const c of ci) {
    assert.equal(c.args[0].workflow, WORKFLOW)
    assert.equal(c.args[0].repoDir, fs.realpathSync(repo.dir))
    assert.equal(typeof c.args[0].deadline, 'number')
    assert.equal(c.args[0].limits.ghMs, github.DEFAULT_LIMITS.ghMs)
  }
  assert.ok(idx(r, 'ci') < idx(r, 'listRuntimes'), 'the start check comes before the device')
  removeScratchDir(out)
})

await test('the tool\'s own device is kept when it fits, shut down before the erase, and erased before every install', async () => {
  const d = device()
  const w = { devices: [d] }
  for (let i = 0; i < 2; i++) {
    // Something boots it between the device check and the erase.
    const r = await takeWith({ ...w, on: { build: x => { x.devices[0].state = 'Booted' } } }, shot(freshOut()))
    const res = ok(r)
    assert.equal(res.udid, d.udid)
    assert.equal(res.device_created, false)
    assert.ok(!has(r, 'create') && !has(r, 'delete'))
    assert.deepEqual(r.calls.filter(c => c.fn === 'erase').map(c => c.args[0]), [d.udid])
    assert.ok(idx(r, 'erase') < idx(r, 'install'))
    removeScratchDir(res.dir)
  }
})

await test('a device of another type, another runtime, an unavailable one, or two of the name are deleted and one is made', async () => {
  for (const devices of [[device({ deviceType: OTHER_TY })], [device({ runtime: OTHER_RT })], [device({ isAvailable: false })], [device(), device({ state: 'Booted' })]]) {
    const before = devices.map(x => x.udid)
    const r = await takeWith({ devices }, shot(freshOut()))
    const res = ok(r)
    assert.deepEqual(r.calls.filter(c => c.fn === 'delete').map(c => c.args[0]), before)
    assert.deepEqual(r.calls.find(c => c.fn === 'create').args, [TY_ID, RT_ID])
    assert.deepEqual(res.devices_deleted, before)
    assert.ok(!before.includes(res.udid))
    removeScratchDir(res.dir)
  }
})

await test('other simulators are never touched', async () => {
  const other = { ...device({ name: 'Demo-Dev', state: 'Booted' }) }
  const r = await takeWith({ devices: [other] }, shot(freshOut()))
  const res = ok(r)
  for (const c of r.calls) if (c.args?.[0] === other.udid) assert.fail(`${c.fn} reached another device`)
  assert.equal(r.world.devices.find(d => d.udid === other.udid).state, 'Booted')
  removeScratchDir(res.dir)
})

await test('runtimes and device types: by name or identifier; an available one of two; missing or unavailable is refused', async () => {
  const cases = [
    [{ runtimes: [] }, 'runtime_missing'],
    [{ runtimes: [{ ...RT, isAvailable: false }] }, 'runtime_missing'],
    [{ types: [] }, 'device_type_missing'],
    [{ runtimes: [{ ...RT, supportedDeviceTypes: [OTHER_TY] }] }, 'device_type_missing'],
  ]
  for (const [w, code] of cases) {
    const r = await takeWith(w, shot(freshOut()))
    failed(r, code)
    assert.ok(!has(r, 'create') && !has(r, 'build') && !has(r, 'delete'))
  }
  let res = ok(await takeWith({ runtimes: [{ ...RT, isAvailable: false }, RT] }, shot(freshOut())))
  removeScratchDir(res.dir)
  const r = await takeWith({}, shot(freshOut()), { config: cfgFile({ device_type: TY_ID, runtime: RT_ID }) })
  res = ok(r)
  assert.deepEqual(r.calls.find(c => c.fn === 'create').args, [TY_ID, RT_ID])
  removeScratchDir(res.dir)
})

await test('the stub client has exactly the real client\'s methods', async () => {
  const real = Object.keys(simMod.makeSimulator({ env: ENV })).sort()
  assert.deepEqual(Object.keys(stub().make()).sort(), real)
  assert.ok(real.includes('processStart'))
})

// ---------- launch settings from fixtures ----------

await test('fixture-body settings are built from the exported commit\'s fixtures, base64 or json', async () => {
  for (const [i, day] of [[0, 'c0'], [4, 'c4']]) {
    const r = await takeWith({}, ['--commit', repo.c[i], '--shot', 'Home', '--out', freshOut()])
    const res = ok(r)
    const settings = r.calls.find(c => c.fn === 'launch').args[3]
    assert.equal(settings.APP_STUB_AGENDA, b64(agenda(day)))
    assert.equal(settings.APP_STUB_NOTES, JSON.stringify(NOTES))
    assert.equal(res.packages_pinned, i === 4, 'pinned only when the commit holds Package.resolved')
    assert.equal(r.calls.find(c => c.fn === 'build').args[0].pinned, i === 4)
    removeScratchDir(res.dir)
  }
})

await test('a fixture that is a symlink, a fixtures folder that is a symlink, or a missing fixture is refused before the build', async () => {
  for (const [i, code] of [[1, 'bad_fixture'], [2, 'symlink_refused'], [3, 'fixture_missing']]) {
    const r = await takeWith({}, ['--commit', repo.c[i], '--shot', 'Home', '--out', freshOut()])
    assert.equal(failed(r, code).step, 'export')
    assert.ok(!has(r, 'build'), `${code}: nothing built`)
  }
  // A fixture body naming a path is refused by the block check.
  failed(await takeWith({}, shot(freshOut()), { config: cfgFile({ launch: { arguments: [], environment: { APP_STUB_X: { fixture_body: '../secret.json', encoding: 'json' } } } }) }), 'bad_config')
  const r = await takeWith({}, shot(freshOut()), { config: cfgFile({ project: 'ios/Missing.xcodeproj' }) })
  failed(r, 'project_missing')
  assert.ok(!has(r, 'build'))
})

// ---------- a warm build ----------

await test('a warm build: another commit\'s export is retimed to now, the same commit\'s is not, and a failed build leaves no record', async () => {
  const src = path.join(CACHE, 'run', 'src')
  const times = () => {
    const out = []
    const walk = d => { for (const e of fs.readdirSync(d, { withFileTypes: true })) { const p = path.join(d, e.name); if (e.isDirectory()) walk(p); else if (e.isFile()) out.push(fs.statSync(p).mtimeMs) } }
    walk(src)
    return out
  }
  const at = []
  const runOf = async (c, w = {}) => {
    const r = await takeWith({ ...w, on: { build: () => { at.push(times()) } } }, ['--commit', c, '--shot', 'Home', '--out', freshOut()])
    if (r.result.ok) removeScratchDir(r.result.dir)
    return r
  }
  // c5 and c6 share a commit time and differ in App.swift.
  assert.equal(ok(await runOf(repo.c[5])).sources_retimed, true)
  const first = Math.max(...at[0])
  assert.ok(first > SAME_SECS * 1000 + 1000, 'retimed to now, not the commit time')
  assert.equal(ok(await runOf(repo.c[6])).sources_retimed, true)
  for (const t of at[1]) assert.ok(t > first, 'every file of the second export is later than the first export')
  // The same commit again: the build stays incremental.
  assert.equal(ok(await runOf(repo.c[6])).sources_retimed, false)
  for (const t of at[2]) assert.equal(Math.floor(t / 1000), SAME_SECS, 'the commit time is kept')
  // A failed build leaves no record of a finished build: the next run retimes.
  failed(await runOf(repo.c[6], { buildError: err('build_failed', { call: 'xcodebuild build', reason: 'compile' }) }), 'build_failed', 'compile')
  assert.equal(ok(await runOf(repo.c[6])).sources_retimed, true)
})

// ---------- the shared Mac ----------

// Each point's check comes right after one call; the condition is set there.
const POINTS = { start: 'listDevices', build: 'create', boot: 'bundleId', screenshot: 'launch' }
const NEXT = { start: 'listRuntimes', build: 'build', boot: 'erase', screenshot: 'screenshot' }
const REASONS = [
  ['ci_run', w => { w.ci = { in_progress: true, runs: [{ id: 5, status: 'queued' }] }; w.jobs = { 5: [{ name: JOB, status: 'queued', conclusion: null }] } }, r => { assert.deepEqual(r.runs, [5]); assert.equal(r.job, JOB); assert.deepEqual(r.run_reasons, { 5: 'job_queued' }) }],
  ['ci_unknown', w => { w.ciError = err('gh_auth') }, r => assert.equal(r.cause, 'gh_auth')],
  ['ci_unknown', w => { w.ci = null }, r => assert.equal(r.cause, 'no_answer')],
  ['runner_job', w => { if (!w.procs.includes(WORKER)) w.procs = [...w.procs, WORKER] }, r => assert.deepEqual(r.pids, [WORKER.pid])],
  ['xcodebuild', w => { if (!w.procs.includes(XCB)) w.procs = [...w.procs, XCB] }, r => assert.deepEqual(r.pids, [XCB.pid])],
  ['memory_pressure', w => { w.pressure = 4 }, r => assert.equal(r.level, 4)],
  ['pressure_unknown', w => { w.pressureError = err('probe_failed') }, r => assert.equal(r.cause, 'probe_failed')],
  ['processes_unknown', w => { w.psError = err('probe_failed') }, r => assert.equal(r.cause, 'probe_failed')],
]

await test('busy: every reason at every point stops there, runs nothing further, and leaves nothing', async () => {
  for (const [at, after] of Object.entries(POINTS)) {
    for (const [reason, set, extra] of REASONS) {
      const r = await takeWith({ on: { [after]: set } }, shot(freshOut()))
      const res = failed(r, 'busy', reason)
      assert.equal(res.at, at, `${reason} at ${at}`)
      extra(res)
      assert.ok(!has(r, NEXT[at]), `${reason} at ${at}: ${NEXT[at]} did not run`)
      assert.equal(res.retryable, true)
      if (at !== 'start') assert.ok(res.udid && 'device_created' in res && 'devices_deleted' in res, 'the device is known')
      assert.ok(res.swept, 'the sweep ran')
    }
  }
  // An idle runner (Runner.Listener) is not busy.
  removeScratchDir(ok(await takeWith({ procs: [LAUNCHD, LISTENER] }, shot(freshOut()))).dir)
  // A busy at the build has the export's time; at the boot, the build's too.
  let r = await takeWith({ on: { bundleId: w => { w.pressure = 4 } } }, shot(freshOut()))
  assert.deepEqual(Object.keys(failed(r, 'busy', 'memory_pressure').timings).sort(), ['build', 'export'])
  assert.equal(r.result.step, 'boot')
})

await test('busy rules: CI counts only a run whose iPhone job is not completed; memory pressure by point', async () => {
  const runs = ids => ({ in_progress: true, runs: ids.map(id => ({ id, status: 'in_progress' })) })
  // The iPhone job completed or skipped while another job runs: not busy.
  let r = await takeWith({ ci: runs([5, 6]), jobs: { 5: [{ name: JOB, status: 'completed', conclusion: 'success' }, { name: 'web', status: 'in_progress' }], 6: [{ name: JOB, status: 'completed', conclusion: 'skipped' }] } }, shot(freshOut()))
  removeScratchDir(ok(r).dir)
  assert.deepEqual(r.calls.filter(c => c.fn === 'runJobs').slice(0, 2).map(c => c.args[0]), [5, 6])
  assert.equal(r.calls.find(c => c.fn === 'runJobs').args[1].repo, SLUG)
  // In progress, or not listed yet: busy.
  r = await takeWith({ ci: runs([5]), jobs: { 5: [{ name: JOB, status: 'in_progress' }] } }, shot(freshOut()))
  assert.deepEqual(failed(r, 'busy', 'ci_run').run_reasons, { 5: 'job_in_progress' })
  r = await takeWith({ ci: runs([5]), jobs: { 5: [{ name: 'web', status: 'in_progress' }] } }, shot(freshOut()))
  assert.deepEqual(failed(r, 'busy', 'ci_run').run_reasons, { 5: 'job_not_listed' })
  // Eleven runs: busy without reading jobs.
  r = await takeWith({ ci: runs([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]) }, shot(freshOut()))
  assert.equal(failed(r, 'busy', 'ci_run').runs.length, 11)
  assert.ok(!has(r, 'runJobs'))
  // Ten are read.
  r = await takeWith({ ci: runs([1, 2, 3, 4, 5, 6, 7, 8, 9, 10]), jobs: Object.fromEntries([1, 2, 3, 4, 5, 6, 7, 8, 9, 10].map(id => [id, [{ name: JOB, status: 'completed' }]])) }, shot(freshOut()))
  removeScratchDir(ok(r).dir)
  // An error reading jobs: ci_unknown with its cause.
  r = await takeWith({ ci: runs([5]), jobsError: err('gh_timeout') }, shot(freshOut()))
  assert.equal(failed(r, 'busy', 'ci_unknown').cause, 'gh_timeout')
  r = await takeWith({ ci: { in_progress: true, runs: [] } }, shot(freshOut()))
  assert.equal(failed(r, 'busy', 'ci_unknown').cause, 'no_answer')
  // Pressure 2: busy at the start and before the build.
  for (const [after, at] of [['listDevices', 'start'], ['create', 'build']]) {
    r = await takeWith({ on: { [after]: w => { w.pressure = 2 } } }, shot(freshOut()))
    const res = failed(r, 'busy', 'memory_pressure')
    assert.equal(res.at, at)
    assert.equal(res.level, 2)
  }
  // Before the screenshot, 2 goes on.
  r = await takeWith({ on: { launch: w => { w.pressure = 2 } } }, shot(freshOut()))
  let res = ok(r)
  assert.equal(res.pressure.screenshot, 2)
  removeScratchDir(res.dir)
  // Before the boot, 2 is waited out while it lasts.
  const wait = { ...FAST, pressureWaitMs: 2000, pressurePollMs: 5 }
  r = await takeWith({ on: { bundleId: w => { w.pressureSeq = [2, 2, 1] } } }, shot(freshOut()), { limits: wait })
  res = ok(r)
  assert.equal(res.pressure.boot, 1)
  assert.ok(r.calls.filter(c => c.fn === 'pressure').length >= 5)
  removeScratchDir(res.dir)
  r = await takeWith({ on: { bundleId: w => { w.pressure = 2 } } }, shot(freshOut()), { limits: { ...FAST, pressureWaitMs: 40, pressurePollMs: 5 } })
  res = failed(r, 'busy', 'memory_pressure')
  assert.equal(res.at, 'boot')
  assert.ok(r.calls.filter(c => c.fn === 'pressure').length >= 4, 'read again while waiting')
  // A 4 during the wait is busy at once.
  r = await takeWith({ on: { bundleId: w => { w.pressureSeq = [2, 4, 1] } } }, shot(freshOut()), { limits: wait })
  assert.equal(failed(r, 'busy', 'memory_pressure').level, 4)
  // Low disk before the build.
  r = await takeWith({}, shot(freshOut()), { limits: { ...FAST, minFreeBytes: Number.MAX_SAFE_INTEGER } })
  res = failed(r, 'busy', 'disk_low')
  assert.equal(res.at, 'build')
  assert.equal(typeof res.free_gb, 'number')
  assert.ok(!has(r, 'build'))
})

await test('one run at a time: a live lock is left alone, whatever its age; a lock whose holder is gone is taken over', async () => {
  fs.mkdirSync(ROOT, { recursive: true })
  const me = `start-${process.pid}`
  const write = j => fs.writeFileSync(LOCKFILE, typeof j === 'string' ? j : JSON.stringify(j))
  // Live pid, two hours old, same start time: another run.
  const live = JSON.stringify({ pid: process.pid, start: me, started: new Date(Date.now() - 2 * 3600_000).toISOString(), token: 'made-up' })
  write(live)
  let r = await takeWith({}, shot(freshOut()))
  assert.match(failed(r, 'busy', 'another_run').message, new RegExp(`another run \\(pid ${process.pid}\\) holds`))
  assert.equal(readMaybe(LOCKFILE), live, 'another run\'s lock is not touched')
  assert.ok(!has(r, 'listDevices') && !has(r, 'processes'), 'nothing swept')
  // Its start time cannot be read: live.
  r = await takeWith({ starts: { [process.pid]: null } }, shot(freshOut()))
  failed(r, 'busy', 'another_run')
  // A pid of another user (EPERM) is alive.
  write({ pid: 1, start: 'start-1' })
  failed(await takeWith({}, shot(freshOut())), 'busy', 'another_run')
  // Live pid with another start time (the pid was reused), a dead pid: taken over.
  // (The dead pid's start time matches what the stub reports: only its death makes it stale.)
  for (const j of [{ pid: process.pid, start: 'an earlier boot' }, { pid: deadPid, start: `start-${deadPid}` }]) {
    write(j)
    removeScratchDir(ok(await takeWith({}, shot(freshOut()))).dir)
  }
  // A half-written lock: stale after a minute by its file time, live before.
  write('{"pi')
  failed(await takeWith({}, shot(freshOut())), 'busy', 'another_run')
  const old = new Date(Date.now() - 120_000)
  fs.utimesSync(LOCKFILE, old, old)
  removeScratchDir(ok(await takeWith({}, shot(freshOut()))).dir)
  // Directly: the second taker is busy until the first releases.
  const startOf = pid => `start-${pid}`
  const first = takeRunLock(ROOT, { startOf })
  throwsCode(() => takeRunLock(ROOT, { startOf }), 'busy', new RegExp(`\\(pid ${process.pid}\\)`))
  first.release()
  // The takeover removes only the lock it judged stale: one swapped in meanwhile is read again.
  write({ pid: deadPid, start: 'x' })
  const tries = []
  const taken = takeRunLock(ROOT, { startOf, beforeTakeover: n => { tries.push(n); if (n === 0) write({ pid: deadPid, start: 'y', token: 'swapped in' }) } })
  assert.deepEqual(tries, [0, 1])
  taken.release()
})

await test('at start it sweeps what a dead run left: its work folder, its app, a booted device, and its own orphan build with its group only', async () => {
  fs.mkdirSync(path.join(CACHE, 'run', 'src'), { recursive: true })
  fs.mkdirSync(path.join(PRODUCTS, 'Old.app'), { recursive: true })
  const booted = device({ state: 'Booted' })
  const spawnNamed = () => {
    const c = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)'], { detached: true, stdio: 'ignore' })
    started.add(c.pid)
    return c.pid
  }
  // The orphan has a child in its group, which must go with it.
  const kidFile = path.join(T, 'orphan-kid')
  const orphanProc = spawn(process.execPath, ['-e', `const c = require('child_process').spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)'], { stdio: 'ignore' }); require('fs').writeFileSync(${JSON.stringify(kidFile)}, String(c.pid)); setInterval(() => {}, 1000)`], { detached: true, stdio: 'ignore' })
  const orphan = orphanProc.pid
  started.add(orphan)
  for (let t = 0; t < 5000 && !fs.existsSync(kidFile); t += 25) await sleep(25)
  const kid = Number(fs.readFileSync(kidFile, 'utf8'))
  started.add(kid)
  const foreign = spawnNamed()
  const near = spawnNamed()
  const xcb = '/Applications/Xcode 99.app/Contents/Developer/usr/bin/xcodebuild'
  const procs = [LAUNCHD,
    { pid: orphan, pgid: orphan, name: xcb, command: `xcodebuild build -derivedDataPath ${CACHE}/DerivedData -scheme DemoApp`, real: true },
    { pid: foreign, pgid: foreign, name: xcb, command: `xcodebuild build -derivedDataPath ${T}/elsewhere/DerivedData`, real: true },
    { pid: near, pgid: near, name: xcb, command: `xcodebuild build -derivedDataPath ${ROOT}-other/DerivedData`, real: true }]
  fs.writeFileSync(path.join(CACHE, 'run', 'src', 'left.txt'), 'x')
  let workAtCheck = null
  const r = await takeWith({ devices: [booted], procs, on: { pressure: () => { workAtCheck ??= fs.existsSync(path.join(CACHE, 'run')) } } }, shot(freshOut()))
  assert.equal(workAtCheck, false, 'the dead run\'s work folder is gone before the first busy check')
  // The orphan and its child are killed; builds elsewhere are not, and make the run busy.
  assert.ok(await waitDead(orphan), 'the orphan build was killed')
  assert.ok(await waitDead(kid), 'the orphan\'s child was killed with its group')
  assert.ok(alive(foreign) && alive(near), 'an xcodebuild building elsewhere is not touched')
  const res = failed(r, 'busy', 'xcodebuild')
  assert.deepEqual(res.pids, [foreign, near])
  assert.deepEqual(res.swept.builds, [orphan])
  assert.deepEqual(res.swept.work, ['example-owner__demo-app'])
  assert.deepEqual(res.swept.apps, ['Old.app'])
  assert.deepEqual(res.swept.devices, [booted.udid])
  assert.equal(r.world.devices[0].state, 'Shutdown', 'the leftover booted device was shut down')
  assert.ok(idx(r, 'shutdown') < idx(r, 'pressure'))
  process.kill(foreign, 'SIGKILL')
  process.kill(near, 'SIGKILL')
})

// ---------- the build, the device and the picture ----------

await test('the built app: exactly one plain .app with an Info.plist; an earlier one is cleared before the build; a bad bundle id is refused', async () => {
  fs.mkdirSync(path.join(PRODUCTS, 'Renamed.app'), { recursive: true })
  removeScratchDir(ok(await takeWith({}, shot(freshOut()))).dir)
  // One that appears after the sweep, while the device is set up, is still cleared first.
  removeScratchDir(ok(await takeWith({ on: { listDeviceTypes: () => fs.mkdirSync(path.join(PRODUCTS, 'Stray.app'), { recursive: true }) } }, shot(freshOut()))).dir)
  for (const [w, code] of [[{ appNames: [] }, 'app_missing'], [{ appNames: ['DemoApp.app', 'DemoWatch.app'] }, 'app_ambiguous'], [{ appLink: true }, 'app_ambiguous'], [{ noPlist: true }, 'app_unreadable'], [{ bundleId: 'com.example.demo;touch x' }, 'bad_bundle_id']]) {
    const r = await takeWith(w, shot(freshOut()))
    assert.equal(failed(r, code).step, 'build')
    assert.ok(!has(r, 'install'))
  }
})

await test('a failed build: reasons, retry labels, cache resets; the work goes, the cache stays', async () => {
  const be = (reason, more = {}) => err('build_failed', { call: 'xcodebuild build', reason, ...more })
  const seed = () => { for (const d of ['SourcePackages', 'DerivedData']) fs.mkdirSync(path.join(CACHE, d, 'kept'), { recursive: true }) }
  seed()
  let r = await takeWith({ buildError: be('compile') }, shot(freshOut()))
  assert.equal(failed(r, 'build_failed', 'compile').retryable, false)
  assert.ok(!has(r, 'boot'))
  assert.ok(!('cache_reset' in r.result))
  assert.ok(fs.existsSync(path.join(CACHE, 'SourcePackages', 'kept')) && fs.existsSync(path.join(CACHE, 'DerivedData', 'kept')))
  assert.equal(failed(await takeWith({ buildError: be('pins') }, shot(freshOut())), 'build_failed', 'pins').retryable, false)
  r = await takeWith({ buildError: be('packages') }, shot(freshOut()))
  assert.deepEqual(failed(r, 'build_failed', 'packages').cache_reset, ['SourcePackages'])
  assert.ok(!fs.existsSync(path.join(CACHE, 'SourcePackages')) && fs.existsSync(path.join(CACHE, 'DerivedData', 'kept')))
  seed()
  r = await takeWith({ buildError: be('infra', { stale_modules: true }) }, shot(freshOut()))
  const res = failed(r, 'build_failed', 'infra')
  assert.deepEqual(res.cache_reset, ['DerivedData'])
  assert.ok(!('stale_modules' in res))
  assert.ok(!fs.existsSync(path.join(CACHE, 'DerivedData')) && fs.existsSync(path.join(CACHE, 'SourcePackages', 'kept')))
  r = await takeWith({ buildError: be('infra') }, shot(freshOut()))
  assert.ok(!('cache_reset' in failed(r, 'build_failed', 'infra')))
  r = await takeWith({ buildError: err('timeout', { call: 'xcodebuild build', reason: 'step' }) }, shot(freshOut()))
  assert.equal(failed(r, 'timeout', 'step').call, 'xcodebuild build')
  assert.ok(fs.existsSync(CACHE))
})

await test('every code and reason the header lists has the retry label it says', async () => {
  const rows = [
    ['busy', undefined, true], ['timeout', 'step', true], ['timeout', 'overall', true], ['interrupted', undefined, true], ['disk_full', undefined, true],
    ['io_error', 'transient', true], ['io_error', undefined, false], ['device_failed', undefined, true], ['device_failed', 'device_gone', true],
    ['boot_failed', undefined, true], ['install_failed', undefined, true], ['launch_failed', undefined, true], ['screenshot_failed', undefined, true],
    ['app_not_running', undefined, true], ['not_settled', undefined, true],
    ['build_failed', 'infra', true], ['build_failed', 'packages', true], ['build_failed', 'pins', false], ['build_failed', 'compile', false],
    ...['bad_arg', 'bad_name', 'device_refused', 'launch_refused', 'release_refused', 'config_symlink', 'not_on_default_branch', 'name_taken', 'pair_mismatch',
      'cache_refused', 'runtime_missing', 'device_type_missing', 'project_missing', 'app_missing', 'app_ambiguous', 'app_unreadable', 'bad_bundle_id',
      'file_too_large', 'no_xcode', 'error', 'not_github', 'bad_config', 'no_default_branch', 'cannot_open', 'bad_commit', 'export_failed', 'not_repo_root',
      'symlink_refused', 'fixture_missing', 'bad_fixture', 'not_png', 'probe_failed'].map(c => [c, undefined, false]),
  ]
  for (const [code, reason, want] of rows) assert.equal(isRetryable(code, reason), want, `${code} ${reason ?? ''}`)
  // Each code from the stub, with its label and step.
  const cases = [
    [{ fail: { erase: err('device_failed', { call: 'simctl erase' }) } }, 'device_failed', 'boot'],
    [{ fail: { boot: err('boot_failed', { call: 'simctl boot' }) } }, 'boot_failed', 'boot'],
    [{ fail: { install: err('install_failed', { call: 'simctl install' }) } }, 'install_failed', 'install'],
    [{ fail: { launch: err('launch_failed', { call: 'simctl launch' }) } }, 'launch_failed', 'launch'],
    [{ fail: { screenshot: err('screenshot_failed', { call: 'simctl io' }) } }, 'screenshot_failed', 'settle'],
    [{ buildError: err('ENOSPC') }, 'disk_full', 'build'],
    [{ buildError: err('EBUSY') }, 'io_error', 'build'],
    [{ buildError: err('EACCES') }, 'io_error', 'build'],
    [{ buildError: err('ERR_INVALID_ARG_TYPE') }, 'error', 'build'],
    [{ buildError: new Error('made-up') }, 'error', 'build'],
  ]
  for (const [w, code, step] of cases) {
    const r = await takeWith(w, shot(freshOut()))
    assert.equal(failed(r, code).step, step, code)
  }
  const r = await takeWith({ buildError: err('ERR_INVALID_ARG_TYPE') }, shot(freshOut()))
  assert.match(r.result.message, /ERR_INVALID_ARG_TYPE/)
  assert.equal((await takeWith({ buildError: err('EBUSY') }, shot(freshOut()))).result.reason, 'transient')
})

await test('the device heals: one that will not erase or boot is deleted; one deleted from outside is retryable; a timeout keeps it', async () => {
  for (const fail of [{ erase: err('device_failed', { call: 'simctl erase' }) }, { boot: err('boot_failed', { call: 'simctl boot' }) }]) {
    const r = await takeWith({ fail }, shot(freshOut()))
    const res = failed(r, Object.values(fail)[0].code)
    assert.deepEqual(res.devices_deleted, [res.udid])
    assert.equal(r.world.devices.length, 0)
  }
  // A timeout during the boot is not a broken device.
  let r = await takeWith({ fail: { boot: err('timeout', { call: 'simctl bootstatus', reason: 'step' }) } }, shot(freshOut()))
  assert.deepEqual(failed(r, 'timeout').devices_deleted, [])
  // Deleted by something else mid-run: device_gone, retryable, no clean-up note.
  r = await takeWith({ on: { build: w => { w.devices = [] } } }, shot(freshOut()))
  const res = failed(r, 'device_failed', 'device_gone')
  assert.equal(res.step, 'boot')
  assert.ok(!('cleanup' in res) && !('device_left_booted' in res))
})

await test('the capture: three in a row the same, up to the last allowed; one too large is refused before it is read', async () => {
  // A launch screen held for two captures is not the app.
  let r = await takeWith({ shots: [B, B, C, C, C] }, shot(freshOut()))
  let res = ok(r)
  assert.equal(res.captures_taken, 5)
  assert.equal(readRun(res.dir).pictures[0].pixels_sha256, pixels(C))
  assert.ok(idx(r, 'statusBar') < idx(r, 'screenshot'), 'the status bar is fixed first')
  removeScratchDir(res.dir)
  // Settled on the last allowed capture (6), and one short of it.
  res = ok(await takeWith({ shots: [A, B, A, C, C, C] }, shot(freshOut())))
  assert.equal(res.captures_taken, 6)
  removeScratchDir(res.dir)
  r = await takeWith({ shots: [A, B, A, B, C, C, C] }, shot(freshOut()))
  assert.equal(failed(r, 'not_settled').captures_taken, 6)
  assert.equal(r.result.step, 'settle')
  r = await takeWith({ shots: [png('big', MAX_BYTES + 1)] }, shot(freshOut()))
  assert.match(failed(r, 'file_too_large').message, /the screenshot is \d+ bytes/, 'refused by size before it is read')
})

await test('the app must still be running on this device after the capture, else nothing is recorded', async () => {
  for (const w of [{ on: { screenshot: x => { x.appGone = true } } }, { appElsewhere: true }, { on: { screenshot: x => { x.psError = err('probe_failed') } } }]) {
    const out = freshOut()
    const r = await takeWith(w, ['--commit', repo.c[4], '--shot', 'Home', '--out', out])
    failed(r, 'app_not_running')
    assert.equal(r.result.step, 'settle')
    assert.throws(() => readRun(out), e => e.code === 'no_marker', 'nothing recorded')
  }
})

await test('the picture is recorded before the shutdown: a shutdown that fails keeps it and says the device was left booted', async () => {
  const out = freshOut()
  const r = await takeWith({ on: { screenshot: w => { w.fail.shutdown = err('device_failed', { call: 'simctl shutdown' }) } } }, ['--commit', repo.c[4], '--shot', 'Home', '--out', out], { booted: true })
  const res = ok(r)
  assert.equal(res.device_left_booted, true)
  assert.match(res.cleanup[0], /not shut down: device_failed/)
  assert.equal(readRun(out).pictures.length, 1)
  removeScratchDir(out)
})

await test('a reused --out: another tool\'s picture or another commit\'s of the same name is refused before any build', async () => {
  const out = freshOut()
  recordPictures({ dir: out, tool: 'phone-ci-fetch', pictures: [{ name: 'iphone-Home-before', png: B, source: 'ci_screenshots', commit: repo.c[3], clock: '2030-01-01T00:00:00Z', device: 'iPhone 99, iOS 99.1' }] })
  let r = await takeWith({}, ['--commit', repo.c[4], '--shot', 'Home', '--out', out])
  failed(r, 'name_taken')
  assert.deepEqual(r.calls, [])
  removeScratchDir(out)
  const out3 = freshOut()
  ok(await takeWith({}, ['--commit', repo.c[4], '--shot', 'Home', '--out', out3]))
  r = await takeWith({}, ['--commit', repo.c[0], '--shot', 'Home', '--out', out3])
  failed(r, 'name_taken')
  // The same commit again is a retake.
  removeScratchDir(ok(await takeWith({}, ['--commit', repo.c[4], '--shot', 'Home', '--out', out3])).dir)
})

await test('the stub honours the overall limit', async () => {
  const r = await takeWith({}, shot(freshOut()), { limits: { ...FAST, totalMs: 1 } })
  await sleep(5)
  assert.equal(failed(r, 'timeout', 'overall').step, 'start')
})

// ---------- the cache folder ----------

await test('the cache folder: under ~/Library/Caches, no symlink, file or other user\'s folder on the way, outside git and cloud storage', async () => {
  const home = (name, setup) => { const h = mk(`homes-${name}`); setup?.(h); return h }
  const caches = h => fs.mkdirSync(path.join(h, 'Library', 'Caches'), { recursive: true })
  const okHome = home('ok', caches)
  const real = openCache(okHome, 'example-owner__demo-app')
  assert.equal(real, path.join(okHome, 'Library', 'Caches', 'phone-sim-before', 'example-owner__demo-app'))
  assert.equal(fs.statSync(real).mode & 0o777, 0o700)
  const linked = home('linked', h => { caches(h); fs.symlinkSync(mk('elsewhere-a'), path.join(h, 'Library', 'Caches', 'phone-sim-before')) })
  throwsCode(() => openCache(linked), 'cache_refused', /is a symlink/)
  const moved = home('moved', h => { fs.mkdirSync(path.join(h, 'Library'), { recursive: true }); fs.symlinkSync(mk('elsewhere-c'), path.join(h, 'Library', 'Caches')) })
  throwsCode(() => openCache(moved), 'cache_refused', /leads somewhere else/)
  const cloud = home('cloud', h => { fs.mkdirSync(path.join(h, 'Library', 'CloudStorage', 'Drive'), { recursive: true }); fs.symlinkSync(path.join(h, 'Library', 'CloudStorage', 'Drive'), path.join(h, 'Library', 'Caches')) })
  throwsCode(() => openCache(cloud), 'cache_refused', /leads somewhere else/)
  // A home folder that itself lives in cloud storage or iCloud.
  throwsCode(() => openCache(home('cloudhome/Library/CloudStorage/Drive/u', caches)), 'cache_refused', /under cloud storage/)
  throwsCode(() => openCache(home('icloudhome/Library/Mobile Documents/com~apple~CloudDocs/u', caches)), 'cache_refused', /under cloud storage/)
  const sub = home('sub', h => { fs.mkdirSync(path.join(h, 'Library', 'Caches', 'phone-sim-before'), { recursive: true }); fs.symlinkSync(mk('elsewhere-b'), path.join(h, 'Library', 'Caches', 'phone-sim-before', 'example-owner__demo-app')) })
  throwsCode(() => openCache(sub, 'example-owner__demo-app'), 'cache_refused', /is a symlink/)
  const file = home('file', h => { caches(h); fs.writeFileSync(path.join(h, 'Library', 'Caches', 'phone-sim-before'), 'x') })
  throwsCode(() => openCache(file), 'cache_refused', /is not a folder/)
  throwsCode(() => openCache(okHome, undefined, { uid: 999_999 }), 'cache_refused', /belongs to another user/)
  const inGit = home('git', h => { caches(h); git(h, ['init', '-q']) })
  throwsCode(() => openCache(inGit), 'cache_refused', /inside the git work tree/)
  throwsCode(() => openCache(home('none')), 'cache_refused', /does not exist/)
  throwsCode(() => openCache('relative/home'), 'cache_refused', /not an absolute path/)
  // Two first runs at once: the folder made by the other one in between is fine.
  const race = home('race', caches)
  const mkdir = fs.mkdirSync
  fs.mkdirSync = (p, o) => { mkdir(p, o); return mkdir(p, o) }
  try {
    assert.equal(openCache(race), path.join(race, 'Library', 'Caches', 'phone-sim-before'))
  } finally {
    fs.mkdirSync = mkdir
  }
  // Through the command: refused before anything is built.
  const r = await takeWith({}, shot(freshOut()), { env: { ...ENV, HOME: linked } })
  failed(r, 'cache_refused')
  assert.ok(!r.calls.some(c => c.fn !== 'makeSimulator'))
})

// ---------- the real layer against fake binaries ----------

// xcrun and xcodebuild keep state, so they are Node scripts; ps, sysctl, plutil and gh are
// sh scripts, which start much faster. Every fake logs one JSON line per call: its argv
// and its environment.
const FAKE = mk('fakebin')
const STATE = path.join(FAKE, 'state.json')
const LOG = path.join(FAKE, 'calls.jsonl')
const PS_COMM = path.join(FAKE, 'ps-comm')
const PS_COMMAND = path.join(FAKE, 'ps-command')
const prelude = bin => `#!/usr/bin/env node
const fs = require('node:fs')
const path = require('node:path')
const { spawn } = require('node:child_process')
const S = ${JSON.stringify(STATE)}
const st = JSON.parse(fs.readFileSync(S, 'utf8'))
const argv = process.argv.slice(2)
const log = o => fs.appendFileSync(${JSON.stringify(LOG)}, JSON.stringify(o) + '\\n')
log({ bin: ${JSON.stringify(bin)}, pid: process.pid, argv, env: process.env })
const save = () => fs.writeFileSync(S, JSON.stringify(st))
const die = (code, msg) => { process.stderr.write(msg + '\\n'); process.exit(code) }
const out = s => process.stdout.write(typeof s === 'string' ? s : JSON.stringify(s))
const hang = () => {
  process.on('SIGTERM', () => log({ term: process.pid }))
  const c = spawn(process.execPath, ['-e', "process.on('SIGTERM', () => {}); setInterval(() => {}, 1000)"], { stdio: 'ignore' })
  log({ child: c.pid, of: process.pid })
  setInterval(() => {}, 1000)
}
`
fs.writeFileSync(path.join(FAKE, 'xcrun'), `${prelude('xcrun')}
if (argv[0] !== 'simctl') die(2, 'fake xcrun: only simctl')
const [, sub, ...rest] = argv
const all = () => Object.values(st.devices).flat()
const dev = u => all().find(x => x.udid === u) || die(148, 'Invalid device: ' + u)
const want = (n, msg) => { if (rest.length !== n) die(64, 'usage: ' + msg) }
const booted = d => { if (d.state !== 'Booted') die(149, 'Unable to do that in current state: ' + d.state) }
const BAR = new Set(['--time', '--dataNetwork', '--wifiMode', '--wifiBars', '--cellularMode', '--cellularBars', '--operatorName', '--batteryState', '--batteryLevel'])
if (st.hang === sub) hang()
else if (st.garbage && sub === 'list') out('not json')
else switch (sub) {
  case 'list': {
    want(2, 'list <kind> --json')
    if (rest[1] !== '--json') die(64, 'usage')
    const k = { devices: { devices: st.devices }, runtimes: { runtimes: st.runtimes }, devicetypes: { devicetypes: st.devicetypes } }[rest[0]]
    if (!k) die(64, 'unknown list')
    out(k)
    break
  }
  case 'create': {
    want(3, 'create <name> <type> <runtime>')
    const [name, type, rt] = rest
    if (!st.runtimes.some(r => r.identifier === rt)) die(1, 'Invalid runtime: ' + rt)
    if (!st.devicetypes.some(t => t.identifier === type)) die(1, 'Invalid device type: ' + type)
    const udid = 'AAAAAAAA-0000-4000-8000-' + String(++st.seq).padStart(12, '0')
    ;(st.devices[rt] = st.devices[rt] || []).push({ udid, name, state: 'Shutdown', isAvailable: true, deviceTypeIdentifier: type })
    save()
    out(udid + '\\n')
    break
  }
  case 'shutdown': { want(1, 'shutdown <udid>'); const d = dev(rest[0]); if (d.state === 'Shutdown') die(149, 'Unable to shutdown device in current state: Shutdown'); d.state = 'Shutdown'; save(); break }
  case 'erase': { want(1, 'erase <udid>'); const d = dev(rest[0]); if (d.state !== 'Shutdown') die(149, 'Unable to erase contents and settings in current state: ' + d.state); d.erased = (d.erased || 0) + 1; d.installed = []; save(); break }
  case 'delete': { want(1, 'delete <udid>'); dev(rest[0]); for (const k of Object.keys(st.devices)) st.devices[k] = st.devices[k].filter(x => x.udid !== rest[0]); save(); break }
  case 'boot': { want(1, 'boot <udid>'); const d = dev(rest[0]); if (d.state !== 'Shutdown') die(149, 'Unable to boot device in current state: ' + d.state); d.state = 'Booted'; save(); break }
  case 'bootstatus': { want(2, 'bootstatus <udid> -b'); if (rest[1] !== '-b') die(64, 'usage'); booted(dev(rest[0])); break }
  case 'install': {
    want(2, 'install <udid> <app>')
    const d = dev(rest[0]); booted(d)
    const plist = JSON.parse(fs.readFileSync(path.join(rest[1], 'Info.plist'), 'utf8'))
    ;(d.installed = d.installed || []).push(plist.CFBundleIdentifier); save(); break
  }
  case 'launch': {
    if (rest.length < 2) die(64, 'usage: launch <udid> <bundle> [args]')
    if (!/^[A-Za-z0-9.-]+$/.test(rest[1]) || rest.slice(2).some(a => !/^[A-Za-z0-9._:=+-]+$/.test(a))) die(64, 'fake launch: unexpected arguments')
    const d = dev(rest[0]); booted(d)
    if (!(d.installed || []).includes(rest[1])) die(4, 'The app is not installed: ' + rest[1])
    d.launched = rest.slice(2); save()
    // The app now runs, as a process of this device.
    const exe = '/Users/demo/Library/Developer/CoreSimulator/Devices/' + d.udid + '/data/Containers/Bundle/Application/0A/DemoApp.app/DemoApp'
    fs.appendFileSync(${JSON.stringify(PS_COMM)}, '  4242  4242 ' + exe + '\\n')
    fs.appendFileSync(${JSON.stringify(PS_COMMAND)}, '  4242 ' + exe + '\\n')
    out(st.launchNoPid ? 'launched\\n' : rest[1] + ': 4242\\n'); break
  }
  case 'status_bar': {
    if (rest[1] !== 'override') die(64, 'usage')
    const pairs = rest.slice(2)
    if (pairs.length % 2 || pairs.some((a, i) => i % 2 === 0 && !BAR.has(a))) die(64, 'fake status_bar: unexpected arguments')
    const d = dev(rest[0]); booted(d); d.statusBar = pairs; save(); break
  }
  case 'io': {
    want(4, 'io <udid> screenshot --type=png <file>')
    if (rest[1] !== 'screenshot' || rest[2] !== '--type=png') die(64, 'usage')
    booted(dev(rest[0]))
    fs.writeFileSync(rest[3], Buffer.from(st.shots[Math.min(st.shot++, st.shots.length - 1)], 'base64')); save(); break
  }
  default: die(2, 'fake simctl: unknown subcommand ' + sub)
}
`, { mode: 0o755 })
fs.writeFileSync(path.join(FAKE, 'xcodebuild'), `${prelude('xcodebuild')}
// The arguments are checked first, in every mode.
if (argv[0] !== 'build') die(64, 'fake xcodebuild: only build')
const takes = new Set(['-project', '-workspace', '-scheme', '-configuration', '-destination', '-derivedDataPath', '-clonedSourcePackagesDirPath'])
const SETTINGS = new Set(['CODE_SIGNING_ALLOWED', 'CODE_SIGN_IDENTITY', 'COMPILER_INDEX_STORE_ENABLE'])
const o = {}
for (let i = 1; i < argv.length; i++) {
  if (takes.has(argv[i])) o[argv[i]] = argv[++i]
  else if (argv[i] === '-onlyUsePackageVersionsFromResolvedFile') o.pinned = true
  else if (!SETTINGS.has(argv[i].split('=')[0]) || !argv[i].includes('=')) die(64, 'fake xcodebuild: unknown argument ' + argv[i])
}
const fails = {
  fail: [65, 'error: made-up compile failure in App.swift'],
  'fail-packages': [74, 'xcodebuild: error: Could not resolve package dependencies: made-up'],
  'fail-pins': [74, 'xcodebuild: error: an out-of-date resolved file was detected at made-up'],
  'fail-infra': [65, 'error: made-up module file has been modified since the module file was built'],
  'fail-disk': [65, 'error: write: No space left on device'],
  'fail-url': [74, 'error: failed to clone https://made-up-user:fake-pass-for-tests@git.example.invalid/demo.git'],
}
if (st.xcodebuild === 'hang') hang()
else if (st.xcodebuild === 'signal') process.kill(process.pid, 'SIGKILL')
else if (fails[st.xcodebuild]) die(...fails[st.xcodebuild])
else {
  const app = path.join(o['-derivedDataPath'], 'Build', 'Products', 'Debug-iphonesimulator', st.appName || 'DemoApp.app')
  fs.mkdirSync(app, { recursive: true })
  fs.writeFileSync(path.join(app, 'Info.plist'), JSON.stringify({ CFBundleIdentifier: st.bundleId }))
  out('** BUILD SUCCEEDED **\\n')
}
`, { mode: 0o755 })
const shLog = `log() {
  bin=$1; shift
  {
    printf '{"bin":"%s","pid":%s,"argv":[' "$bin" "$$"
    sep=
    for a in "$@"; do
      esc=$(printf '%s' "$a" | sed -e 's/\\\\/\\\\\\\\/g' -e 's/"/\\\\"/g')
      printf '%s"%s"' "$sep" "$esc"
      sep=,
    done
    printf '],"sh":true,"env":{'
    env | awk 'BEGIN { ORS = "" } { i = index($0, "="); if (i == 0) next; k = substr($0, 1, i - 1); v = substr($0, i + 1); gsub(/\\\\/, "\\\\\\\\", v); gsub(/"/, "\\\\\\"", v); printf "%s\\"%s\\":\\"%s\\"", (n++ ? "," : ""), k, v }'
    printf '}}\\n'
  } >> ${JSON.stringify(LOG)}
}
`
const shFake = (name, body) => fs.writeFileSync(path.join(FAKE, name), `#!/bin/sh\n${shLog}log ${name} "$@"\n${body}\n`, { mode: 0o755 })
shFake('ps', `case "$*" in
  "-A -ww -o pid= -o pgid= -o comm=") cat ${JSON.stringify(PS_COMM)} ;;
  "-A -ww -o pid= -o command=") cat ${JSON.stringify(PS_COMMAND)} ;;
  "-o lstart= -p "*) f=${JSON.stringify(FAKE)}/lstart-$4; [ -f "$f" ] && cat "$f" || exit 1 ;;
  *) echo "fake ps: unexpected arguments" >&2; exit 1 ;;
esac`)
shFake('sysctl', `[ "$*" = "-n kern.memorystatus_vm_pressure_level" ] || { echo "fake sysctl: unknown oid" >&2; exit 1; }
cat ${JSON.stringify(path.join(FAKE, 'pressure'))}`)
shFake('plutil', `[ $# -eq 6 ] && [ "$1 $2 $3 $4 $5" = "-extract CFBundleIdentifier raw -o -" ] || { echo "fake plutil: unexpected arguments" >&2; exit 64; }
sed -n 's/.*"CFBundleIdentifier":"\\([^"]*\\)".*/\\1/p' "$6"`)
shFake('gh', `[ "$1" = api ] && [ "$2" = --hostname ] && [ "$4" = --method ] && [ "$5" = GET ] || { echo "fake gh: unexpected arguments" >&2; exit 2; }
printf '{"total_count":0,"workflow_runs":[]}'`)

const fakeState = (more = {}) => ({
  seq: 0, shot: 0, pressure: 1, bundleId: BUNDLE,
  devices: { [RT_ID]: [] },
  runtimes: [{ identifier: RT_ID, name: 'iOS 99.1', version: '99.1', platform: 'iOS', isAvailable: true, supportedDeviceTypes: [{ identifier: TY_ID, name: 'iPhone 99' }] }],
  devicetypes: [{ identifier: TY_ID, name: 'iPhone 99' }],
  procs: [{ pid: 1, pgid: 1, name: '/sbin/launchd', command: '/sbin/launchd' }, { pid: 4001, pgid: 4001, name: '/Users/demo/actions runner/bin/Runner.Listener', command: 'Runner.Listener run' }],
  shots: [A.toString('base64')],
  ...more,
})
const setFake = s => {
  fs.writeFileSync(STATE, JSON.stringify(s))
  fs.writeFileSync(PS_COMM, s.procs.map(p => `  ${p.pid}  ${p.pgid} ${p.name}\n`).join(''))
  fs.writeFileSync(PS_COMMAND, s.procs.map(p => `  ${p.pid} ${p.command}\n`).join(''))
  fs.writeFileSync(path.join(FAKE, 'pressure'), `${s.pressure}\n`)
  fs.rmSync(LOG, { force: true })
}
const readFake = () => JSON.parse(fs.readFileSync(STATE, 'utf8'))
// A sh fake writes its line in parts, so a read mid-run may see half of the last one.
const readLog = () => (fs.existsSync(LOG) ? fs.readFileSync(LOG, 'utf8').split('\n').filter(Boolean).flatMap(l => { try { return [JSON.parse(l)] } catch { return [] } }) : [])
const endAll = () => { for (const l of readLog()) { if (l.pid) started.add(l.pid); if (l.child) started.add(l.child) } }

// The parent shell holds keys an allow-list must keep out, settings that would change the
// build or the app, and a relative PATH entry.
const SECRETS = {
  GH_TOKEN: 'fake-gh-token-for-tests-0001',
  GITHUB_TOKEN: 'fake-github-token-for-tests',
  DEMO_API_KEY: 'fake-demo-api-key-for-tests',
  AWS_SECRET_ACCESS_KEY: 'fake-aws-secret-for-tests',
  DATABASE_URL: 'postgres://fake:fake-db-password@db.example.invalid/demo',
  DYLD_FALLBACK_LIBRARY_PATH: '/made-up/dylibs',
  APP_STUB_AGENDA_SCRIPT: 'fake-outside-script',
  NODE_OPTIONS: '--max-old-space-size=1234',
  HTTPS_PROXY: 'http://proxy.example.invalid:3128',
  SSH_AUTH_SOCK: '/made-up/agent.sock',
}
// On a Mac, git itself is an xcrun shim that reads DEVELOPER_DIR, so it must be the real one
// there; elsewhere a made-up one.
const DEVELOPER_DIR = (process.platform === 'darwin' && spawnSync('xcode-select', ['-p'], { encoding: 'utf8' }).stdout?.trim()) || '/opt/made-up/Developer'
const PARENT_ENV = {
  PATH: `relbin:.:${FAKE}:${process.env.PATH}`, HOME, TMPDIR: TMP, LANG: 'en_US.UTF-8', USER: 'demo', DEVELOPER_DIR,
  GIT_DIR: '/made-up/elsewhere/.git', ...SECRETS,
}
// What a shell adds to a script's own environment, and macOS to every process's.
const SHELL_ADDS = new Set(['PWD', 'OLDPWD', 'SHLVL', '_', '__CF_USER_TEXT_ENCODING'])
const envNames = env => Object.keys(env).filter(k => !SHELL_ADDS.has(k)).sort()
const XCODE_NAMES = ['DEVELOPER_DIR', 'HOME', 'LANG', 'PATH', 'TMPDIR', 'USER']
const noGh = { ...github, iphoneRunsInProgress: async () => ({ in_progress: false, runs: [] }) }
const STATUS_BAR_LITERAL = ['--time', '9:41', '--dataNetwork', 'wifi', '--wifiMode', 'active', '--wifiBars', '3', '--cellularMode', 'active', '--cellularBars', '4', '--operatorName', '', '--batteryState', 'charged', '--batteryLevel', '100']
const noSecrets = (bin, env) => { const text = JSON.stringify(env); for (const v of Object.values(SECRETS)) assert.ok(!text.includes(v), `${bin} saw ${v}`) }
let wholeRunMs = 3000

await test('the real layer: every call\'s exact arguments and environment; each change confirmed on the tool\'s own device; settings only from the block', async () => {
  setFake(fakeState())
  const out = freshOut()
  const stdout = sink()
  const t0 = Date.now()
  const r = await run(['--config', CFG, '--commit', repo.c[4], '--shot', 'Home', '--out', out], { cwd: repo.dir, env: PARENT_ENV, sim: simMod, github: noGh, stdout, stderr: sink(), limits: FAST })
  wholeRunMs = Date.now() - t0
  assert.deepEqual(JSON.parse(stdout.text()), r.result)
  assert.equal(r.exitCode, 0, JSON.stringify(r.result))
  assert.deepEqual(leftovers(), [])
  const udid = r.result.udid
  const log = readLog()
  const xc = log.filter(l => l.bin === 'xcrun').map(l => l.argv.slice(1))
  const changes = ['create', 'shutdown', 'erase', 'delete', 'boot', 'bootstatus', 'install', 'launch', 'status_bar', 'io']
  const app = path.join(PRODUCTS, 'DemoApp.app')
  const capture = n => ['io', udid, 'screenshot', '--type=png', path.join(CACHE, 'run', 'captures', `capture-${n}.png`)]
  assert.deepEqual(xc.filter(a => changes.includes(a[0])), [
    ['create', DEVICE_NAME, TY_ID, RT_ID],
    ['erase', udid],
    ['boot', udid],
    ['bootstatus', udid, '-b'],
    ['install', udid, app],
    ['status_bar', udid, 'override', ...STATUS_BAR_LITERAL],
    ['launch', udid, BUNDLE, ...ARGS],
    capture(1), capture(2), capture(3),
    ['shutdown', udid],
  ])
  // Every call that changes a device follows a fresh list of the devices.
  for (let i = 0; i < xc.length; i++)
    if (changes.includes(xc[i][0]) && xc[i][0] !== 'create' && xc[i][0] !== 'bootstatus') assert.deepEqual(xc[i - 1], ['list', 'devices', '--json'], `${xc[i][0]} was confirmed first`)
  assert.deepEqual(log.filter(l => l.bin === 'xcodebuild').map(l => l.argv), [[
    'build', '-project', path.join(CACHE, 'run', 'src', PROJECT), '-scheme', 'DemoApp', '-configuration', 'Debug',
    '-destination', `platform=iOS Simulator,id=${udid}`, '-derivedDataPath', path.join(CACHE, 'DerivedData'),
    '-clonedSourcePackagesDirPath', path.join(CACHE, 'SourcePackages'), '-onlyUsePackageVersionsFromResolvedFile',
    'CODE_SIGNING_ALLOWED=YES', 'CODE_SIGN_IDENTITY=-', 'COMPILER_INDEX_STORE_ENABLE=NO',
  ]])
  assert.deepEqual(log.filter(l => l.bin === 'plutil').map(l => l.argv), [['-extract', 'CFBundleIdentifier', 'raw', '-o', '-', path.join(app, 'Info.plist')]])
  // The lock asked ps for this process's start time.
  assert.ok(log.some(l => l.bin === 'ps' && l.argv.join(' ') === `-o lstart= -p ${process.pid}`))
  // The environments: an allow-list for Xcode, the launch's SIMCTL_CHILD_ names from the
  // block alone, and PATH and LC_ALL for the probes. No key of the parent reaches any child.
  for (const { bin, argv, env } of log.filter(l => l.env)) {
    noSecrets(bin, env)
    assert.ok(env.PATH.split(':').every(p => p.startsWith('/')), 'PATH holds absolute entries only')
    if (bin === 'xcrun' && argv[1] === 'launch') {
      assert.deepEqual(envNames(env), [...XCODE_NAMES, 'SIMCTL_CHILD_APP_STUB_AGENDA', 'SIMCTL_CHILD_APP_STUB_CLOCK', 'SIMCTL_CHILD_APP_STUB_NOTES'].sort())
      assert.equal(env.SIMCTL_CHILD_APP_STUB_AGENDA, b64(agenda('c4')))
      assert.equal(env.SIMCTL_CHILD_APP_STUB_NOTES, JSON.stringify(NOTES))
      assert.equal(env.SIMCTL_CHILD_APP_STUB_CLOCK, '1900000000')
    } else if (bin === 'xcrun' || bin === 'xcodebuild') {
      assert.deepEqual(envNames(env), XCODE_NAMES, `${bin} ${argv[0]} ${argv[1] ?? ''}`)
      assert.equal(env.DEVELOPER_DIR, PARENT_ENV.DEVELOPER_DIR)
    } else assert.deepEqual(envNames(env), ['LC_ALL', 'PATH'], bin)
  }
  assert.deepEqual([...new Set(log.filter(l => l.bin).map(l => l.bin))].sort(), ['plutil', 'ps', 'sysctl', 'xcodebuild', 'xcrun'])
  const d = readFake().devices[RT_ID][0]
  assert.equal(d.state, 'Shutdown')
  assert.equal(d.erased, 1)
  assert.deepEqual(d.launched, ARGS)
  assert.deepEqual(d.statusBar, STATUS_BAR_LITERAL)
  assert.equal(readRun(out).pictures[0].pixels_sha256, pixels(A))
  removeScratchDir(out)
})

await test('the real layer refuses any change to a device not named pulse-pictures, or listed twice; a gone one is retryable', async () => {
  const other = 'BBBBBBBB-0000-4000-8000-000000000001'
  const twice = 'CCCCCCCC-0000-4000-8000-000000000001'
  const dup = { udid: twice, name: DEVICE_NAME, state: 'Shutdown', isAvailable: true, deviceTypeIdentifier: TY_ID }
  setFake(fakeState({ devices: { [RT_ID]: [{ udid: other, name: 'Demo-Dev', state: 'Booted', isAvailable: true, deviceTypeIdentifier: TY_ID }, dup], [OTHER_RT]: [dup] } }))
  const c = simMod.makeSimulator({ env: PARENT_ENV, limits: FAST })
  const file = path.join(mk('shots-x'), 'x.png')
  for (const u of [other, twice])
    for (const call of [() => c.shutdown(u), () => c.erase(u), () => c.deleteDevice(u), () => c.boot(u), () => c.install(u, '/made-up/Demo.app'),
      () => c.launch(u, BUNDLE, [], {}), () => c.statusBar(u), () => c.screenshot(u, file)])
      await rejectsCode(call(), 'device_refused')
  await rejectsCode(c.erase('booted'), 'device_refused', /is not a simulator udid/)
  await rejectsCode(c.create('-h', RT_ID), 'device_failed', /not an identifier/)
  const badApp = mk('apps-bad/Demo.app')
  fs.writeFileSync(path.join(badApp, 'Info.plist'), '{"CFBundleIdentifier":"com.example.demo x"}')
  await rejectsCode(c.bundleId(badApp), 'bad_bundle_id')
  await assert.rejects(c.erase('AAAAAAAA-0000-4000-8000-00000000FFFF'), e => e.code === 'device_failed' && e.extra.reason === 'device_gone' && isRetryable(e.code, e.extra.reason))
  await rejectsCode(c.install(other, 'rel/Demo.app'), 'install_failed', /not absolute/)
  await rejectsCode(c.build({ project: '/p.xcodeproj', scheme: 'DemoApp', udid: 'booted', derivedData: '/d', packages: '/k', pinned: false }), 'device_refused')
  assert.deepEqual([...new Set(readLog().filter(l => l.bin === 'xcrun').map(l => l.argv.slice(1, 2).join(' ')))], ['list'], 'only lists ran')
  assert.ok(!readLog().some(l => l.bin === 'xcodebuild'))
  assert.equal(c.shutdownSync(other), false)
  assert.equal(c.shutdownSync(twice), false)
  assert.equal(readFake().devices[RT_ID][0].state, 'Booted')
  // The launch refuses settings it would not pass, before it runs anything.
  setFake(fakeState())
  for (const [s, reason] of [[{ DYLD_INSERT_LIBRARIES: 'x' }, 'name'], [{ SIMCTL_CHILD_X: 'x' }, 'name'], [{ 'bad name': 'x' }, 'name'], [{ APP_X: 'a\0b' }, 'value'], [{ APP_X: 'x'.repeat(512 * 1024 + 1) }, 'value']])
    await assert.rejects(c.launch(other, BUNDLE, [], s), e => e.code === 'launch_refused' && e.extra.reason === reason)
  await assert.rejects(c.launch(other, BUNDLE, ['--real data'], {}), e => e.code === 'launch_refused' && e.extra.reason === 'argument')
  await rejectsCode(c.launch(other, 'com.example.demo;x', [], {}), 'bad_bundle_id')
  assert.deepEqual(readLog(), [])
  // The value cap is a limit, not a ban.
  assert.equal(simMod.checkLaunch(BUNDLE, [], { APP_X: 'x'.repeat(512 * 1024) }).SIMCTL_CHILD_APP_X.length, 512 * 1024)
})

await test('the real layer: probes, the build\'s flags and failures, a strict fake\'s errors, output that is not JSON', async () => {
  const worker = { pid: 7, pgid: 7, name: '/Users/demo/actions runner two/bin/Runner.Worker', command: '/Users/demo/actions runner two/bin/Runner.Worker spawnclient 1 2' }
  setFake(fakeState({ procs: [worker] }))
  const c = simMod.makeSimulator({ env: PARENT_ENV, limits: FAST })
  assert.deepEqual(await c.processes(), [worker])
  assert.equal(await c.pressure(), 1)
  assert.deepEqual(readLog().map(l => l.argv), [['-A', '-ww', '-o', 'pid=', '-o', 'pgid=', '-o', 'comm='], ['-A', '-ww', '-o', 'pid=', '-o', 'command='], ['-n', 'kern.memorystatus_vm_pressure_level']])
  for (const { env } of readLog()) assert.deepEqual(envNames(env), ['LC_ALL', 'PATH'])
  // A process's start time, or null.
  fs.writeFileSync(path.join(FAKE, 'lstart-77'), 'Mon Jan  1 00:00:00 2030\n')
  assert.equal(c.processStart(77), 'Mon Jan  1 00:00:00 2030')
  assert.equal(c.processStart(78), null)
  assert.equal(c.processStart(-1), null)
  // The runtime's supported device types are read.
  assert.deepEqual((await c.listRuntimes())[0].supportedDeviceTypes, [TY_ID])
  for (const level of ['warn', '1x', '12345']) {
    setFake(fakeState({ pressure: level }))
    await rejectsCode(c.pressure(), 'probe_failed')
  }
  // An empty process list is a failed read, never "nothing running".
  setFake(fakeState({ procs: [] }))
  await rejectsCode(c.processes(), 'probe_failed', /listed no processes/)
  setFake(fakeState({ garbage: true }))
  await rejectsCode(c.listDevices(), 'device_failed')
  setFake(fakeState())
  await rejectsCode(simMod.makeSimulator({ env: PARENT_ENV, limits: { ...FAST, maxStdoutBytes: 10 } }).listDevices(), 'device_failed', /wrote over 10 bytes/)
  await rejectsCode(c.create(TY_ID, 'com.apple.CoreSimulator.SimRuntime.iOS-1-0'), 'device_failed')
  await rejectsCode(c.create('iPhone 99', RT_ID), 'device_failed')
  // A launch whose answer carries no pid is a failed launch.
  const mineU = 'DDDDDDDD-0000-4000-8000-000000000001'
  setFake(fakeState({ launchNoPid: true, devices: { [RT_ID]: [{ udid: mineU, name: DEVICE_NAME, state: 'Booted', isAvailable: true, deviceTypeIdentifier: TY_ID, installed: [BUNDLE] }] } }))
  await rejectsCode(c.launch(mineU, BUNDLE, [], {}), 'launch_failed', /did not answer with the app's pid/)
  setFake(fakeState({ devices: { [RT_ID]: [{ udid: mineU, name: DEVICE_NAME, state: 'Booted', isAvailable: true, deviceTypeIdentifier: TY_ID, installed: [BUNDLE] }] } }))
  assert.equal(await c.launch(mineU, BUNDLE, [], {}), 4242)
  // HOME is always set for Xcode, from the user's home when the parent has none.
  setFake(fakeState())
  await simMod.makeSimulator({ env: { PATH: `${FAKE}:${process.env.PATH}` }, limits: FAST }).listDevices()
  assert.equal(readLog()[0].env.HOME, os.homedir())
  // Unpinned: no -onlyUsePackageVersionsFromResolvedFile; a workspace is built as one.
  const b = { project: path.join(T, 'p.xcworkspace'), scheme: 'DemoApp', udid: 'AAAAAAAA-0000-4000-8000-000000000001', derivedData: mk('dd-x'), packages: mk('pk-x'), pinned: false }
  setFake(fakeState())
  await c.build(b)
  assert.deepEqual(readLog()[0].argv.slice(0, 3), ['build', '-workspace', b.project])
  assert.ok(!readLog()[0].argv.includes('-onlyUsePackageVersionsFromResolvedFile'))
  // Each failure's reason; disk words win; a password in a quoted URL is masked.
  for (const [mode, code, reason] of [['fail', 'build_failed', 'compile'], ['fail-packages', 'build_failed', 'packages'], ['fail-pins', 'build_failed', 'pins'],
    ['fail-infra', 'build_failed', 'infra'], ['signal', 'build_failed', 'infra'], ['fail-disk', 'disk_full', undefined], ['fail-url', 'build_failed', 'packages']]) {
    setFake(fakeState({ xcodebuild: mode }))
    await assert.rejects(c.build(b), e => {
      assert.equal(e.code, code, mode)
      assert.equal(e.extra.reason, reason, mode)
      assert.ok(!e.message.includes('fake-pass-for-tests'), 'the password is masked')
      if (mode === 'fail-infra') assert.equal(e.extra.stale_modules, true)
      if (mode === 'fail-url') assert.match(e.message, /https:\/\/\*\*\*@git\.example\.invalid/)
      return true
    })
  }
  // sysctl's folder is added after the parent's PATH; every GIT_* and DYLD_* name is dropped at entry.
  assert.equal(simMod.probeEnv({ PATH: '/a:rel' }).PATH, '/a:/usr/sbin:/sbin')
  assert.equal(simMod.probeEnv({ PATH: '/usr/sbin:/a' }).PATH, '/usr/sbin:/a:/sbin')
  assert.deepEqual(tool.entryEnv({ PATH: 'rel:/b', GIT_DIR: '/x', DYLD_INSERT_LIBRARIES: '/y', KEEP: '1' }), { PATH: '/b', KEEP: '1' })
  const none = simMod.makeSimulator({ env: { PATH: mk('empty-bin'), HOME }, limits: FAST })
  await rejectsCode(none.listDevices(), 'no_xcode')
  await rejectsCode(none.processes(), 'probe_failed')
})

await test('the real layer: a build past its limit gets TERM, then KILL for its whole group; at the overall limit it stops as overall, and nothing starts after it', async () => {
  setFake(fakeState({ xcodebuild: 'hang' }))
  const c = simMod.makeSimulator({ env: PARENT_ENV, limits: { ...FAST, buildMs: 300 } })
  const b = { project: path.join(T, 'p.xcodeproj'), scheme: 'DemoApp', udid: 'AAAAAAAA-0000-4000-8000-000000000001', derivedData: mk('dd-y'), packages: mk('pk-y'), pinned: true }
  await assert.rejects(c.build(b), e => e.code === 'timeout' && e.extra.reason === 'step' && e.extra.call === 'xcodebuild build')
  endAll()
  const xb = readLog().find(l => l.bin === 'xcodebuild')
  const kid = readLog().find(l => l.child && l.of === xb.pid).child
  assert.ok(await waitDead(xb.pid, 2000), 'xcodebuild was killed')
  assert.ok(await waitDead(kid, 2000), "xcodebuild's child, which ignores TERM, was killed")
  assert.ok(readLog().some(l => l.term === xb.pid), 'TERM came first')
  // A near deadline and a long step limit: stopped as overall.
  setFake(fakeState({ xcodebuild: 'hang' }))
  const near = simMod.makeSimulator({ env: PARENT_ENV, limits: { ...FAST, buildMs: 60_000 }, deadline: Date.now() + 400 })
  await assert.rejects(near.build(b), e => e.code === 'timeout' && e.extra.reason === 'overall')
  endAll()
  setFake(fakeState())
  const late = simMod.makeSimulator({ env: PARENT_ENV, limits: FAST, deadline: Date.now() - 1 })
  await assert.rejects(late.listDevices(), e => e.code === 'timeout' && e.extra.reason === 'overall' && /not started/.test(e.message))
  assert.deepEqual(readLog(), [])
})

await test('the command at its overall limit: timeout overall, and clean-up still shuts the device down', async () => {
  setFake(fakeState({ hang: 'bootstatus' }))
  const out = freshOut()
  const stdout = sink()
  const r = await run(['--config', CFG, '--commit', repo.c[4], '--shot', 'Home', '--out', out], { cwd: repo.dir, env: PARENT_ENV, sim: simMod, github: noGh, stdout, stderr: sink(), limits: { ...FAST, totalMs: Math.max(2000, 2 * wholeRunMs) } })
  endAll()
  assert.ok(readLog().some(l => l.bin === 'xcrun' && l.argv[1] === 'bootstatus'), 'it reached the boot')
  const res = failed(r, 'timeout', 'overall')
  assert.equal(res.step, 'boot')
  assert.ok(!('cleanup' in res), 'clean-up had no trouble')
  assert.equal(readFake().devices[RT_ID][0].state, 'Shutdown')
  assert.deepEqual(res.devices_deleted, [], 'a timeout keeps the device')
  assert.deepEqual(leftovers(), [])
})

await test('the command: SIGTERM mid-capture, SIGINT and SIGHUP mid-create kill the children, shut the device down, delete the work, print interrupted', async () => {
  // SIGTERM stops the capture of a whole run; SIGINT and SIGHUP stop the device's creation,
  // which keeps the case fast.
  for (const [sig, exit, sub] of [['SIGTERM', 143, 'io'], ['SIGINT', 130, 'create'], ['SIGHUP', 129, 'create']]) {
    setFake(fakeState({ hang: sub }))
    const out = freshOut()
    const child = spawn(process.execPath, [path.join(HERE, 'phone-sim-before.mjs'), '--config', CFG, '--commit', repo.c[4], '--shot', 'Home', '--out', out],
      { cwd: repo.dir, env: PARENT_ENV, stdio: ['ignore', 'pipe', 'pipe'] })
    started.add(child.pid)
    let text = ''
    child.stdout.on('data', d => { text += d })
    const exited = new Promise(r => child.on('exit', (code, s) => r(code ?? s)))
    let io
    for (let t = 0; t < 15000 && !io && child.exitCode === null; t += 25) {
      await sleep(25)
      const l = readLog()
      const s = l.find(x => x.bin === 'xcrun' && x.argv[1] === sub)
      if (s && l.some(x => x.child && x.of === s.pid)) io = s
    }
    endAll()
    assert.ok(io, `${sig}: simctl ${sub} started: ${text.slice(0, 600)}`)
    if (sub === 'io') {
      assert.equal(readFake().devices[RT_ID][0].state, 'Booted')
      assert.ok(fs.existsSync(path.join(CACHE, 'run')), 'the work folder exists mid-run')
    }
    assert.ok(fs.existsSync(LOCKFILE), 'the lock is held mid-run')
    const before = readLog().length
    child.kill(sig)
    assert.equal(await exited, exit, sig)
    const res = JSON.parse(text)
    assert.deepEqual(Object.keys(res).sort(), ['code', 'message', 'ok', 'retryable', 'seconds', 'step', 'timings'])
    assert.equal(res.code, 'interrupted')
    assert.equal(res.retryable, true)
    assert.equal(res.step, sub === 'io' ? 'settle' : 'start')
    assert.deepEqual(Object.keys(res.timings).sort(), sub === 'io' ? ['boot', 'build', 'export', 'install_launch'] : [])
    assert.equal(typeof res.seconds, 'number')
    const kid = readLog().find(l => l.child && l.of === io.pid).child
    assert.ok(await waitDead(io.pid, 2000), 'simctl was killed')
    assert.ok(await waitDead(kid, 2000), "simctl's child was killed")
    if (sub === 'io') assert.equal(readFake().devices[RT_ID][0].state, 'Shutdown', `${sig}: the device was shut down`)
    assert.deepEqual(leftovers(), [], `${sig}: nothing left`)
    // The signal path's simctl calls get the allow-list, like every other.
    const after = readLog().slice(before).filter(l => l.bin === 'xcrun')
    if (sub === 'io') assert.deepEqual(after.map(l => l.argv[1]), ['list', 'shutdown'])
    for (const { env } of after) {
      assert.deepEqual(envNames(env), XCODE_NAMES)
      noSecrets('xcrun', env)
    }
    if (sig === 'SIGTERM') {
      // The four busy checks asked GitHub, through gh, about the block's workflow only, with
      // gh's own allow-list (the token, no other key).
      const gh = readLog().filter(l => l.bin === 'gh')
      assert.equal(gh.length, 20)
      for (const { argv, env } of gh) {
        assert.match(argv.at(-1), /^repos\/example-owner\/demo-app\/actions\/workflows\/phone\.yml\/runs\?status=[a-z_]+&per_page=100$/)
        assert.equal(env.GH_TOKEN, SECRETS.GH_TOKEN)
        assert.ok(!JSON.stringify(env).includes(SECRETS.DEMO_API_KEY))
      }
    }
  }
  // A refusal from the command line: exit 1, one JSON object, nothing run.
  setFake(fakeState())
  const bad = spawnSync(process.execPath, [path.join(HERE, 'phone-sim-before.mjs'), '--device', 'Demo-Dev', '--commit', repo.c[4], '--shot', 'Home', '--out', freshOut()], { cwd: repo.dir, env: PARENT_ENV, encoding: 'utf8', timeout: 15000 })
  assert.equal(bad.status, 1)
  const one = JSON.parse(bad.stdout)
  assert.equal(one.code, 'device_refused')
  assert.equal(one.retryable, false)
  assert.deepEqual(readLog(), [])
})

console.log(`\n${passed} passed, ${failures} failed`)
if (failures) process.exit(1)
NODE
