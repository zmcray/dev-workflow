#!/usr/bin/env node
// Web capture: a before and an after picture of one web screen, from practice data only
// (Picture taking plan, "Web capture (U2)", D3, D8, D10, D11, D13). Run it from a product
// repo's root:
//
//   node web-capture.mjs --before <commit> --after <commit> --path /inbox [--width 1280|390]
//        [--click <selector>]... (three at most) [--no-before] [--name <name>]
//        --out $TMPDIR/pictures/<repo>/<issue> [--config <file>]
//
// Other scripts call it as a child process and read the one JSON object it prints:
// { ok: true, ... } or { ok: false, code, message }. Exit 0 or 1; 128 plus the signal's number
// when stopped by a signal ({ ok: false, code: "interrupted" }).
//
// WHAT IT TRUSTS. The commits pictured are run: their install and serve commands, and the
// code those load, run as the user, with the user's files and network. Use it only for commits
// as trusted as the owner's own code: a builder's own change, or the default branch. The
// guards below keep practice data in and the shell's keys out; none of them is a sandbox.
//
// What each guard does, and does not do:
//   - The pictures block is read from origin/<default branch>, never the working tree or the
//     commits pictured, so a change cannot widen its own rules. --config reads a file outside
//     any git work tree instead, for the tools' own checks only.
//   - Each commit is exported with git archive into a fresh folder under $TMPDIR. Every .env*
//     file (any letter case) and every symlink that leads outside the export is deleted. Files
//     outside the export stay readable to the code that runs.
//   - Install and serve get only PATH (absolute entries), a scratch HOME and NODE_ENV, plus the
//     npm cache folder (install) or PORT (serve): no variable of the parent shell reaches them.
//     The install runs with --ignore-scripts --prefer-offline, so packages' own scripts do not
//     run; npm may still reach its registry.
//   - The server is started by the tool, in its own process group, on 127.0.0.1 and a free
//     port. Before the page opens, the tool confirms that the port's listener belongs to that
//     group, and that no other address of the machine answers on the port. It never attaches
//     to a server it did not start. Install, server and browser groups are ended (TERM, then
//     KILL) when the capture ends, pass, fail or signal.
//   - The browser's rules govern the browser only. Every request the page makes is paused and
//     answered from fixtures (under api_prefix), let through to the tool's own origin, let
//     through to an allow_hosts host over https as a GET with any Cookie header it shows
//     dropped, or refused, stopping the capture. Host names resolve to nothing but the allowed
//     ones; an address written as a number, loopback included, can be reached.
//   - A WebSocket cannot be paused: one to another origin or loopback port stops the capture
//     with refused_host, but its opening handshake may reach that address first.
//     The profile starts empty; a cookie an allowed host sets during the capture can be sent
//     back to it.
//
// It refuses before starting anything: any way to attach to a running server (--url, --port,
// --host, ...), a path that is not a plain path from /, more than three clicks or a selector
// outside letters, digits, spaces and #.-_[]=":>, a width other than 1280 or 390, an output
// folder the scratch rules refuse, a picture name an earlier, different recipe holds, a
// folder that is not the repo's root, a repo with no pictures.web block (cannot_open), the
// check_app route (not built), and an install or serve command that names supabase or docker.
//
// Error codes: bad_arg, attach_refused, bad_path, bad_click, bad_width, bad_name, name_taken,
// check_app, refused_command, install_failed, serve_failed, serve_exposed, refused_host,
// fixture_missing, click_missing, interrupted; those of lib/config.mjs, lib/export.mjs
// (bad_commit, export_failed, not_repo_root, symlink_refused), lib/fixtures.mjs,
// lib/browser.mjs (no_browser, browser_failed, capture_failed), lib/scratch.mjs and
// lib/manifest.mjs.

import { spawn, spawnSync } from 'node:child_process'
import crypto from 'node:crypto'
import fs from 'node:fs'
import net from 'node:net'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { readPicturesConfig, webSettings, WEB_WIDTHS } from './lib/config.mjs'
import { exportCommit, insideExport, lockfileIds, requireRepoRoot, resolveCommit, treeHas } from './lib/export.mjs'
import { makeAnswerer, readFixtures, routeOf } from './lib/fixtures.mjs'
import { readRun, recordPictures } from './lib/manifest.mjs'
import { MAX_SIDE } from './lib/png.mjs'
import { checkOutputDir } from './lib/scratch.mjs'

const TOOL = 'web-capture'
const HOST = '127.0.0.1'
const MAX_CLICKS = 3
const VIEWPORT = { 1280: { height: 800, scale: 1 }, 390: { height: 844, scale: 2 } }
const INSTALL_FLAGS = ['--ignore-scripts', '--prefer-offline']
// lib/manifest.mjs refuses details longer than this as JSON (its MAX_DETAILS).
const MAX_DETAILS = 4096
// termGraceMs: how long a process group gets after TERM before KILL.
const DEFAULT_LIMITS = { installMs: 10 * 60_000, serveMs: 60_000, settleMs: 30_000, captureMs: 3 * 60_000, termGraceMs: 3000 }
let termGraceMs = DEFAULT_LIMITS.termGraceMs
const WORK_DIR = /^web-capture-[A-Za-z0-9]{6}$/
const OWNER = 'owner.json'
const STALE_UNOWNED_MS = 24 * 60 * 60 * 1000

const ATTACH_FLAGS = new Set(['url', 'port', 'host', 'attach', 'base-url', 'server', 'origin', 'cdp', 'ws-endpoint', 'remote-debugging-port', 'browser-url'])
const VALUE_FLAGS = new Set(['before', 'after', 'path', 'width', 'click', 'out', 'config', 'name'])
const BOOL_FLAGS = new Set(['no-before'])
const PATH = /^\/[A-Za-z0-9._~%/?=&+,:@-]*$/
const SELECTOR = /^[A-Za-z0-9 #.\-_[\]=":>]+$/
const NAME = /^[A-Za-z0-9][A-Za-z0-9._-]{0,150}$/
const REFUSED_WORDS = /supabase|docker/i

const refuse = (code, message) => Object.assign(new Error(message), { code })
const sleep = ms => new Promise(r => setTimeout(r, ms))

// ---------- arguments ----------

export function parseArgs(argv) {
  // Any way to attach to a running server is refused first, whatever else is passed.
  for (const a of argv) {
    const m = /^--([a-z-]+)(?:=|$)/.exec(a)
    if (m && ATTACH_FLAGS.has(m[1]))
      throw refuse('attach_refused', `attach_refused: --${m[1]}: the tool starts its own server from fixtures and never attaches to a running one`)
  }
  const o = { clicks: [], noBefore: false }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    const m = /^--([a-z-]+)(?:=([\s\S]*))?$/.exec(a)
    if (!m) throw refuse('bad_arg', `bad_arg: unexpected argument "${a}"`)
    const [, flag, inline] = m
    if (BOOL_FLAGS.has(flag)) {
      if (inline !== undefined) throw refuse('bad_arg', `bad_arg: --${flag} takes no value`)
      o.noBefore = true
      continue
    }
    if (!VALUE_FLAGS.has(flag)) throw refuse('bad_arg', `bad_arg: unknown flag --${flag}`)
    let value = inline
    if (value === undefined) {
      if (i + 1 >= argv.length) throw refuse('bad_arg', `bad_arg: --${flag} needs a value`)
      value = argv[++i]
    }
    if (flag === 'click') o.clicks.push(value)
    else if (o[flag] !== undefined) throw refuse('bad_arg', `bad_arg: --${flag} given twice`)
    else o[flag] = value
  }
  if (!o.out) throw refuse('bad_arg', 'bad_arg: --out <scratch folder> is required')
  if (!o.after) throw refuse('bad_arg', 'bad_arg: --after <commit> is required')
  if (o.noBefore && o.before !== undefined) throw refuse('bad_arg', 'bad_arg: give --before or --no-before, not both')
  if (!o.noBefore && o.before === undefined) throw refuse('bad_arg', 'bad_arg: give --before <commit>, or --no-before for a new screen')
  if (o.path === undefined) throw refuse('bad_path', 'bad_path: --path is required')
  if (o.path.length > 500 || !PATH.test(o.path) || o.path.includes('//'))
    throw refuse('bad_path', `bad_path: "${o.path}" is not a plain path that starts with / (no scheme, no host, no //)`)
  if (o.clicks.length > MAX_CLICKS) throw refuse('bad_click', `bad_click: ${o.clicks.length} clicks; ${MAX_CLICKS} at most`)
  for (const s of o.clicks)
    if (s.length > 200 || !SELECTOR.test(s)) throw refuse('bad_click', `bad_click: selector ${JSON.stringify(s)} holds characters outside letters, digits, spaces and #.-_[]=":>`)
  if (o.width !== undefined) {
    if (!/^\d+$/.test(o.width) || !WEB_WIDTHS.includes(Number(o.width))) throw refuse('bad_width', `bad_width: ${o.width}; the width is 1280 or 390`)
    o.width = Number(o.width)
  }
  if (o.name !== undefined && !NAME.test(o.name)) throw refuse('bad_name', `bad_name: "${o.name}" is not a plain name (letters, digits, dot, dash, underscore)`)
  return o
}

const slug = p => p.replace(/[^A-Za-z0-9]+/g, '-').replace(/^-+|-+$/g, '').toLowerCase().slice(0, 100) || 'root'

// The recipe's id: path, width and clicks. Two captures with the same id picture the same state.
export const recipeId = ({ path: p, width, clicks }) => crypto.createHash('sha256').update(JSON.stringify([p, width, clicks])).digest('hex').slice(0, 12)

// ---------- environment ----------

// PATH with only absolute entries: a relative one would resolve inside the export.
export function absolutePath(pathVar) {
  return (pathVar ?? '').split(':').filter(p => p.startsWith('/')).join(':') || '/usr/bin:/bin'
}

function baseEnv(env, home) {
  return { PATH: absolutePath(env.PATH), HOME: home, NODE_ENV: 'development' }
}

// ---------- process groups ----------

// Every group the tool started and has not ended yet, and the work folders it made. A signal
// ends them all.
const live = { groups: new Set(), dirs: new Set() }

const groupAlive = pgid => {
  try {
    process.kill(-pgid, 0)
    return true
  } catch {
    return false
  }
}

function killGroup(pgid, signal) {
  try {
    process.kill(-pgid, signal)
  } catch {}
}

// TERM to the whole group, then KILL once the grace period (3 s) passes, whatever its first
// process did.
async function endGroup(pgid) {
  if (!pgid) return
  if (groupAlive(pgid)) {
    killGroup(pgid, 'SIGTERM')
    for (const end = Date.now() + termGraceMs; Date.now() < end && groupAlive(pgid);) await sleep(50)
    if (groupAlive(pgid)) killGroup(pgid, 'SIGKILL')
    for (let i = 0; i < 20 && groupAlive(pgid); i++) await sleep(50)
  }
  live.groups.delete(pgid)
}

// Starts argv in its own process group, registered for the signal cleanup.
function startGroup(argv, { cwd, env }) {
  const child = spawn(argv[0], argv.slice(1), { cwd, env, stdio: ['ignore', 'ignore', 'pipe'], detached: true })
  let tail = ''
  child.stderr.on('data', d => { tail = (tail + d).slice(-4000) })
  child.on('error', e => { tail += `\n${e.message}` })
  if (child.pid) live.groups.add(child.pid)
  return { child, pgid: child.pid, tail: () => tail }
}

async function runCommand(argv, { cwd, env, timeoutMs, code }) {
  const { child, pgid, tail } = startGroup(argv, { cwd, env })
  try {
    await new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(refuse(code, `${code}: ${argv.join(' ')} took over ${timeoutMs / 1000} s`)), timeoutMs)
      child.on('error', e => { clearTimeout(timer); reject(refuse(code, `${code}: ${argv[0]}: ${e.message}`)) })
      child.on('exit', status => {
        clearTimeout(timer)
        if (status === 0) resolve()
        else reject(refuse(code, `${code}: ${argv.join(' ')} exited ${status}: ${tail().trim().split('\n').slice(-5).join(' | ')}`))
      })
    })
  } finally {
    child.stderr.destroy()
    // Anything it left behind in its group goes too.
    await endGroup(pgid)
  }
}

function freePort() {
  return new Promise((resolve, reject) => {
    const s = net.createServer()
    s.on('error', reject)
    s.listen(0, HOST, () => {
      const { port } = s.address()
      s.close(() => resolve(port))
    })
  })
}

async function waitForServer({ child, pgid, tail }, port, timeoutMs) {
  const start = Date.now()
  while (Date.now() - start < timeoutMs) {
    // The first process may hand off to a child and exit 0; a failure, or a group with
    // nothing left in it, ends the wait.
    if ((child.exitCode !== null && child.exitCode !== 0) || child.signalCode !== null || (child.exitCode === 0 && !groupAlive(pgid)) || (!child.pid))
      throw refuse('serve_failed', `serve_failed: the serve command stopped (${child.exitCode ?? child.signalCode}): ${tail().split('\n').slice(-5).join(' | ')}`)
    try {
      await fetch(`http://${HOST}:${port}/`, { signal: AbortSignal.timeout(1000), redirect: 'manual' })
      return
    } catch {
      await sleep(150)
    }
  }
  throw refuse('serve_failed', `serve_failed: nothing answered on ${HOST}:${port} within ${timeoutMs / 1000} s`)
}

// The ids of the processes listening on a TCP port of this machine: lsof, else /proc (Linux).
export function listenerPids(port) {
  const r = spawnSync('lsof', ['-nP', `-iTCP:${port}`, '-sTCP:LISTEN', '-t'], { encoding: 'utf8' })
  if (!r.error) return [...new Set(r.stdout.split('\n').map(Number).filter(n => n > 0))]
  if (!fs.existsSync('/proc/net/tcp')) return null
  const inodes = new Set()
  for (const f of ['/proc/net/tcp', '/proc/net/tcp6']) {
    let text = ''
    try {
      text = fs.readFileSync(f, 'utf8')
    } catch {
      continue
    }
    for (const line of text.split('\n').slice(1)) {
      const cols = line.trim().split(/\s+/)
      if (cols.length < 10 || cols[3] !== '0A') continue
      if (parseInt(cols[1].split(':')[1], 16) === port) inodes.add(cols[9])
    }
  }
  const pids = []
  for (const pid of fs.readdirSync('/proc').filter(n => /^\d+$/.test(n))) {
    let fds = []
    try {
      fds = fs.readdirSync(`/proc/${pid}/fd`)
    } catch {
      continue
    }
    for (const fd of fds) {
      try {
        const m = /^socket:\[(\d+)\]$/.exec(fs.readlinkSync(`/proc/${pid}/fd/${fd}`))
        if (m && inodes.has(m[1])) { pids.push(Number(pid)); break }
      } catch {}
    }
  }
  return pids
}

function pgidOf(pid) {
  const r = spawnSync('ps', ['-o', 'pgid=', '-p', String(pid)], { encoding: 'utf8' })
  const n = Number(r.stdout.trim())
  return r.status === 0 && n > 0 ? n : null
}

// Refuses unless every listener on the port is in the serve command's own process group.
export function confirmListener(port, pgid) {
  const pids = listenerPids(port)
  if (!pids || !pids.length) throw refuse('serve_failed', `serve_failed: cannot confirm who listens on ${HOST}:${port}; the tool pictures only a server it started`)
  for (const pid of pids)
    if (pgidOf(pid) !== pgid) throw refuse('serve_failed', `serve_failed: the listener on ${HOST}:${port} (process ${pid}) is not the serve command's; the tool never attaches to another server`)
}

// The server must answer on 127.0.0.1 only: try the machine's other addresses on the port.
async function checkLoopbackOnly(port) {
  const addresses = []
  for (const [iface, list] of Object.entries(os.networkInterfaces()))
    for (const a of list ?? [])
      if (!a.internal) addresses.push(a.family === 'IPv6' && a.address.startsWith('fe80') ? `${a.address}%${iface}` : a.address)
  // All at once: a tunnel interface never answers, and each would wait out its timer.
  const open = await Promise.all(addresses.map(address => new Promise(resolve => {
    const sock = net.connect({ host: address, port })
    const done = v => { sock.destroy(); resolve(v && address) }
    sock.setTimeout(700, () => done(false))
    sock.once('connect', () => done(true))
    sock.once('error', () => done(false))
  })))
  const exposed = open.find(Boolean)
  if (exposed) throw refuse('serve_exposed', `serve_exposed: the server also answers on ${exposed} port ${port}; it must listen on ${HOST} only`)
}

// ---------- work folders ----------

function processesNaming(dir) {
  const r = spawnSync('ps', ['-A', '-o', 'pid=', '-o', 'command='], { encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 })
  if (r.status !== 0) return []
  return r.stdout.split('\n').map(l => /^\s*(\d+)\s+(.*)$/.exec(l)).filter(m => m && m[2].includes(dir)).map(m => Number(m[1])).filter(p => p !== process.pid)
}

const pidAlive = pid => {
  try {
    process.kill(pid, 0)
    return true
  } catch (e) {
    return e.code === 'EPERM'
  }
}

// Removes work folders an earlier capture left when it died: its owner is gone. A process is
// killed only when its command line names that folder. Returns the folders removed.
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
      for (const pid of processesNaming(real)) {
        try { process.kill(pid, 'SIGKILL') } catch {}
      }
    fs.rmSync(dir, { recursive: true, force: true })
    removed.push(dir)
  }
  return removed
}

// Deletes everything in the app folder but node_modules folders, at any depth.
function clearKeepingModules(dir) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, entry.name)
    if (entry.isDirectory() && !entry.isSymbolicLink()) {
      if (entry.name === 'node_modules') continue
      clearKeepingModules(p)
      if (!fs.readdirSync(p).length) fs.rmdirSync(p)
    } else fs.rmSync(p, { force: true })
  }
}

function removeModules(dir) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (!entry.isDirectory() || entry.isSymbolicLink()) continue
    const p = path.join(dir, entry.name)
    if (entry.name === 'node_modules') fs.rmSync(p, { recursive: true, force: true })
    else removeModules(p)
  }
}

function fixturesAt(repoDir, env, commit, rel, work) {
  if (!treeHas(repoDir, commit, rel, { env })) return []
  const dest = path.join(work, `fixtures-${commit.slice(0, 12)}`)
  if (!fs.existsSync(dest)) exportCommit({ repoDir, commit, dest, only: rel, env })
  return readFixtures(insideExport(dest, rel))
}

// ---------- the request rules ----------

const DROP_HEADERS = new Set(['cookie', 'authorization', 'proxy-authorization'])

export function requestRules({ port, apiPrefix, allowHosts, answer, onFatal, onAnswer }) {
  const ownOrigin = `http://${HOST}:${port}`
  const ownHost = `${HOST}:${port}`
  const allowed = new Set(allowHosts)
  const isApi = p => p === apiPrefix || p.startsWith(`${apiPrefix}/`)
  const stop = (what, why = '') => {
    onFatal(refuse('refused_host', `refused_host: ${what}${why}`))
    return { action: 'abort' }
  }
  return req => {
    if (req.kind === 'popup') return stop(`a pop-up window (${String(req.url).slice(0, 100)})`)
    let u
    try {
      u = new URL(req.url)
    } catch {
      return stop(String(req.url).slice(0, 100))
    }
    if (['data:', 'blob:', 'about:'].includes(u.protocol)) return { action: 'continue' }
    if (req.kind === 'websocket') return u.protocol === 'ws:' && u.host === ownHost ? { action: 'continue' } : stop(u.host || u.protocol)
    if (u.origin === ownOrigin) {
      if (!isApi(u.pathname)) return { action: 'continue' }
      let a
      try {
        a = answer(req.method, req.url)
      } catch (e) {
        onFatal(e)
        return { action: 'abort' }
      }
      onAnswer(a)
      const body = a.fixture.body === undefined ? '' : JSON.stringify(a.fixture.body)
      return { action: 'fulfill', status: a.fixture.status, headers: { 'Content-Type': 'application/json' }, body: Buffer.from(body) }
    }
    if (u.protocol === 'https:' && u.port === '' && allowed.has(u.hostname)) {
      if (req.isNavigation || req.kind === 'document') return stop(u.host, ' (a navigation away from the tool\'s own origin)')
      if (req.method !== 'GET') return stop(u.host, ` (${req.method}; only GETs reach an allowed host)`)
      const headers = Object.fromEntries(Object.entries(req.headers ?? {}).filter(([k]) => !DROP_HEADERS.has(k.toLowerCase())))
      return { action: 'continue', headers }
    }
    return stop(u.host || u.protocol)
  }
}

// ---------- one capture ----------

async function shoot({ browser, executable, work, n, port, web, width, urlPath, clicks, side, sides, routesOut, pathVar, limits }) {
  const { height, scale } = VIEWPORT[width]
  let fatal = null
  let timedOut = false
  let b = null
  let page = null
  const check = () => { if (fatal) throw fatal }
  const answer = makeAnswerer({ sides, ignoreQuery: web.ignore_query })
  const run = (async () => {
    b = await browser.launchBrowser({
      executable,
      profileDir: path.join(work, `browser-${n}`),
      allowHosts: web.allow_hosts,
      path: pathVar,
      onGroup: pgid => live.groups.add(pgid),
      termGraceMs: limits.termGraceMs,
    })
    if (b.pgid) live.groups.add(b.pgid)
    if (timedOut) return null
    page = await b.newPage({ width, height, scale, clock: web.clock_ms, timezone: web.timezone, reducedMotion: true })
    page.onRequest(requestRules({
      port,
      apiPrefix: web.api_prefix,
      allowHosts: web.allow_hosts,
      answer,
      onFatal: e => { fatal ??= e },
      onAnswer: a => { routesOut[a.key] = a.commit },
    }))
    const settle = () => page.settle({ timeoutMs: limits.settleMs, shouldStop: () => fatal !== null })
    await page.goto(`http://${HOST}:${port}${urlPath}`)
    check()
    await settle()
    check()
    let reached = 0
    for (const selector of clicks) {
      const found = await page.click(selector)
      check()
      if (!found) {
        if (side === 'before') break
        throw refuse('click_missing', `click_missing: nothing matches ${JSON.stringify(selector)} at the after commit`)
      }
      reached++
      await settle()
      check()
    }
    const png = await page.screenshot({ maxSide: MAX_SIDE })
    check()
    return { png, reached }
  })()
  run.catch(() => {})
  let timer
  const limit = new Promise((_, reject) => {
    timer = setTimeout(() => {
      timedOut = true
      reject(refuse('capture_failed', `capture_failed: the ${side} capture took over ${limits.captureMs / 1000} s`))
    }, limits.captureMs)
  })
  try {
    return await Promise.race([run, limit])
  } catch (e) {
    // A recorded stop (a refused host, a missing fixture) is the reason, whatever came after.
    throw fatal ?? e
  } finally {
    clearTimeout(timer)
    if (page) await page.close().catch(() => {})
    if (b) {
      await b.close().catch(() => {})
      if (b.pgid) await endGroup(b.pgid)
    }
  }
}

// The manifest details, trimmed to fit the library's limit: every request's commit, else only
// those another commit answered, else none.
export function fitDetails(base, routes, ownCommit) {
  const fits = d => JSON.stringify(d).length <= MAX_DETAILS
  const full = { ...base, routes }
  if (fits(full)) return full
  const off = { ...base, routes: Object.fromEntries(Object.entries(routes).filter(([, c]) => c !== ownCommit)), routes_truncated: true }
  if (fits(off)) return off
  return { ...base, routes: {}, routes_truncated: true }
}

function earlierPictures(out) {
  try {
    return readRun(out).pictures
  } catch (e) {
    if (e.code === 'no_marker') return []
    throw e
  }
}

// ---------- the command ----------

export async function run(argv, { cwd = process.cwd(), env = process.env, browser, stdout = process.stdout, stderr = process.stderr, limits = {} } = {}) {
  const started = Date.now()
  let result
  try {
    browser ??= await import('./lib/browser.mjs')
    result = await capture(argv, { cwd, env, browser, stderr, limits: { ...DEFAULT_LIMITS, ...limits } })
    result.seconds = Math.round((Date.now() - started) / 100) / 10
  } catch (e) {
    result = { ok: false, code: e.code ?? 'error', message: e.code ? e.message : `error: ${e.message}` }
    stderr.write(`${TOOL}: ${result.message}\n`)
  }
  stdout.write(`${JSON.stringify(result, null, 2)}\n`)
  return { exitCode: result.ok ? 0 : 1, result }
}

async function capture(argv, { cwd, env, browser, stderr, limits }) {
  termGraceMs = limits.termGraceMs
  const o = parseArgs(argv)
  checkOutputDir(o.out)
  const repoDir = requireRepoRoot(cwd, { env })
  const config = readPicturesConfig({ repoDir, configFile: o.config })
  if (config.source.from === 'file')
    stderr.write(`${TOOL}: pictures block read from --config ${config.source.path}, not the default branch (for the tools' own checks only)\n`)
  const web = webSettings(config)
  if (web.route === 'check_app') throw refuse('check_app', 'check_app: not built: no screen needs it yet (the tool builds only the fixtures route)')
  for (const [what, argvList] of [['install', web.install], ['serve', web.serve]])
    if (argvList.some(a => REFUSED_WORDS.test(a))) throw refuse('refused_command', `refused_command: the ${what} command names supabase or docker; pictures come from fixtures only`)
  const width = o.width ?? web.width
  const after = resolveCommit(repoDir, o.after, { env })
  const before = o.noBefore ? null : resolveCommit(repoDir, o.before, { env })

  const recipe = recipeId({ path: o.path, width, clicks: o.clicks })
  const stem = o.name ?? (o.clicks.length ? `${slug(o.path)}-${width}-${recipe.slice(0, 8)}` : `${slug(o.path)}-${width}`)
  const earlier = earlierPictures(o.out)
  const sideNames = (before ? ['before', 'after'] : ['after']).map(s => `${stem}-${s}`.toLowerCase())
  for (const p of earlier) {
    const name = p.name.toLowerCase()
    if (sideNames.includes(name) && p.details?.recipe !== recipe)
      throw refuse('name_taken', `name_taken: ${p.name} is already in ${o.out} from another recipe; give --name another name`)
    if (!before && name === `${stem}-before`.toLowerCase())
      throw refuse('name_taken', `name_taken: ${o.out} already holds ${p.name} from an earlier run; with --no-before its after would not match it. Take both again, or use another --name`)
  }

  const executable = browser.findBrowser({ configured: web.browser, home: env.HOME || os.homedir() })

  sweepWorkDirs()
  const work = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), `${TOOL}-`)))
  live.dirs.add(work)
  fs.writeFileSync(path.join(work, OWNER), JSON.stringify({ pid: process.pid, started: new Date().toISOString() }), { mode: 0o600 })
  try {
    const home = path.join(work, 'home')
    const app = path.join(work, 'app')
    fs.mkdirSync(home, { mode: 0o700 })
    fs.mkdirSync(app, { mode: 0o700 })
    const base = baseEnv(env, home)
    const installEnv = { ...base, npm_config_cache: env.npm_config_cache || path.join(env.HOME || os.homedir(), '.npm') }

    const afterFixtures = fixturesAt(repoDir, env, after, web.fixtures_dir, work)
    const plan = []
    if (before) {
      const own = fixturesAt(repoDir, env, before, web.fixtures_dir, work)
      plan.push({ side: 'before', commit: before, sides: [{ commit: before, fixtures: own }, { commit: after, fixtures: afterFixtures }] })
    }
    plan.push({ side: 'after', commit: after, sides: [{ commit: after, fixtures: afterFixtures }] })

    let installedFor
    let installs = 0
    const shots = []
    for (const [n, step] of plan.entries()) {
      clearKeepingModules(app)
      exportCommit({ repoDir, commit: step.commit, dest: app, env })
      const lock = lockfileIds(repoDir, step.commit, { env })
      if (installedFor === undefined || lock === null || lock !== installedFor) {
        removeModules(app)
        // The two flags always come last, so nothing in the block can follow and undo them.
        await runCommand([...web.install, ...INSTALL_FLAGS], { cwd: app, env: installEnv, timeoutMs: limits.installMs, code: 'install_failed' })
        installs++
        installedFor = lock
      }

      const port = await freePort()
      const serveArgv = web.serve.map(a => a.replaceAll('{host}', HOST).replaceAll('{port}', String(port)))
      const server = startGroup(serveArgv, { cwd: app, env: { ...base, PORT: String(port) } })
      try {
        await waitForServer(server, port, limits.serveMs)
        confirmListener(port, server.pgid)
        await checkLoopbackOnly(port)
        const routes = {}
        const { png, reached } = await shoot({
          browser, executable, work, n, port, web, width, urlPath: o.path, clicks: o.clicks,
          side: step.side, sides: step.sides, routesOut: routes, pathVar: base.PATH, limits,
        })
        shots.push({ ...step, png, reached, routes })
      } finally {
        server.child.stderr.destroy()
        await endGroup(server.pgid)
      }
    }

    const pictures = shots.map(s => {
      const stateNew = s.side === 'before' && s.reached < o.clicks.length
      const d = { side: s.side, recipe, path: o.path, clicks: o.clicks }
      if (s.side === 'before' && o.clicks.length) d.clicks_reached = s.reached
      if (stateNew) d.state_new = true
      if (s.side === 'after' && !before) d.before = 'new_screen'
      return { name: `${stem}-${s.side}`, png: s.png, source: 'fixtures', commit: s.commit, clock: web.clock, width, details: fitDetails(d, s.routes, s.commit) }
    })
    const recorded = recordPictures({ dir: o.out, tool: TOOL, pictures })
    const beforeShot = shots.find(s => s.side === 'before')
    return {
      ok: true,
      tool: TOOL,
      config: config.source.from === 'file'
        ? { ...config.source, note: "read from --config, not the default branch: for the tools' own checks only" }
        : config.source,
      dir: recorded.dir,
      path: o.path,
      width,
      recipe,
      before: before ? { commit: before } : { reason: 'new_screen' },
      pictures: pictures.map(p => {
        const r = recorded.pictures.find(x => x.name.toLowerCase() === p.name.toLowerCase())
        return { side: p.details.side, name: r.name, path: r.path, commit: p.commit, width, sha256: r.sha256, ...(p.details.state_new ? { state_new: true } : {}) }
      }),
      routes_from_after: beforeShot && before !== after
        ? [...new Set(Object.entries(beforeShot.routes).filter(([, c]) => c === after).map(([k]) => routeOf(k)))].sort()
        : [],
      installs,
    }
  } finally {
    for (const pgid of [...live.groups]) await endGroup(pgid)
    fs.rmSync(work, { recursive: true, force: true })
    live.dirs.delete(work)
  }
}

// ---------- entry ----------

const isMain = process.argv[1] && pathToFileURL(fs.realpathSync(process.argv[1])).href === pathToFileURL(fileURLToPath(import.meta.url)).href
if (isMain) {
  for (const sig of ['SIGINT', 'SIGTERM', 'SIGHUP']) {
    process.on(sig, () => {
      for (const pgid of live.groups) killGroup(pgid, 'SIGKILL')
      for (const dir of live.dirs) fs.rmSync(dir, { recursive: true, force: true })
      process.stdout.write(`${JSON.stringify({ ok: false, code: 'interrupted', message: `interrupted: stopped by ${sig}` }, null, 2)}\n`)
      process.exit(128 + os.constants.signals[sig])
    })
  }
  const { exitCode } = await run(process.argv.slice(2))
  process.exitCode = exitCode
}
