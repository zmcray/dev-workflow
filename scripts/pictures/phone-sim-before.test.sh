#!/usr/bin/env bash
# Tests for the iPhone before from a fresh simulator (scripts/pictures/phone-sim-before.mjs)
# and its simulator layer (scripts/pictures/lib/simulator.mjs).
#
# Hermetic: no Xcode, no simulator, no gh, no network. Each case uses a throwaway git repo of
# a made-up product whose origin points at a made-up github.com repo, and a made-up HOME with
# its own ~/Library/Caches. Most cases replace lib/simulator.mjs's client with a stub that
# keeps made-up devices, builds a made-up app and serves made-up screenshots, and replace the
# GitHub check with a stub. Others run the real lib/simulator.mjs against fake `xcrun`,
# `xcodebuild`, `plutil`, `ps`, `sysctl` and `gh` executables (small Node scripts, first on
# PATH, as strict as the real tools: an unknown subcommand or argument fails) to check
# argument lists, the environment each child gets, the device guard, timeouts, group kills
# and signals. This repo is public: every name, id and value here is made up.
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
const { DEVICE_NAME, STATUS_BAR_ARGS } = simMod

const ROOT = path.join(HOME, 'Library', 'Caches', 'phone-sim-before')
const CACHE = path.join(ROOT, 'example-owner__demo-app')
const PRODUCTS = path.join(CACHE, 'DerivedData', 'Build', 'Products', 'Debug-iphonesimulator')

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

let failures = 0
let passed = 0
async function test(name, fn) {
  const t0 = Date.now()
  try {
    await fn()
    const left = leftovers()
    assert.deepEqual(left, [], 'the case left work behind')
    passed++
    console.log(`ok - ${name}${process.env.PSB_TIMES ? ` (${Date.now() - t0} ms)` : ''}`)
  } catch (e) {
    failures++
    console.log(`not ok - ${name}\n  ${(e.stack || String(e)).split('\n').slice(0, 8).join('\n  ')}`)
  }
  // Each case starts clean.
  fs.rmSync(path.join(ROOT, 'run.lock'), { force: true })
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

// ---------- a made-up product in a throwaway git repo ----------

const SLUG = 'example-owner/demo-app'
const ORIGIN = `https://github.com/${SLUG}.git`
const WORKFLOW = '.github/workflows/phone.yml'
const PROJECT = 'ios/DemoApp.xcodeproj'
const FIXDIR = 'api/fixtures'
const RT_ID = 'com.apple.CoreSimulator.SimRuntime.iOS-99-1'
const TY_ID = 'com.apple.CoreSimulator.SimDeviceType.iPhone-99'
const OTHER_TY = 'com.apple.CoreSimulator.SimDeviceType.iPhone-98'
const BUNDLE = 'com.example.demoapp'
const ARGS = ['--stub-day', '-demo.skipWelcome', 'YES']
const iphone = (over = {}) => ({
  workflow: WORKFLOW,
  artifact_pattern: 'demo-shots-*',
  job: 'phone tests',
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
// fixture), c4 (normal, Package.resolved, the default branch's block); s1 off c4 is not on
// main.
function makeRepo() {
  const dir = mk('repo')
  git(dir, ['init', '-q', '-b', 'main'])
  git(dir, ['remote', 'add', 'origin', ORIGIN])
  const commit = (n, files) => {
    writeTree(dir, files)
    git(dir, ['add', '-A'])
    git(dir, ['commit', '-q', '-m', n])
    return git(dir, ['rev-parse', 'HEAD'])
  }
  const evil = { iphone: iphone({ launch: { arguments: ['--evil'], environment: { APP_STUB_EVIL: 'yes' } } }) }
  const good = { iphone: iphone({ launch: { arguments: BRANCH_ARGS, environment: { APP_STUB_AGENDA: { fixture_body: 'agenda.get.json', encoding: 'json' } } } }) }
  const c = []
  c.push(commit('c0', treeAt('c0', { '.linear-project.json': JSON.stringify({ pictures: evil }) })))
  c.push(commit('c1', treeAt('c1', { 'api/other/agenda.json': fixture('/api/agenda', agenda('other')), [`${FIXDIR}/agenda.get.json`]: { link: '../other/agenda.json' } })))
  const moved = Object.fromEntries(Object.entries(treeAt('c2')).map(([k, v]) => [k.replace(`${FIXDIR}/`, 'api/stash/'), v]))
  c.push(commit('c2', { ...moved, [FIXDIR]: { link: 'stash' } }))
  c.push(commit('c3', treeAt('c3', { [`${FIXDIR}/agenda.get.json`]: null })))
  c.push(commit('c4', treeAt('c4', {
    'ios/DemoApp.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved': '{"pins":[],"version":2}\n',
    '.linear-project.json': JSON.stringify({ pictures: good }),
  })))
  git(dir, ['checkout', '-q', '-b', 'side'])
  const s1 = commit('s1', treeAt('s1'))
  git(dir, ['checkout', '-q', 'main'])
  git(dir, ['update-ref', 'refs/remotes/origin/main', c[4]])
  git(dir, ['symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/main'])
  return { dir, c, s1 }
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

// world: { devices, runtimes, types, pressure, procs, ci, shots, appNames, bundleId,
//          buildError, ciError, psError, pressureError, on: { fn: world => ... } }
function stub(w = {}) {
  const world = { devices: [], runtimes: [RT], types: TYPES, pressure: 1, procs: [LAUNCHD, LISTENER], ci: { in_progress: false, runs: [] }, shots: [A, A], appNames: ['DemoApp.app'], bundleId: BUNDLE, ...w }
  const calls = []
  const hook = (fn, args = []) => { calls.push({ fn, args }); world.on?.[fn]?.(world, calls) }
  const own = udid => {
    const d = world.devices.find(x => x.udid === udid)
    if (!d || d.name !== DEVICE_NAME) throw Object.assign(new Error('device_refused: stub'), { code: 'device_refused' })
    return d
  }
  let shotN = 0
  const client = {
    async listDevices() { hook('listDevices'); return structuredClone(world.devices) },
    async listRuntimes() { hook('listRuntimes'); return structuredClone(world.runtimes) },
    async listDeviceTypes() { hook('listDeviceTypes'); return structuredClone(world.types) },
    async create(type, rt) { hook('create', [type, rt]); const d = device({ runtime: rt, deviceType: type }); world.devices.push(d); return d.udid },
    async shutdown(udid) { const d = own(udid); if (d.state === 'Shutdown') return false; hook('shutdown', [udid]); d.state = 'Shutdown'; return true },
    async erase(udid) { const d = own(udid); assert.equal(d.state, 'Shutdown', 'erase needs a shut-down device'); hook('erase', [udid]) },
    async deleteDevice(udid) { own(udid); hook('delete', [udid]); world.devices = world.devices.filter(x => x.udid !== udid) },
    async boot(udid) { const d = own(udid); hook('boot', [udid]); d.state = 'Booted' },
    async install(udid, app) { own(udid); hook('install', [udid, app]); assert.ok(fs.existsSync(path.join(app, 'Info.plist'))) },
    async launch(udid, id, args, settings) { own(udid); hook('launch', [udid, id, args, settings]) },
    async statusBar(udid) { own(udid); hook('statusBar', [udid]) },
    async screenshot(udid, file) { own(udid); hook('screenshot', [udid, file]); fs.writeFileSync(file, world.shots[Math.min(shotN++, world.shots.length - 1)]) },
    async build(o) {
      hook('build', [o])
      if (world.buildError) throw world.buildError
      const p = path.join(o.derivedData, 'Build', 'Products', 'Debug-iphonesimulator')
      fs.mkdirSync(p, { recursive: true })
      for (const n of world.appNames) { fs.mkdirSync(path.join(p, n), { recursive: true }); fs.writeFileSync(path.join(p, n, 'Info.plist'), 'made-up') }
    },
    async bundleId(app) { hook('bundleId', [app]); return world.bundleId },
    async processes() { hook('processes'); if (world.psError) throw world.psError; return structuredClone(world.procs.filter(p => !p.real || alive(p.pid))) },
    async pressure() { hook('pressure'); if (world.pressureError) throw world.pressureError; return world.pressure },
    shutdownSync() { return false },
  }
  const sim = { ...simMod, makeSimulator: opts => { calls.push({ fn: 'makeSimulator', args: [opts.deadline] }); return client } }
  const gh = { ...github, iphoneRunsInProgress: async q => { hook('ci', [q]); if (world.ciError) throw world.ciError; return structuredClone(world.ci) } }
  return { sim, gh, calls, world }
}

let outCount = 0
const freshOut = () => scratchDir({ repo: 'demo-app', issue: `DEMO-${++outCount}` })
const sink = () => { let s = ''; return { write: d => { s += d }, text: () => s } }
const FAST = { settleFirstMs: 0, shotIntervalMs: 0, maxShots: 6, termGraceMs: 150, totalMs: 60_000 }
const ENV = { PATH: process.env.PATH, HOME }

async function takeWith(w, args, { env = ENV, config = CFG, limits = FAST, cwd = repo.dir } = {}) {
  const s = stub(w)
  const stdout = sink()
  const stderr = sink()
  const argv = [...(config ? ['--config', config] : []), ...args]
  const res = await run(argv, { cwd, env, sim: s.sim, github: s.gh, stdout, stderr, limits })
  assert.deepEqual(JSON.parse(stdout.text()), res.result, 'one JSON object is printed')
  return { ...res, calls: s.calls, world: s.world, fns: s.calls.map(c => c.fn), stderr: stderr.text() }
}
const ok = r => {
  assert.equal(r.exitCode, 0, `wanted ok, got ${JSON.stringify(r.result)}`)
  assert.equal(r.result.ok, true)
  assert.equal(typeof r.result.seconds, 'number')
  return r.result
}
const RETRYABLE = ['busy', 'timeout', 'interrupted', 'disk_full', 'boot_failed', 'device_failed', 'install_failed', 'screenshot_failed', 'not_settled']
const failed = (r, code, reason) => {
  assert.equal(r.exitCode, 1)
  assert.equal(r.result.ok, false)
  assert.equal(r.result.code, code, `wanted ${code}, got ${r.result.code}: ${r.result.message}`)
  if (reason !== undefined) assert.equal(r.result.reason, reason)
  assert.equal(r.result.retryable, RETRYABLE.includes(code) || (code === 'build_failed' && r.result.reason === 'packages'), `${code}: retryable`)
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
    failed(r, 'device_refused')
    assert.deepEqual(r.calls, [], `${extra[0]}: nothing ran`)
  }
})

await test('a flag that adds a launch setting is refused; so is any way to ask for a Release build', async () => {
  for (const extra of [['--env', 'APP_STUB_AGENDA=x'], ['--launch-arg', '--real-data'], ['--arg=x'], ['--environment', 'x'], ['--fixture', 'x.json']])
    failed(await takeWith({}, shot(freshOut(), extra)), 'launch_refused')
  for (const extra of [['--configuration', 'Release'], ['--release'], ['-configuration', 'Release'], ['--configuration=Debug']]) {
    const r = await takeWith({}, shot(freshOut(), extra))
    failed(r, 'release_refused')
    assert.deepEqual(r.calls, [])
  }
  // --config is the block override, not a configuration.
  assert.equal(parseArgs(['--config', 'x', '--commit', 'c', '--shot', 'Home', '--out', 'o']).config, 'x')
})

await test('shot names: the fetch tool\'s grammar, three at most, no repeats', async () => {
  failed(await takeWith({}, ['--commit', repo.c[4], '--shot', 'Home.png', '--out', freshOut()]), 'bad_name')
  failed(await takeWith({}, ['--commit', repo.c[4], '--shot', `Home_0_${crypto.randomUUID()}`, '--out', freshOut()]), 'bad_name')
  failed(await takeWith({}, ['--commit', repo.c[4], '--shot', 'x'.repeat(187), '--out', freshOut()]), 'bad_name')
  failed(await takeWith({}, ['--commit', repo.c[4], ...['a', 'b', 'c', 'd'].flatMap(s => ['--shot', s]), '--out', freshOut()]), 'bad_arg')
  failed(await takeWith({}, ['--commit', repo.c[4], '--shot', 'Home', '--shot', 'home', '--out', freshOut()]), 'bad_arg')
  failed(await takeWith({}, ['--commit', repo.c[4], '--shot', 'Home', '--out', freshOut(), '--skip-busy-check']), 'bad_arg')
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

await test('a block launch setting named DYLD_ or SIMCTL_ is refused', async () => {
  for (const name of ['DYLD_INSERT_LIBRARIES', 'SIMCTL_CHILD_X']) {
    const cfg = cfgFile({ launch: { arguments: [], environment: { [name]: '/made-up/lib' } } })
    const r = await takeWith({}, shot(freshOut()), { config: cfg })
    failed(r, 'launch_refused', 'refused_name')
    assert.ok(!has(r, 'build'))
  }
})

// ---------- the commit and the block ----------

await test('a commit that is not on the default branch is refused before any work', async () => {
  const r = await takeWith({}, ['--commit', repo.s1, '--shot', 'Home', '--out', freshOut()])
  failed(r, 'not_on_default_branch')
  assert.deepEqual(r.calls, [])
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

// ---------- a whole run ----------

await test('a pass: a missing device is created with the block\'s type and runtime, erased, booted, and pictured once for every shot', async () => {
  const out = freshOut()
  const r = await takeWith({}, ['--commit', repo.c[4], '--shot', 'Home-Screen', '--shot', 'Day.Empty', '--out', out])
  const res = ok(r)
  const create = r.calls.find(c => c.fn === 'create')
  assert.deepEqual(create.args, [TY_ID, RT_ID])
  assert.equal(res.device_created, true)
  assert.equal(res.udid, r.world.devices[0].udid)
  // The order, every time.
  const order = r.fns.filter(f => ['create', 'build', 'erase', 'boot', 'install', 'statusBar', 'launch', 'screenshot', 'shutdown'].includes(f))
  assert.deepEqual(order, ['create', 'build', 'erase', 'boot', 'install', 'statusBar', 'launch', 'screenshot', 'screenshot', 'shutdown'])
  assert.equal(r.world.devices[0].state, 'Shutdown')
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
  // The pictures: one screenshot recorded under both names, source simulator.
  assert.equal(res.pictures.length, 2)
  assert.deepEqual(res.pictures.map(p => p.picture), ['iphone-Home-Screen-before', 'iphone-Day.Empty-before'])
  assert.equal(res.pictures[0].sha256, res.pictures[1].sha256)
  const back = readRun(out)
  assert.equal(back.tool, 'phone-sim-before')
  for (const p of back.pictures) {
    assert.equal(p.source, 'simulator')
    assert.equal(p.commit, repo.c[4])
    assert.equal(p.device, 'iPhone 99, iOS 99.1')
    assert.equal(p.pixels_sha256, pixels(A))
    assert.equal(p.details.bundle_id, BUNDLE)
    assert.equal(p.details.configuration, 'Debug')
    assert.equal(p.details.status_bar_time, '9:41')
    assert.equal(p.details.clock_from, 'capture_time')
  }
  assert.equal(res.shots_taken, 2)
  assert.deepEqual(Object.keys(res.timings).sort(), ['boot', 'build', 'export', 'install_launch', 'screenshot'])
  // The cache stays, outside git; the export and the app are gone (checked after every case).
  assert.ok(fs.existsSync(path.join(CACHE, 'DerivedData')))
  assert.equal(inWorkTree(path.join(CACHE, 'DerivedData', 'x')), null)
  // Four busy checks, each asking about CI runs of the block's workflow.
  const ci = r.calls.filter(c => c.fn === 'ci')
  assert.equal(ci.length, 4)
  for (const c of ci) {
    assert.equal(c.args[0].workflow, WORKFLOW)
    assert.equal(c.args[0].repoDir, fs.realpathSync(repo.dir))
    assert.equal(typeof c.args[0].deadline, 'number')
  }
  assert.ok(idx(r, 'ci') < idx(r, 'listRuntimes'), 'the start check comes before the device')
  removeScratchDir(out)
})

await test('the tool\'s own device is kept when it fits, and erased before every install', async () => {
  const d = device()
  const w = { devices: [d] }
  for (let i = 0; i < 2; i++) {
    const r = await takeWith(w, shot(freshOut()))
    const res = ok(r)
    assert.equal(res.udid, d.udid)
    assert.equal(res.device_created, false)
    assert.ok(!has(r, 'create') && !has(r, 'delete'))
    assert.deepEqual(r.calls.filter(c => c.fn === 'erase').map(c => c.args[0]), [d.udid])
    assert.ok(idx(r, 'erase') < idx(r, 'install'))
    removeScratchDir(res.dir)
  }
})

await test('a device of another type, an unavailable one, or two of the name are deleted and one is made', async () => {
  for (const devices of [[device({ deviceType: OTHER_TY })], [device({ isAvailable: false })], [device(), device({ state: 'Booted' })]]) {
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

await test('a missing or unavailable runtime, or a missing device type, is refused: nothing is made or built', async () => {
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
    failed(r, code)
    assert.ok(!has(r, 'build'), `${code}: nothing built`)
  }
  // A fixture body naming a path is refused by the block check.
  failed(await takeWith({}, shot(freshOut()), { config: cfgFile({ launch: { arguments: [], environment: { APP_STUB_X: { fixture_body: '../secret.json', encoding: 'json' } } } }) }), 'bad_config')
  const r = await takeWith({}, shot(freshOut()), { config: cfgFile({ project: 'ios/Missing.xcodeproj' }) })
  failed(r, 'project_missing')
  assert.ok(!has(r, 'build'))
})

// ---------- the shared Mac ----------

await test('busy at the start: a CI run, a runner job, a foreign xcodebuild, memory pressure, or no answer; nothing is built or exported', async () => {
  const cases = [
    [{ ci: { in_progress: true, runs: [{ id: 77, status: 'queued' }] } }, 'ci_run'],
    [{ ciError: Object.assign(new Error('x'), { code: 'gh_timeout' }) }, 'ci_unknown'],
    [{ ci: null }, 'ci_unknown'],
    [{ procs: [LAUNCHD, LISTENER, WORKER] }, 'runner_job'],
    [{ procs: [LAUNCHD, proc(4100, '/Applications/Xcode 99.app/Contents/Developer/usr/bin/xcodebuild', 'xcodebuild test -scheme Other')] }, 'xcodebuild'],
    [{ pressure: 2 }, 'memory_pressure'],
    [{ pressure: 4 }, 'memory_pressure'],
    [{ pressureError: Object.assign(new Error('x'), { code: 'probe_failed' }) }, 'pressure_unknown'],
    [{ psError: Object.assign(new Error('x'), { code: 'probe_failed' }) }, 'processes_unknown'],
  ]
  for (const [w, reason] of cases) {
    const r = await takeWith(w, shot(freshOut()))
    const res = failed(r, 'busy', reason)
    assert.equal(res.at, 'start')
    assert.equal(res.retryable, true)
    for (const fn of ['listRuntimes', 'create', 'build', 'boot', 'screenshot']) assert.ok(!has(r, fn), `${reason}: ${fn} did not run`)
  }
  // An idle runner (Runner.Listener) is not busy.
  ok(await takeWith({ procs: [LAUNCHD, LISTENER] }, shot(freshOut())))
})

await test('busy before the build, before the boot and before the screenshot: it stops there, shuts the device down and deletes its work', async () => {
  // A CI run starts once the device is made: the export is done, the build never starts.
  let r = await takeWith({ on: { create: w => { w.ci = { in_progress: true, runs: [{ id: 5, status: 'in_progress' }] } } } }, shot(freshOut()))
  assert.equal(failed(r, 'busy', 'ci_run').at, 'build')
  assert.ok(!has(r, 'build'))
  // Pressure rises during the build: no boot, no install.
  r = await takeWith({ on: { build: w => { w.pressure = 4 } } }, shot(freshOut()))
  assert.equal(failed(r, 'busy', 'memory_pressure').at, 'boot')
  assert.ok(!has(r, 'erase') && !has(r, 'boot') && !has(r, 'install'))
  // A runner job starts after the launch: no screenshot, and the booted device is shut down.
  r = await takeWith({ on: { launch: w => { w.procs = [...w.procs, WORKER] } } }, shot(freshOut()))
  assert.equal(failed(r, 'busy', 'runner_job').at, 'screenshot')
  assert.ok(!has(r, 'screenshot'))
  assert.ok(lastIdx(r, 'shutdown') > idx(r, 'launch'), 'the device was shut down after the stop')
  assert.equal(r.world.devices[0].state, 'Shutdown')
  // A foreign xcodebuild appears after the launch: the same.
  r = await takeWith({ on: { launch: w => { w.procs = [...w.procs, proc(4200, '/usr/bin/xcodebuild')] } } }, shot(freshOut()))
  assert.equal(failed(r, 'busy', 'xcodebuild').at, 'screenshot')
  assert.equal(r.world.devices[0].state, 'Shutdown')
})

await test('one run at a time: a live lock answers busy and is left alone; a dead run\'s lock is taken over', async () => {
  fs.mkdirSync(ROOT, { recursive: true })
  const lock = path.join(ROOT, 'run.lock')
  const mine = JSON.stringify({ pid: process.pid, started: new Date().toISOString(), token: 'made-up' })
  fs.writeFileSync(lock, mine)
  let r = await takeWith({}, shot(freshOut()))
  assert.match(failed(r, 'busy', 'another_run').message, new RegExp(`another run \\(pid ${process.pid}\\) holds`))
  assert.equal(fs.readFileSync(lock, 'utf8'), mine, 'another run\'s lock is not touched')
  assert.ok(!has(r, 'build') && !has(r, 'listDevices'))
  // Older than the overall limit plus an hour: stale even with a live pid.
  fs.writeFileSync(lock, JSON.stringify({ pid: process.pid, started: new Date(Date.now() - 3 * 3600_000).toISOString() }))
  r = await takeWith({}, shot(freshOut()))
  removeScratchDir(ok(r).dir)
  fs.writeFileSync(lock, JSON.stringify({ pid: deadPid, started: new Date().toISOString() }))
  r = await takeWith({}, shot(freshOut()))
  removeScratchDir(ok(r).dir)
  // Directly: the second taker is busy until the first releases.
  const first = takeRunLock(ROOT, 60_000)
  throwsCode(() => takeRunLock(ROOT, 60_000), 'busy', new RegExp(`\\(pid ${process.pid}\\)`))
  first.release()
  takeRunLock(ROOT, 60_000).release()
})

await test('at start it sweeps what a dead run left: its work folder, its app, a booted device, and its own orphan build only', async () => {
  fs.mkdirSync(path.join(CACHE, 'run', 'src'), { recursive: true })
  fs.mkdirSync(path.join(PRODUCTS, 'Old.app'), { recursive: true })
  const booted = device({ state: 'Booted' })
  const spawnNamed = () => {
    const c = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)'], { detached: true, stdio: 'ignore' })
    started.add(c.pid)
    return c.pid
  }
  const orphan = spawnNamed()
  const foreign = spawnNamed()
  const xcb = '/Applications/Xcode 99.app/Contents/Developer/usr/bin/xcodebuild'
  const procs = [LAUNCHD,
    { pid: orphan, pgid: orphan, name: xcb, command: `xcodebuild build -derivedDataPath ${CACHE}/DerivedData -scheme DemoApp`, real: true },
    { pid: foreign, pgid: foreign, name: xcb, command: `xcodebuild build -derivedDataPath ${T}/elsewhere/DerivedData`, real: true }]
  fs.writeFileSync(path.join(CACHE, 'run', 'src', 'left.txt'), 'x')
  let workAtCheck = null
  let r = await takeWith({ devices: [booted], procs, on: { pressure: () => { workAtCheck ??= fs.existsSync(path.join(CACHE, 'run')) } } }, shot(freshOut()))
  assert.equal(workAtCheck, false, 'the dead run\'s work folder is gone before the first busy check')
  // The orphan is killed; the foreign build is not, and makes the run busy.
  assert.ok(await waitDead(orphan), 'the orphan build was killed')
  assert.ok(alive(foreign), 'an xcodebuild building elsewhere is not touched')
  const res = failed(r, 'busy', 'xcodebuild')
  assert.deepEqual(res.pids, [foreign])
  assert.ok(!fs.existsSync(path.join(PRODUCTS, 'Old.app')))
  assert.equal(r.world.devices[0].state, 'Shutdown', 'the leftover booted device was shut down')
  assert.ok(idx(r, 'shutdown') < idx(r, 'pressure'))
  process.kill(foreign, 'SIGKILL')
  // With the foreign build gone, the run passes and reports what it swept.
  fs.mkdirSync(path.join(CACHE, 'run', 'src'), { recursive: true })
  r = await takeWith({}, shot(freshOut()))
  const done = ok(r)
  assert.deepEqual(done.swept.work, ['example-owner__demo-app'])
  removeScratchDir(done.dir)
})

// ---------- the build and the picture ----------

await test('the built app: exactly one .app; an earlier one is cleared before the build; a bad bundle id is refused', async () => {
  fs.mkdirSync(path.join(PRODUCTS, 'Renamed.app'), { recursive: true })
  removeScratchDir(ok(await takeWith({}, shot(freshOut()))).dir)
  // One that appears after the sweep, while the device is set up, is still cleared first.
  removeScratchDir(ok(await takeWith({ on: { listDeviceTypes: () => fs.mkdirSync(path.join(PRODUCTS, 'Stray.app'), { recursive: true }) } }, shot(freshOut()))).dir)
  let r = await takeWith({ appNames: [] }, shot(freshOut()))
  failed(r, 'app_missing')
  r = await takeWith({ appNames: ['DemoApp.app', 'DemoWatch.app'] }, shot(freshOut()))
  failed(r, 'app_ambiguous')
  assert.ok(!has(r, 'install'))
  r = await takeWith({ bundleId: 'com.example.demo;touch x' }, shot(freshOut()))
  failed(r, 'bad_bundle_id')
  assert.ok(!has(r, 'install'))
})

await test('a failed build deletes the work, keeps the cache, and is retryable only for package resolution', async () => {
  const err = reason => Object.assign(new Error('build_failed: made-up'), { code: 'build_failed', extra: { call: 'xcodebuild build', reason } })
  let r = await takeWith({ buildError: err('compile') }, shot(freshOut()))
  failed(r, 'build_failed', 'compile')
  assert.ok(!has(r, 'boot'))
  assert.ok(fs.existsSync(CACHE))
  r = await takeWith({ buildError: err('packages') }, shot(freshOut()))
  assert.equal(failed(r, 'build_failed', 'packages').retryable, true)
  assert.equal(isRetryable('build_failed', 'compile'), false)
  r = await takeWith({ buildError: Object.assign(new Error('timeout: made-up'), { code: 'timeout', extra: { call: 'xcodebuild build', reason: 'step' } }) }, shot(freshOut()))
  assert.equal(failed(r, 'timeout', 'step').call, 'xcodebuild build')
})

await test('the screenshot waits until two in a row match; one that never settles, or is too large, is refused', async () => {
  let r = await takeWith({ shots: [A, B, C, C] }, shot(freshOut()))
  const res = ok(r)
  assert.equal(res.shots_taken, 4)
  assert.equal(readRun(res.dir).pictures[0].pixels_sha256, pixels(C))
  assert.ok(idx(r, 'statusBar') < idx(r, 'screenshot'), 'the status bar is fixed first')
  removeScratchDir(res.dir)
  r = await takeWith({ shots: [A, B, A, B, A, B, A] }, shot(freshOut()))
  assert.equal(failed(r, 'not_settled').shots, 6)
  assert.equal(r.world.devices[0].state, 'Shutdown')
  r = await takeWith({ shots: [png('big', MAX_BYTES + 1)] }, shot(freshOut()))
  assert.match(failed(r, 'file_too_large').message, /the screenshot is \d+ bytes/, 'refused by size before it is read')
  assert.equal(r.world.devices[0].state, 'Shutdown')
})

await test('a reused --out: another tool\'s picture or another commit\'s of the same name is refused before any build', async () => {
  const out = freshOut()
  recordPictures({ dir: out, tool: 'phone-ci-fetch', pictures: [{ name: 'iphone-Home-before', png: B, source: 'ci_screenshots', commit: repo.c[3], clock: '2030-01-01T00:00:00Z', device: 'iPhone 99, iOS 99.1' }] })
  let r = await takeWith({}, ['--commit', repo.c[4], '--shot', 'Home', '--out', out])
  failed(r, 'name_taken')
  assert.deepEqual(r.calls, [])
  removeScratchDir(out)
  const out2 = freshOut()
  removeScratchDir(ok(await takeWith({}, ['--commit', repo.c[4], '--shot', 'Home', '--out', out2])).dir)
  const out3 = freshOut()
  ok(await takeWith({}, ['--commit', repo.c[4], '--shot', 'Home', '--out', out3]))
  r = await takeWith({}, ['--commit', repo.c[0], '--shot', 'Home', '--out', out3])
  failed(r, 'name_taken')
  // The same commit again is a retake.
  removeScratchDir(ok(await takeWith({}, ['--commit', repo.c[4], '--shot', 'Home', '--out', out3])).dir)
})

// ---------- the cache folder ----------

await test('the cache folder: under ~/Library/Caches, no symlink on the way, outside git and cloud storage', async () => {
  const home = (name, setup) => { const h = mk(`homes-${name}`); setup?.(h); return h }
  const okHome = home('ok', h => fs.mkdirSync(path.join(h, 'Library', 'Caches'), { recursive: true }))
  const real = openCache(okHome, 'example-owner__demo-app')
  assert.equal(real, path.join(okHome, 'Library', 'Caches', 'phone-sim-before', 'example-owner__demo-app'))
  assert.equal(fs.statSync(real).mode & 0o777, 0o700)
  const linked = home('linked', h => { fs.mkdirSync(path.join(h, 'Library', 'Caches'), { recursive: true }); fs.symlinkSync(mk('elsewhere-a'), path.join(h, 'Library', 'Caches', 'phone-sim-before')) })
  throwsCode(() => openCache(linked), 'cache_refused', /is a symlink/)
  const moved = home('moved', h => { fs.mkdirSync(path.join(h, 'Library'), { recursive: true }); fs.symlinkSync(mk('elsewhere-c'), path.join(h, 'Library', 'Caches')) })
  throwsCode(() => openCache(moved), 'cache_refused', /leads somewhere else/)
  const cloud = home('cloud', h => { fs.mkdirSync(path.join(h, 'Library', 'CloudStorage', 'Drive'), { recursive: true }); fs.symlinkSync(path.join(h, 'Library', 'CloudStorage', 'Drive'), path.join(h, 'Library', 'Caches')) })
  throwsCode(() => openCache(cloud), 'cache_refused')
  // A home folder that itself lives in cloud storage.
  const cloudHome = home('cloudhome/Library/CloudStorage/Drive/u', h => fs.mkdirSync(path.join(h, 'Library', 'Caches'), { recursive: true }))
  throwsCode(() => openCache(cloudHome), 'cache_refused', /under cloud storage/)
  const sub = home('sub', h => { fs.mkdirSync(path.join(h, 'Library', 'Caches', 'phone-sim-before'), { recursive: true }); fs.symlinkSync(mk('elsewhere-b'), path.join(h, 'Library', 'Caches', 'phone-sim-before', 'example-owner__demo-app')) })
  throwsCode(() => openCache(sub, 'example-owner__demo-app'), 'cache_refused', /is a symlink/)
  const inGit = home('git', h => { fs.mkdirSync(path.join(h, 'Library', 'Caches'), { recursive: true }); git(h, ['init', '-q']) })
  throwsCode(() => openCache(inGit), 'cache_refused')
  throwsCode(() => openCache(home('none')), 'cache_refused')
  throwsCode(() => openCache('relative/home'), 'cache_refused')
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
  process.on('SIGTERM', () => {})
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
    const d = dev(rest[0]); booted(d)
    if (!(d.installed || []).includes(rest[1])) die(4, 'The app is not installed: ' + rest[1])
    d.launched = rest.slice(2); save(); out(rest[1] + ': 4242\\n'); break
  }
  case 'status_bar': { if (rest[1] !== 'override') die(64, 'usage'); const d = dev(rest[0]); booted(d); d.statusBar = rest.slice(2); save(); break }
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
if (st.xcodebuild === 'hang') hang()
else if (st.xcodebuild === 'fail') die(65, 'error: made-up compile failure in App.swift')
else if (st.xcodebuild === 'fail-packages') die(74, 'xcodebuild: error: Could not resolve package dependencies: made-up')
else {
  if (argv[0] !== 'build') die(64, 'fake xcodebuild: only build')
  const takes = new Set(['-project', '-workspace', '-scheme', '-configuration', '-destination', '-derivedDataPath', '-clonedSourcePackagesDirPath'])
  const o = {}
  for (let i = 1; i < argv.length; i++) {
    if (takes.has(argv[i])) o[argv[i]] = argv[++i]
    else if (argv[i] === '-onlyUsePackageVersionsFromResolvedFile') o.pinned = true
    else if (!/^[A-Z_]+=/.test(argv[i])) die(64, 'fake xcodebuild: unknown argument ' + argv[i])
  }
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
  "-A -ww -o pid= -o pgid= -o comm=") cat ${JSON.stringify(path.join(FAKE, 'ps-comm'))} ;;
  "-A -ww -o pid= -o command=") cat ${JSON.stringify(path.join(FAKE, 'ps-command'))} ;;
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
  shots: [A.toString('base64'), A.toString('base64')],
  ...more,
})
const setFake = s => {
  fs.writeFileSync(STATE, JSON.stringify(s))
  fs.writeFileSync(path.join(FAKE, 'ps-comm'), s.procs.map(p => `  ${p.pid}  ${p.pgid} ${p.name}\n`).join(''))
  fs.writeFileSync(path.join(FAKE, 'ps-command'), s.procs.map(p => `  ${p.pid} ${p.command}\n`).join(''))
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

await test('the real layer: every call\'s exact arguments and environment; each change confirmed on the tool\'s own device; settings only from the block', async () => {
  setFake(fakeState())
  const out = freshOut()
  const stdout = sink()
  const r = await run(['--config', CFG, '--commit', repo.c[4], '--shot', 'Home', '--out', out], { cwd: repo.dir, env: PARENT_ENV, sim: simMod, github: noGh, stdout, stderr: sink(), limits: FAST })
  assert.deepEqual(JSON.parse(stdout.text()), r.result)
  assert.equal(r.exitCode, 0, JSON.stringify(r.result))
  const udid = r.result.udid
  const log = readLog()
  const xc = log.filter(l => l.bin === 'xcrun').map(l => l.argv.slice(1))
  const changes = ['create', 'shutdown', 'erase', 'delete', 'boot', 'bootstatus', 'install', 'launch', 'status_bar', 'io']
  const app = path.join(PRODUCTS, 'DemoApp.app')
  assert.deepEqual(xc.filter(a => changes.includes(a[0])), [
    ['create', DEVICE_NAME, TY_ID, RT_ID],
    ['erase', udid],
    ['boot', udid],
    ['bootstatus', udid, '-b'],
    ['install', udid, app],
    ['status_bar', udid, 'override', ...STATUS_BAR_ARGS],
    ['launch', udid, BUNDLE, ...ARGS],
    ['io', udid, 'screenshot', '--type=png', path.join(CACHE, 'run', 'shots', 'shot-1.png')],
    ['io', udid, 'screenshot', '--type=png', path.join(CACHE, 'run', 'shots', 'shot-2.png')],
    ['shutdown', udid],
  ])
  assert.deepEqual(STATUS_BAR_ARGS.slice(0, 2), ['--time', '9:41'])
  // Every call that changes a device follows a fresh list of the devices.
  for (let i = 0; i < xc.length; i++)
    if (changes.includes(xc[i][0]) && xc[i][0] !== 'create' && xc[i][0] !== 'bootstatus') assert.deepEqual(xc[i - 1], ['list', 'devices', '--json'], `${xc[i][0]} was confirmed first`)
  assert.deepEqual(log.filter(l => l.bin === 'xcodebuild').map(l => l.argv), [[
    'build', '-project', path.join(CACHE, 'run', 'src', PROJECT), '-scheme', 'DemoApp', '-configuration', 'Debug',
    '-destination', `platform=iOS Simulator,id=${udid}`, '-derivedDataPath', path.join(CACHE, 'DerivedData'),
    '-clonedSourcePackagesDirPath', path.join(CACHE, 'SourcePackages'), '-onlyUsePackageVersionsFromResolvedFile',
    'CODE_SIGNING_ALLOWED=YES', 'CODE_SIGN_IDENTITY=-',
  ]])
  assert.deepEqual(log.filter(l => l.bin === 'plutil').map(l => l.argv), [['-extract', 'CFBundleIdentifier', 'raw', '-o', '-', path.join(app, 'Info.plist')]])
  // The environments: an allow-list for Xcode, the launch's SIMCTL_CHILD_ names from the
  // block alone, and PATH and LC_ALL for the probes. No key of the parent reaches any child.
  for (const { bin, argv, env } of log.filter(l => l.env)) {
    const text = JSON.stringify(env)
    for (const v of Object.values(SECRETS)) assert.ok(!text.includes(v), `${bin} saw ${v}`)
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
  assert.equal(readRun(out).pictures[0].pixels_sha256, pixels(A))
  removeScratchDir(out)
})

await test('the real layer refuses any change to a device not named pulse-pictures', async () => {
  const other = 'BBBBBBBB-0000-4000-8000-000000000001'
  setFake(fakeState({ devices: { [RT_ID]: [{ udid: other, name: 'Demo-Dev', state: 'Booted', isAvailable: true, deviceTypeIdentifier: TY_ID }] } }))
  const c = simMod.makeSimulator({ env: PARENT_ENV, limits: FAST })
  const file = path.join(mk('shots-x'), 'x.png')
  for (const call of [() => c.shutdown(other), () => c.erase(other), () => c.deleteDevice(other), () => c.boot(other), () => c.install(other, '/made-up/Demo.app'),
    () => c.launch(other, BUNDLE, [], {}), () => c.statusBar(other), () => c.screenshot(other, file)])
    await rejectsCode(call(), 'device_refused')
  await rejectsCode(c.erase('booted'), 'device_refused', /is not a simulator udid/)
  await rejectsCode(c.create('-h', RT_ID), 'device_failed', /not an identifier/)
  const badApp = mk('apps-bad/Demo.app')
  fs.writeFileSync(path.join(badApp, 'Info.plist'), '{"CFBundleIdentifier":"com.example.demo x"}')
  await rejectsCode(c.bundleId(badApp), 'bad_bundle_id')
  await rejectsCode(c.erase('AAAAAAAA-0000-4000-8000-00000000FFFF'), 'device_refused')
  assert.deepEqual([...new Set(readLog().filter(l => l.bin === 'xcrun').map(l => l.argv.slice(1, 2).join(' ')))], ['list'], 'only lists ran')
  assert.equal(c.shutdownSync(other), false)
  assert.equal(readFake().devices[RT_ID][0].state, 'Booted')
  // The launch refuses settings it would not pass, before it runs anything.
  setFake(fakeState())
  for (const s of [{ DYLD_INSERT_LIBRARIES: 'x' }, { SIMCTL_CHILD_X: 'x' }, { 'bad name': 'x' }, { APP_X: 'a\0b' }])
    await rejectsCode(c.launch(other, BUNDLE, [], s), 'launch_refused')
  await rejectsCode(c.launch(other, BUNDLE, ['--real data'], {}), 'launch_refused')
  await rejectsCode(c.launch(other, 'com.example.demo;x', [], {}), 'bad_bundle_id')
  assert.deepEqual(readLog(), [])
})

await test('the real layer: probes, the build\'s flags and failures, a strict fake\'s errors, output that is not JSON', async () => {
  const worker = { pid: 7, pgid: 7, name: '/Users/demo/actions runner two/bin/Runner.Worker', command: '/Users/demo/actions runner two/bin/Runner.Worker spawnclient 1 2' }
  setFake(fakeState({ procs: [worker] }))
  const c = simMod.makeSimulator({ env: PARENT_ENV, limits: FAST })
  assert.deepEqual(await c.processes(), [worker])
  assert.equal(await c.pressure(), 1)
  assert.deepEqual(readLog().map(l => l.argv), [['-A', '-ww', '-o', 'pid=', '-o', 'pgid=', '-o', 'comm='], ['-A', '-ww', '-o', 'pid=', '-o', 'command='], ['-n', 'kern.memorystatus_vm_pressure_level']])
  for (const { env } of readLog()) assert.deepEqual(envNames(env), ['LC_ALL', 'PATH'])
  setFake(fakeState({ pressure: 'warn' }))
  await rejectsCode(c.pressure(), 'probe_failed')
  setFake(fakeState({ garbage: true }))
  await rejectsCode(c.listDevices(), 'device_failed')
  setFake(fakeState())
  await rejectsCode(c.create(TY_ID, 'com.apple.CoreSimulator.SimRuntime.iOS-1-0'), 'device_failed')
  await rejectsCode(c.create('iPhone 99', RT_ID), 'device_failed')
  // Unpinned: no -onlyUsePackageVersionsFromResolvedFile; a workspace is built as one.
  const b = { project: path.join(T, 'p.xcworkspace'), scheme: 'DemoApp', udid: 'AAAAAAAA-0000-4000-8000-000000000001', derivedData: mk('dd-x'), packages: mk('pk-x'), pinned: false }
  setFake(fakeState())
  await c.build(b)
  assert.deepEqual(readLog()[0].argv.slice(0, 3), ['build', '-workspace', b.project])
  assert.ok(!readLog()[0].argv.includes('-onlyUsePackageVersionsFromResolvedFile'))
  setFake(fakeState({ xcodebuild: 'fail' }))
  await assert.rejects(c.build(b), e => e.code === 'build_failed' && e.extra.reason === 'compile')
  setFake(fakeState({ xcodebuild: 'fail-packages' }))
  await assert.rejects(c.build(b), e => e.code === 'build_failed' && e.extra.reason === 'packages')
  // sysctl's folder is added after the parent's PATH; every GIT_* and DYLD_* name is dropped at entry.
  assert.equal(simMod.probeEnv({ PATH: '/a:rel' }).PATH, '/a:/usr/sbin:/sbin')
  assert.equal(simMod.probeEnv({ PATH: '/usr/sbin:/a' }).PATH, '/usr/sbin:/a:/sbin')
  assert.deepEqual(tool.entryEnv({ PATH: 'rel:/b', GIT_DIR: '/x', DYLD_INSERT_LIBRARIES: '/y', KEEP: '1' }), { PATH: '/b', KEEP: '1' })
  const none = simMod.makeSimulator({ env: { PATH: mk('empty-bin'), HOME }, limits: FAST })
  await rejectsCode(none.listDevices(), 'no_xcode')
  await rejectsCode(none.processes(), 'probe_failed')
})

await test('the real layer: a build past its limit is stopped and its whole group killed; at the overall limit nothing starts', async () => {
  setFake(fakeState({ xcodebuild: 'hang' }))
  const c = simMod.makeSimulator({ env: PARENT_ENV, limits: { ...FAST, buildMs: 300 } })
  const b = { project: path.join(T, 'p.xcodeproj'), scheme: 'DemoApp', udid: 'AAAAAAAA-0000-4000-8000-000000000001', derivedData: mk('dd-y'), packages: mk('pk-y'), pinned: true }
  await assert.rejects(c.build(b), e => e.code === 'timeout' && e.extra.reason === 'step' && e.extra.call === 'xcodebuild build')
  endAll()
  const xb = readLog().find(l => l.bin === 'xcodebuild')
  const kid = readLog().find(l => l.child && l.of === xb.pid).child
  assert.ok(await waitDead(xb.pid, 2000), 'xcodebuild was killed')
  assert.ok(await waitDead(kid, 2000), "xcodebuild's child, which ignores TERM, was killed")
  assert.equal(isRetryable('timeout'), true)
  setFake(fakeState())
  const late = simMod.makeSimulator({ env: PARENT_ENV, limits: FAST, deadline: Date.now() - 1 })
  await assert.rejects(late.listDevices(), e => e.code === 'timeout' && e.extra.reason === 'overall' && /not started/.test(e.message))
  assert.deepEqual(readLog(), [])
})

await test('the command: SIGTERM mid-screenshot kills the children, shuts the device down, deletes the work, prints interrupted, exits 143', async () => {
  setFake(fakeState({ hang: 'io' }))
  const out = freshOut()
  const child = spawn(process.execPath, [path.join(HERE, 'phone-sim-before.mjs'), '--config', CFG, '--commit', repo.c[4], '--shot', 'Home', '--out', out],
    { cwd: repo.dir, env: PARENT_ENV, stdio: ['ignore', 'pipe', 'pipe'] })
  started.add(child.pid)
  let text = ''
  child.stdout.on('data', d => { text += d })
  const exited = new Promise(r => child.on('exit', (code, sig) => r(code ?? sig)))
  let io
  for (let t = 0; t < 15000 && !io && child.exitCode === null; t += 25) {
    await sleep(25)
    const l = readLog()
    const s = l.find(x => x.bin === 'xcrun' && x.argv[1] === 'io')
    if (s && l.some(x => x.child && x.of === s.pid)) io = s
  }
  endAll()
  assert.ok(io, `the screenshot started: ${text.slice(0, 600)}`)
  assert.equal(readFake().devices[RT_ID][0].state, 'Booted')
  assert.ok(fs.existsSync(path.join(CACHE, 'run')), 'the work folder exists mid-run')
  child.kill('SIGTERM')
  assert.equal(await exited, 143)
  const res = JSON.parse(text)
  assert.equal(res.code, 'interrupted')
  assert.equal(res.retryable, true)
  assert.equal(typeof res.seconds, 'number')
  const kid = readLog().find(l => l.child && l.of === io.pid).child
  assert.ok(await waitDead(io.pid, 2000), 'simctl was killed')
  assert.ok(await waitDead(kid, 2000), "simctl's child was killed")
  assert.equal(readFake().devices[RT_ID][0].state, 'Shutdown', 'the device was shut down')
  // The four busy checks asked GitHub, through gh, about the block's workflow only, with
  // gh's own allow-list (the token, no other key).
  const gh = readLog().filter(l => l.bin === 'gh')
  assert.equal(gh.length, 20)
  for (const { argv, env } of gh) {
    assert.match(argv.at(-1), /^repos\/example-owner\/demo-app\/actions\/workflows\/phone\.yml\/runs\?status=[a-z_]+&per_page=100$/)
    assert.equal(env.GH_TOKEN, SECRETS.GH_TOKEN)
    assert.ok(!JSON.stringify(env).includes(SECRETS.DEMO_API_KEY))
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
