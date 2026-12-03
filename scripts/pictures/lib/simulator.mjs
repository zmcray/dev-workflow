// Picture tools: every call the iPhone simulator tool makes to `xcrun simctl`, `xcodebuild`,
// `plutil`, `ps` and `sysctl` (Picture taking plan, "iPhone before from a simulator (U4)").
// The tool's tests replace makeSimulator with a stub; everything else here is the real thing,
// and its own tests run it against fake binaries on PATH.
//
// THE DEVICE. The tool owns one simulator, named DEVICE_NAME. Every call that changes a
// device (shutdown, erase, delete, boot, install, launch, status bar, screenshot) first lists
// the devices and refuses (device_refused) unless the udid it was handed is listed with that
// exact name, so no caller of this file can shut down, erase or picture any other simulator.
// What it does not do: nothing stops a person or another program from naming a device
// DEVICE_NAME; such a device is treated as the tool's own.
//
// WHAT THE CHILDREN GET. xcrun and xcodebuild get an environment built from an allow-list:
// PATH (absolute entries only) and, when the parent has them, HOME, TMPDIR, DEVELOPER_DIR,
// LANG, LC_ALL, LC_CTYPE, USER and LOGNAME. No token, key or other setting of the parent
// shell reaches them. `simctl launch` passes the app every variable its own environment holds
// as SIMCTL_CHILD_<NAME>: only launch() adds such names, from the settings it is handed, so
// no other call carries one. ps, sysctl and plutil get PATH (with /usr/sbin and /sbin added
// at its end) and LC_ALL=C only.
//
// HOW THEY RUN. Each child starts from an argument list with no shell, in its own process
// group, and stops at its own timeout or the caller's overall deadline, whichever comes first.
// When it ends, pass or fail, its group gets TERM, then KILL after a grace period, so the
// compilers and services xcodebuild starts in its group go with it. A child that leaves its
// group (the simulator's own services, which launchd starts) is not touched. A signal
// handler calls killAllChildren().
//
// Exports:
//   DEVICE_NAME, CONFIGURATION, SIGNING, STATUS_BAR_ARGS, DEFAULT_LIMITS
//   xcodeEnv(parent) / probeEnv(parent)       the environments described above
//   resolvedFileOf(project)                    where Xcode keeps a project's Package.resolved
//   makeSimulator({ env, limits, deadline }) -> { listDevices, listRuntimes, listDeviceTypes,
//     create, shutdown, erase, deleteDevice, boot, install, launch, statusBar, screenshot,
//     build, bundleId, processes, pressure, shutdownSync }
//   killAllChildren()                          for a signal handler
//
// Error codes: device_refused, device_failed, boot_failed, install_failed, launch_failed,
// screenshot_failed, build_failed (reason compile or packages), launch_refused,
// bad_bundle_id, app_unreadable, probe_failed, no_xcode, disk_full, timeout (reason step or
// overall). Every error carries `call`.

import { spawn, spawnSync } from 'node:child_process'
import os from 'node:os'
import path from 'node:path'
import { absolutePath, cleanEnv } from './github.mjs'

export const DEVICE_NAME = 'pulse-pictures'
// The tool builds Debug only: there is no way to ask for another configuration.
export const CONFIGURATION = 'Debug'
// An ad-hoc signature, as CI builds for the simulator.
export const SIGNING = Object.freeze(['CODE_SIGNING_ALLOWED=YES', 'CODE_SIGN_IDENTITY=-'])
// A fixed status bar, so two pictures differ only where the app does.
export const STATUS_BAR_ARGS = Object.freeze([
  '--time', '9:41', '--dataNetwork', 'wifi', '--wifiMode', 'active', '--wifiBars', '3',
  '--cellularMode', 'active', '--cellularBars', '4', '--operatorName', '',
  '--batteryState', 'charged', '--batteryLevel', '100',
])
// listMs: a simctl list (under a second). simctlMs: create, shutdown, erase, delete, launch,
// status bar, screenshot (seconds). bootMs: boot and wait for it (a cold boot takes about a
// minute). installMs: one install. buildMs: one xcodebuild (a cold build with package clones
// takes many minutes). probeMs: ps, sysctl, plutil. termGraceMs: TERM before KILL.
export const DEFAULT_LIMITS = Object.freeze({
  listMs: 30_000, simctlMs: 60_000, bootMs: 240_000, installMs: 180_000, buildMs: 30 * 60_000, probeMs: 15_000, termGraceMs: 3000,
})

const XCODE_ENV_PASS = Object.freeze(['HOME', 'TMPDIR', 'DEVELOPER_DIR', 'LANG', 'LC_ALL', 'LC_CTYPE', 'USER', 'LOGNAME'])
const UDID = /^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$/
const SIM_ID = /^com\.apple\.CoreSimulator\.Sim(?:Runtime|DeviceType)\.[A-Za-z0-9._-]{1,100}$/
export const BUNDLE_ID = /^(?=.{3,155}$)[A-Za-z0-9][A-Za-z0-9-]*(?:\.[A-Za-z0-9][A-Za-z0-9-]*)+$/
const ENV_NAME = /^[A-Z][A-Z0-9_]{0,99}$/
const REFUSED_ENV = /^(?:DYLD_|SIMCTL_)/
const LAUNCH_ARG = /^[A-Za-z0-9._:=+-]{1,200}$/
// A launch value is built from a fixture body; past this the environment block gets tight.
const MAX_LAUNCH_VALUE = 512 * 1024
const MAX_STDOUT = 32 * 1024 * 1024
const TAIL = 8000
const DISK_WORDS = /no space left on device|ENOSPC|disk quota exceeded|not enough disk space/i
const PACKAGE_WORDS = /could not resolve package|resolving package dependencies failed|failed to clone|unable to access 'https|could not fetch|package resolution failed|the network connection was lost|could not connect to the server/i

const refuse = (code, message, extra) => Object.assign(new Error(message), { code, ...(extra ? { extra } : {}) })
const sleep = ms => new Promise(r => setTimeout(r, ms))

// ---------- environments ----------

export function xcodeEnv(parent) {
  const env = { PATH: absolutePath(parent.PATH) }
  for (const name of XCODE_ENV_PASS) if (typeof parent[name] === 'string' && parent[name] !== '') env[name] = parent[name]
  env.HOME ??= os.homedir()
  return env
}

// sysctl lives in /usr/sbin, which a short PATH may leave out: it is added after the
// parent's entries.
export function probeEnv(parent) {
  const entries = absolutePath(parent.PATH).split(':')
  for (const dir of ['/usr/sbin', '/sbin']) if (!entries.includes(dir)) entries.push(dir)
  return { PATH: entries.join(':'), LC_ALL: 'C' }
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

// For a signal handler: KILL every child group at once.
export function killAllChildren() {
  for (const pgid of live) try { process.kill(-pgid, 'SIGKILL') } catch {}
}

// Runs one child from an argument list, no shell, in its own group. Resolves its standard
// output (or only its last characters when tailOnly). Fails with `code` on a non-zero exit.
async function runChild(cmd, args, { env, timeoutMs, termGraceMs, deadline, call, code, missing = 'no_xcode', tailOnly = false }) {
  const fail = (c, words, more = {}) => refuse(c, `${c}: ${call}${words}`, { call, ...more })
  const left = deadline ? deadline - Date.now() : Infinity
  if (left <= 0) throw fail('timeout', ': not started, the run is past its overall limit', { reason: 'overall' })
  const byDeadline = left < timeoutMs
  const limit = Math.min(timeoutMs, left)
  const child = spawn(cmd, args, { env, stdio: ['ignore', 'pipe', 'pipe'], detached: true })
  if (child.pid) live.add(child.pid)
  const out = []
  let outBytes = 0
  let tooMuch = false
  let tail = ''
  child.stdout.on('data', d => {
    if (tailOnly) {
      tail = (tail + d).slice(-TAIL)
      return
    }
    outBytes += d.length
    if (outBytes > MAX_STDOUT) {
      tooMuch = true
      try { process.kill(-child.pid, 'SIGKILL') } catch {}
    } else out.push(d)
  })
  child.stderr.on('data', d => { tail = (tail + d).slice(-TAIL) })
  let timer
  try {
    await new Promise((resolve, reject) => {
      timer = setTimeout(() => reject(byDeadline
        ? fail('timeout', ': stopped at the run\'s overall limit', { reason: 'overall' })
        : fail('timeout', ` took over ${Math.round(limit / 100) / 10} s`, { reason: 'step' })), limit)
      child.on('error', e => reject(e.code === 'ENOENT'
        ? fail(missing, `: ${cmd} is not on PATH`)
        : fail(code, `: ${e.message}`)))
      child.on('close', (status, signal) => {
        if (tooMuch) return reject(fail(code, ` wrote over ${MAX_STDOUT} bytes`))
        if (status === 0) return resolve()
        const words = tail.trim().split('\n').slice(-6).join(' | ').slice(-1500)
        if (DISK_WORDS.test(tail)) return reject(fail('disk_full', ` ran out of disk space: ${words}`))
        const more = { exit: status ?? signal }
        if (code === 'build_failed') more.reason = PACKAGE_WORDS.test(tail) ? 'packages' : 'compile'
        reject(fail(code, ` exited ${status ?? signal}: ${words}`, more))
      })
    })
  } finally {
    clearTimeout(timer)
    child.stdout.destroy()
    child.stderr.destroy()
    // Anything it left behind in its group goes too.
    await endGroup(child.pid, termGraceMs)
  }
  return tailOnly ? tail : Buffer.concat(out).toString('utf8')
}

// ---------- what simctl says ----------

const str = v => (typeof v === 'string' ? v : null)

function parseJson(text, call) {
  try {
    return JSON.parse(text)
  } catch {
    throw refuse('device_failed', `device_failed: ${call} did not answer with JSON`, { call })
  }
}

// Where Xcode keeps the package versions it resolved for a project or workspace.
export function resolvedFileOf(project) {
  return project.endsWith('.xcworkspace')
    ? path.join(project, 'xcshareddata', 'swiftpm', 'Package.resolved')
    : path.join(project, 'project.xcworkspace', 'xcshareddata', 'swiftpm', 'Package.resolved')
}

// ---------- the client ----------

export function makeSimulator({ env = process.env, limits = {}, deadline } = {}) {
  const L = { ...DEFAULT_LIMITS, ...limits }
  const parent = cleanEnv(env)
  const xenv = xcodeEnv(parent)
  const penv = probeEnv(parent)
  const base = { termGraceMs: L.termGraceMs, deadline }

  const simctl = (args, { ms = L.simctlMs, code = 'device_failed', childEnv = xenv } = {}) =>
    runChild('xcrun', ['simctl', ...args], { ...base, env: childEnv, timeoutMs: ms, call: `simctl ${args.slice(0, 2).join(' ')}`, code })

  async function listJson(kind) {
    const call = `simctl list ${kind}`
    return parseJson(await simctl(['list', kind, '--json'], { ms: L.listMs }), call)
  }

  // Every device, flattened: [{ udid, name, state, runtime, deviceType, isAvailable }].
  async function listDevices() {
    const j = await listJson('devices')
    if (!j || typeof j.devices !== 'object' || !j.devices) throw refuse('device_failed', 'device_failed: simctl list devices answered without devices', { call: 'simctl list devices' })
    const out = []
    for (const [runtime, devs] of Object.entries(j.devices)) {
      if (!Array.isArray(devs)) continue
      for (const d of devs) {
        if (!d || typeof d.udid !== 'string' || typeof d.name !== 'string') continue
        out.push({ udid: d.udid, name: d.name, state: str(d.state), runtime, deviceType: str(d.deviceTypeIdentifier), isAvailable: d.isAvailable === true })
      }
    }
    return out
  }

  // The device behind udid, refused unless it carries the tool's exact name.
  async function own(udid, what) {
    if (typeof udid !== 'string' || !UDID.test(udid)) throw refuse('device_refused', `device_refused: ${what}: "${String(udid).slice(0, 60)}" is not a simulator udid`, { call: `simctl ${what}` })
    const found = (await listDevices()).filter(d => d.udid === udid)
    if (found.length !== 1 || found[0].name !== DEVICE_NAME)
      throw refuse('device_refused', `device_refused: ${what}: ${udid} is not the tool's own simulator (${DEVICE_NAME}); no other device is touched`, { call: `simctl ${what}` })
    return found[0]
  }

  return {
    listDevices,
    // [{ identifier, name, version, platform, isAvailable, supportedDeviceTypes: [id] | null }]
    async listRuntimes() {
      const j = await listJson('runtimes')
      return (Array.isArray(j?.runtimes) ? j.runtimes : []).filter(r => r && typeof r.identifier === 'string').map(r => ({
        identifier: r.identifier, name: str(r.name), version: str(r.version), platform: str(r.platform), isAvailable: r.isAvailable === true,
        supportedDeviceTypes: Array.isArray(r.supportedDeviceTypes) ? r.supportedDeviceTypes.map(t => t?.identifier).filter(t => typeof t === 'string') : null,
      }))
    },
    // [{ identifier, name }]
    async listDeviceTypes() {
      const j = await listJson('devicetypes')
      return (Array.isArray(j?.devicetypes) ? j.devicetypes : []).filter(t => t && typeof t.identifier === 'string').map(t => ({ identifier: t.identifier, name: str(t.name) }))
    },
    // Creates the tool's device with a device type and runtime identifier; returns its udid.
    async create(deviceType, runtime) {
      if (!SIM_ID.test(deviceType) || !SIM_ID.test(runtime)) throw refuse('device_failed', 'device_failed: simctl create: a device type or runtime that is not an identifier', { call: 'simctl create' })
      const udid = (await simctl(['create', DEVICE_NAME, deviceType, runtime])).trim()
      if (!UDID.test(udid)) throw refuse('device_failed', 'device_failed: simctl create did not answer with a udid', { call: 'simctl create' })
      return udid
    },
    // Shuts the tool's device down unless it already is. Returns whether it called shutdown.
    async shutdown(udid) {
      const d = await own(udid, 'shutdown')
      if (d.state === 'Shutdown') return false
      await simctl(['shutdown', udid])
      return true
    },
    async erase(udid) {
      await own(udid, 'erase')
      await simctl(['erase', udid])
    },
    async deleteDevice(udid) {
      await own(udid, 'delete')
      await simctl(['delete', udid])
    },
    // Boots the device and waits until it has finished booting.
    async boot(udid) {
      await own(udid, 'boot')
      await simctl(['boot', udid], { code: 'boot_failed' })
      await simctl(['bootstatus', udid, '-b'], { ms: L.bootMs, code: 'boot_failed' })
    },
    async install(udid, app) {
      if (typeof app !== 'string' || !path.isAbsolute(app)) throw refuse('install_failed', 'install_failed: the app path is not absolute', { call: 'simctl install' })
      await own(udid, 'install')
      await simctl(['install', udid, app], { ms: L.installMs, code: 'install_failed' })
    },
    // Launches the app with these arguments and settings, each passed to it as
    // SIMCTL_CHILD_<NAME> in simctl's own environment.
    async launch(udid, bundleId, args, settings) {
      if (typeof bundleId !== 'string' || !BUNDLE_ID.test(bundleId)) throw refuse('bad_bundle_id', 'bad_bundle_id: not a plain reverse-DNS bundle id', { call: 'simctl launch' })
      if (!Array.isArray(args) || args.some(a => typeof a !== 'string' || !LAUNCH_ARG.test(a)))
        throw refuse('launch_refused', 'launch_refused: a launch argument that is not plain', { call: 'simctl launch' })
      const childEnv = { ...xenv }
      for (const [name, value] of Object.entries(settings ?? {})) {
        if (!ENV_NAME.test(name) || REFUSED_ENV.test(name)) throw refuse('launch_refused', `launch_refused: ${name.slice(0, 100)} is not a launch setting the tool passes`, { call: 'simctl launch' })
        if (typeof value !== 'string' || value.length > MAX_LAUNCH_VALUE || value.includes('\0'))
          throw refuse('launch_refused', `launch_refused: the value of ${name} is not a string of at most ${MAX_LAUNCH_VALUE} characters`, { call: 'simctl launch' })
        childEnv[`SIMCTL_CHILD_${name}`] = value
      }
      await own(udid, 'launch')
      await simctl(['launch', udid, bundleId, ...args], { code: 'launch_failed', childEnv })
    },
    async statusBar(udid) {
      await own(udid, 'status_bar')
      await simctl(['status_bar', udid, 'override', ...STATUS_BAR_ARGS])
    },
    async screenshot(udid, file) {
      if (typeof file !== 'string' || !path.isAbsolute(file)) throw refuse('screenshot_failed', 'screenshot_failed: the file path is not absolute', { call: 'simctl io' })
      await own(udid, 'io screenshot')
      await simctl(['io', udid, 'screenshot', '--type=png', file], { code: 'screenshot_failed' })
    },
    // One Debug build for the simulator, ad-hoc signed. project: an absolute .xcodeproj or
    // .xcworkspace. pinned: hold package versions to the project's Package.resolved.
    async build({ project, scheme, udid, derivedData, packages, pinned }) {
      for (const p of [project, derivedData, packages]) if (typeof p !== 'string' || !path.isAbsolute(p)) throw refuse('build_failed', 'build_failed: a path that is not absolute', { call: 'xcodebuild build', reason: 'compile' })
      if (!UDID.test(udid ?? '')) throw refuse('device_refused', 'device_refused: xcodebuild: not a simulator udid', { call: 'xcodebuild build' })
      const args = [
        'build',
        project.endsWith('.xcworkspace') ? '-workspace' : '-project', project,
        '-scheme', scheme,
        '-configuration', CONFIGURATION,
        '-destination', `platform=iOS Simulator,id=${udid}`,
        '-derivedDataPath', derivedData,
        '-clonedSourcePackagesDirPath', packages,
        ...(pinned ? ['-onlyUsePackageVersionsFromResolvedFile'] : []),
        ...SIGNING,
      ]
      return runChild('xcodebuild', args, { ...base, env: xenv, timeoutMs: L.buildMs, call: 'xcodebuild build', code: 'build_failed', tailOnly: true })
    },
    // The app's bundle id from its Info.plist, refused unless it is plain reverse-DNS.
    async bundleId(app) {
      const plist = path.join(app, 'Info.plist')
      const out = (await runChild('plutil', ['-extract', 'CFBundleIdentifier', 'raw', '-o', '-', plist], { ...base, env: penv, timeoutMs: L.probeMs, call: 'plutil', code: 'app_unreadable', missing: 'app_unreadable' })).trim()
      if (!BUNDLE_ID.test(out)) throw refuse('bad_bundle_id', `bad_bundle_id: the app's CFBundleIdentifier is not a plain reverse-DNS id`, { call: 'plutil' })
      return out
    },
    // Every process: [{ pid, pgid, name, command }], name being the executable's path.
    async processes() {
      const probe = (cols, call) => runChild('ps', ['-A', '-ww', '-o', 'pid=', ...cols], { ...base, env: penv, timeoutMs: L.probeMs, call, code: 'probe_failed', missing: 'probe_failed' })
      const names = await probe(['-o', 'pgid=', '-o', 'comm='], 'ps comm')
      const commands = await probe(['-o', 'command='], 'ps command')
      const cmdOf = new Map()
      for (const line of commands.split('\n')) {
        const m = /^\s*(\d+)\s+(.*)$/.exec(line)
        if (m) cmdOf.set(Number(m[1]), m[2])
      }
      const out = []
      for (const line of names.split('\n')) {
        const m = /^\s*(\d+)\s+(\d+)\s+(.+)$/.exec(line)
        if (m) out.push({ pid: Number(m[1]), pgid: Number(m[2]), name: m[3].trim(), command: cmdOf.get(Number(m[1])) ?? '' })
      }
      if (!out.length) throw refuse('probe_failed', 'probe_failed: ps listed no processes', { call: 'ps comm' })
      return out
    },
    // The kernel's memory pressure level: 1 normal, 2 warning, 4 critical.
    async pressure() {
      const out = (await runChild('sysctl', ['-n', 'kern.memorystatus_vm_pressure_level'], { ...base, env: penv, timeoutMs: L.probeMs, call: 'sysctl', code: 'probe_failed', missing: 'probe_failed' })).trim()
      if (!/^\d{1,3}$/.test(out)) throw refuse('probe_failed', 'probe_failed: sysctl did not answer with a level', { call: 'sysctl' })
      return Number(out)
    },
    // For a signal handler: shuts the tool's device down, synchronously, if it carries the
    // tool's name and is not shut down already. Returns whether it called shutdown.
    shutdownSync(udid) {
      if (typeof udid !== 'string' || !UDID.test(udid)) return false
      const list = spawnSync('xcrun', ['simctl', 'list', 'devices', '--json'], { env: xenv, encoding: 'utf8', timeout: L.listMs, maxBuffer: MAX_STDOUT })
      let j
      try {
        j = JSON.parse(list.stdout)
      } catch {
        return false
      }
      const found = Object.values(j?.devices ?? {}).flat().filter(d => d?.udid === udid)
      if (found.length !== 1 || found[0].name !== DEVICE_NAME || found[0].state === 'Shutdown') return false
      spawnSync('xcrun', ['simctl', 'shutdown', udid], { env: xenv, encoding: 'utf8', timeout: L.simctlMs })
      return true
    },
  }
}
