#!/usr/bin/env node
// Web capture: a before and an after picture of one web screen, from practice data only
// (Picture taking plan, "Web capture (U2)", D3, D8, D10, D11, D13). Run it from inside a
// product repo:
//
//   node web-capture.mjs --before <commit> --after <commit> --path /today [--width 1280|390]
//        [--click <selector>]... (three at most) [--no-before] [--name <name>]
//        --out $TMPDIR/pictures/<repo>/<issue> [--config <file>]
//
// For each commit it exports the tracked files into a fresh folder, drops every .env* file,
// installs with --ignore-scripts --prefer-offline (one install when both lockfiles match),
// starts the repo's serve command on 127.0.0.1 and a free port with an allow-listed
// environment (nothing from the parent shell), and opens the path in a headless Chromium with
// a new profile, the block's clock and time zone pinned and reduced motion asked for. Every
// request under the block's api_prefix is answered in the browser from that commit's fixtures
// (the before falls back to the after's); other requests may reach only the tool's own origin
// and the block's allow_hosts (https, plain GETs, no cookies, each redirect hop checked). The
// pictures are cleaned and recorded with their manifest and run marker (lib/manifest.mjs), and
// the exported copies are deleted, pass or fail.
//
// It refuses before starting anything: any way to attach to a running server (--url, --port,
// ...), a path that is not a plain path from /, more than three clicks or a selector outside
// letters, digits, spaces and #.-_[]=":>, a width other than 1280 or 390, an output folder the
// scratch rules refuse, a repo with no pictures.web block (cannot_open), the check_app route
// (not built), and an install or serve command that names supabase or docker.
//
// The block is read from origin/<default branch>, never the working tree or the commits
// pictured. --config <file> reads it from a file instead, for the tools' own checks only.
//
// Prints one JSON object: { ok: true, ... } or { ok: false, code, message }. Exit 0 or 1.
//
// Error codes: bad_arg, attach_refused, bad_path, bad_click, bad_width, bad_name, bad_commit,
// check_app, refused_command, export_failed, install_failed, serve_failed, serve_exposed,
// refused_host, fixture_missing, click_missing; those of lib/config.mjs (bad_config,
// cannot_open, no_default_branch), lib/browser.mjs (no_browser, browser_failed,
// capture_failed), lib/scratch.mjs and lib/manifest.mjs.

import { spawn, spawnSync } from 'node:child_process'
import fs from 'node:fs'
import net from 'node:net'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { readPicturesConfig, webSettings, WEB_WIDTHS } from './lib/config.mjs'
import { makeAnswerer, readFixtures } from './lib/fixtures.mjs'
import { recordPictures } from './lib/manifest.mjs'
import { checkOutputDir } from './lib/scratch.mjs'

const TOOL = 'web-capture'
const HOST = '127.0.0.1'
const MAX_CLICKS = 3
const VIEWPORT = { 1280: { height: 800, scale: 1 }, 390: { height: 844, scale: 2 } }
const LOCKFILES = ['package-lock.json', 'npm-shrinkwrap.json', 'pnpm-lock.yaml', 'yarn.lock', 'bun.lockb', 'bun.lock']
const INSTALL_FLAGS = ['--ignore-scripts', '--prefer-offline']
const INSTALL_TIMEOUT_MS = 10 * 60_000
const SERVE_TIMEOUT_MS = 60_000
const SETTLE_TIMEOUT_MS = 30_000
const MAX_DETAILS = 4000

const ATTACH_FLAGS = new Set(['url', 'port', 'host', 'attach', 'base-url', 'server', 'origin', 'cdp', 'ws-endpoint', 'remote-debugging-port', 'browser-url'])
const VALUE_FLAGS = new Set(['before', 'after', 'path', 'width', 'click', 'out', 'config', 'name'])
const BOOL_FLAGS = new Set(['no-before'])
const PATH = /^\/[A-Za-z0-9._~%/?=&+,:@-]*$/
const SELECTOR = /^[A-Za-z0-9 #.\-_[\]=":>]+$/
const COMMIT_ARG = /^[A-Za-z0-9][A-Za-z0-9._/~^-]{0,200}$/
const NAME = /^[A-Za-z0-9][A-Za-z0-9._-]{0,150}$/
const REFUSED_WORDS = /supabase|docker/i

const refuse = (code, message) => Object.assign(new Error(message), { code })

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
  for (const c of [o.before, o.after]) if (c !== undefined && !COMMIT_ARG.test(c)) throw refuse('bad_commit', `bad_commit: "${c}" is not a commit`)
  return o
}

const slug = p => p.replace(/[^A-Za-z0-9]+/g, '-').replace(/^-+|-+$/g, '').toLowerCase().slice(0, 100) || 'root'

// ---------- git and files ----------

function git(cwd, env, args, opts = {}) {
  return spawnSync('git', ['-C', cwd, ...args], { encoding: 'utf8', env, maxBuffer: 64 * 1024 * 1024, ...opts })
}

function resolveCommit(cwd, env, ref) {
  const r = git(cwd, env, ['rev-parse', '--verify', '--quiet', `${ref}^{commit}`])
  if (r.status !== 0) throw refuse('bad_commit', `bad_commit: "${ref}" is not a commit in this repo`)
  return r.stdout.trim()
}

function lockfileId(cwd, env, sha) {
  const ids = []
  for (const f of LOCKFILES) {
    const r = git(cwd, env, ['rev-parse', '--verify', '--quiet', `${sha}:${f}`])
    if (r.status === 0) ids.push(`${f}=${r.stdout.trim()}`)
  }
  return ids.length ? ids.join(',') : null
}

// Exports the commit's tracked files (or only `only`) into dest.
function exportTree(cwd, env, sha, dest, only) {
  fs.mkdirSync(dest, { recursive: true, mode: 0o700 })
  const tar = path.join(path.dirname(dest), `.export-${path.basename(dest)}.tar`)
  try {
    const a = git(cwd, env, ['archive', '--format=tar', '-o', tar, sha, ...(only ? ['--', only] : [])])
    if (a.status !== 0) throw refuse('export_failed', `export_failed: git archive ${sha.slice(0, 12)}: ${a.stderr.trim()}`)
    const x = spawnSync('tar', ['-xf', tar, '-C', dest], { encoding: 'utf8' })
    if (x.status !== 0) throw refuse('export_failed', `export_failed: tar: ${x.stderr.trim()}`)
  } finally {
    fs.rmSync(tar, { force: true })
  }
}

// Removes every .env* file or folder, anywhere in the copy.
function stripEnvFiles(dir) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, entry.name)
    if (entry.name.startsWith('.env')) fs.rmSync(p, { recursive: true, force: true })
    else if (entry.isDirectory() && !entry.isSymbolicLink() && entry.name !== 'node_modules') stripEnvFiles(p)
  }
}

function clearExceptModules(dir) {
  for (const name of fs.readdirSync(dir)) if (name !== 'node_modules') fs.rmSync(path.join(dir, name), { recursive: true, force: true })
}

function fixturesAt(cwd, env, sha, dir, work) {
  const listed = git(cwd, env, ['ls-tree', sha, '--', dir])
  if (listed.status !== 0 || !listed.stdout.trim()) return []
  const dest = path.join(work, `fixtures-${sha.slice(0, 12)}`)
  if (!fs.existsSync(dest)) exportTree(cwd, env, sha, dest, dir)
  return readFixtures(path.join(dest, dir))
}

// ---------- processes ----------

function runCommand(argv, { cwd, env, timeoutMs, code }) {
  return new Promise((resolve, reject) => {
    const child = spawn(argv[0], argv.slice(1), { cwd, env, stdio: ['ignore', 'ignore', 'pipe'], detached: true })
    let tail = ''
    child.stderr.on('data', d => { tail = (tail + d).slice(-2000) })
    const timer = setTimeout(() => { killGroup(child, 'SIGKILL'); reject(refuse(code, `${code}: ${argv.join(' ')} took over ${timeoutMs / 1000} s`)) }, timeoutMs)
    child.on('error', e => { clearTimeout(timer); reject(refuse(code, `${code}: ${argv[0]}: ${e.message}`)) })
    child.on('exit', status => {
      clearTimeout(timer)
      if (status === 0) resolve()
      else reject(refuse(code, `${code}: ${argv.join(' ')} exited ${status}: ${tail.trim().split('\n').slice(-5).join(' | ')}`))
    })
  })
}

function killGroup(child, signal = 'SIGTERM') {
  if (!child || child.exitCode !== null || child.signalCode !== null) return
  try {
    process.kill(-child.pid, signal)
  } catch {
    try { child.kill(signal) } catch {}
  }
}

async function stopServer(child) {
  if (!child || !child.pid || child.exitCode !== null || child.signalCode !== null) return
  const done = new Promise(r => child.once('exit', r))
  killGroup(child, 'SIGTERM')
  const t = setTimeout(() => killGroup(child, 'SIGKILL'), 3000)
  await done
  clearTimeout(t)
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

const sleep = ms => new Promise(r => setTimeout(r, ms))

async function waitForServer(child, port, tail) {
  const start = Date.now()
  while (Date.now() - start < SERVE_TIMEOUT_MS) {
    if (child.exitCode !== null || child.signalCode !== null)
      throw refuse('serve_failed', `serve_failed: the serve command exited (${child.exitCode ?? child.signalCode}): ${tail().split('\n').slice(-5).join(' | ')}`)
    try {
      await fetch(`http://${HOST}:${port}/`, { signal: AbortSignal.timeout(1000), redirect: 'manual' })
      return
    } catch {
      await sleep(150)
    }
  }
  throw refuse('serve_failed', `serve_failed: nothing answered on ${HOST}:${port} within ${SERVE_TIMEOUT_MS / 1000} s`)
}

// The server must answer on 127.0.0.1 only: try the Mac's other addresses on the same port.
async function checkLoopbackOnly(port) {
  const addresses = Object.values(os.networkInterfaces()).flat().filter(a => a && !a.internal && a.family === 'IPv4').map(a => a.address)
  for (const address of addresses) {
    const open = await new Promise(resolve => {
      const sock = net.connect({ host: address, port })
      const done = v => { sock.destroy(); resolve(v) }
      sock.setTimeout(700, () => done(false))
      sock.once('connect', () => done(true))
      sock.once('error', () => done(false))
    })
    if (open) throw refuse('serve_exposed', `serve_exposed: the server also answers on ${address}:${port}; it must listen on ${HOST} only`)
  }
}

// ---------- the request rules ----------

const DROP_HEADERS = new Set(['cookie', 'authorization', 'proxy-authorization'])

function requestRules({ port, apiPrefix, allowHosts, answer, onFatal, onAnswer }) {
  const ownOrigin = `http://${HOST}:${port}`
  const ownHost = `${HOST}:${port}`
  const allowed = new Set(allowHosts)
  const isApi = p => p === apiPrefix || p.startsWith(`${apiPrefix}/`)
  const stop = (what, why = '') => {
    onFatal(refuse('refused_host', `refused_host: ${what}${why}`))
    return { action: 'abort' }
  }
  return req => {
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
      if (req.method !== 'GET') return stop(u.host, ` (${req.method}; only plain GETs reach an allowed host)`)
      const headers = Object.fromEntries(Object.entries(req.headers ?? {}).filter(([k]) => !DROP_HEADERS.has(k.toLowerCase())))
      return { action: 'continue', headers }
    }
    return stop(u.host || u.protocol)
  }
}

// ---------- one capture ----------

async function shoot({ browser, executable, work, n, port, web, width, urlPath, clicks, side, sides, routesOut }) {
  const { height, scale } = VIEWPORT[width]
  let fatal = null
  const check = () => { if (fatal) throw fatal }
  const answer = makeAnswerer({ sides, ignoreQuery: web.ignore_query })
  const b = await browser.launchBrowser({ executable, profileDir: path.join(work, `browser-${n}`), allowHosts: web.allow_hosts })
  let page = null
  try {
    page = await b.newPage({ width, height, scale, clock: web.clock_ms, timezone: web.timezone, reducedMotion: true })
    page.onRequest(requestRules({
      port,
      apiPrefix: web.api_prefix,
      allowHosts: web.allow_hosts,
      answer,
      onFatal: e => { fatal ??= e },
      onAnswer: a => { routesOut[a.key] = a.commit },
    }))
    await page.goto(`http://${HOST}:${port}${urlPath}`)
    check()
    await page.settle({ timeoutMs: SETTLE_TIMEOUT_MS })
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
      await page.settle({ timeoutMs: SETTLE_TIMEOUT_MS })
      check()
    }
    const png = await page.screenshot({ maxSide: 4000 })
    check()
    return { png, reached }
  } finally {
    if (page) await page.close().catch(() => {})
    await b.close().catch(() => {})
  }
}

function details(base, routes, ownCommit) {
  const full = { ...base, routes }
  if (JSON.stringify(full).length <= MAX_DETAILS) return full
  const off = Object.fromEntries(Object.entries(routes).filter(([, c]) => c !== ownCommit))
  return { ...base, routes: off, routes_truncated: true }
}

// ---------- the command ----------

const cleanups = new Set()

export async function run(argv, { cwd = process.cwd(), env = process.env, browser, stdout = process.stdout, stderr = process.stderr } = {}) {
  const started = Date.now()
  let result
  try {
    result = await capture(argv, { cwd, env, browser, stderr })
    result.seconds = Math.round((Date.now() - started) / 100) / 10
  } catch (e) {
    result = { ok: false, code: e.code ?? 'error', message: e.code ? e.message : `error: ${e.message}` }
    stderr.write(`${TOOL}: ${result.message}\n`)
  }
  stdout.write(`${JSON.stringify(result, null, 2)}\n`)
  return { exitCode: result.ok ? 0 : 1, result }
}

async function capture(argv, { cwd, env, browser, stderr }) {
  const o = parseArgs(argv)
  checkOutputDir(o.out)
  const config = readPicturesConfig({ repoDir: cwd, configFile: o.config })
  if (config.source.from === 'file')
    stderr.write(`${TOOL}: pictures block read from --config ${config.source.path}, not the default branch (for the tools' own checks only)\n`)
  const web = webSettings(config)
  if (web.route === 'check_app') throw refuse('check_app', 'check_app: not built: no screen needs it yet (the tool builds only the fixtures route)')
  for (const [what, argvList] of [['install', web.install], ['serve', web.serve]])
    if (argvList.some(a => REFUSED_WORDS.test(a))) throw refuse('refused_command', `refused_command: the ${what} command names supabase or docker; pictures come from fixtures only`)
  const width = o.width ?? web.width
  const after = resolveCommit(cwd, env, o.after)
  const before = o.noBefore ? null : resolveCommit(cwd, env, o.before)
  const executable = browser.findBrowser({ configured: web.browser, home: env.HOME || os.homedir() })
  const base = o.name ?? `${slug(o.path)}-${width}`

  const work = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), `${TOOL}-`)))
  let server = null
  const cleanup = () => {
    killGroup(server, 'SIGKILL')
    fs.rmSync(work, { recursive: true, force: true })
  }
  cleanups.add(cleanup)
  try {
    const home = path.join(work, 'home')
    const app = path.join(work, 'app')
    fs.mkdirSync(home, { mode: 0o700 })
    fs.mkdirSync(app, { mode: 0o700 })
    const pathVar = env.PATH ?? '/usr/bin:/bin'
    const installEnv = { PATH: pathVar, HOME: home, NODE_ENV: 'development', npm_config_cache: env.npm_config_cache || path.join(env.HOME || os.homedir(), '.npm') }

    const afterFixtures = fixturesAt(cwd, env, after, web.fixtures_dir, work)
    const plan = []
    if (before) {
      const own = fixturesAt(cwd, env, before, web.fixtures_dir, work)
      plan.push({ side: 'before', commit: before, sides: [{ commit: before, fixtures: own }, { commit: after, fixtures: afterFixtures }] })
    }
    plan.push({ side: 'after', commit: after, sides: [{ commit: after, fixtures: afterFixtures }] })

    let installedFor
    let installs = 0
    const shots = []
    for (const [n, step] of plan.entries()) {
      clearExceptModules(app)
      exportTree(cwd, env, step.commit, app)
      stripEnvFiles(app)
      const lock = lockfileId(cwd, env, step.commit)
      if (installedFor === undefined || lock === null || lock !== installedFor) {
        fs.rmSync(path.join(app, 'node_modules'), { recursive: true, force: true })
        const extra = INSTALL_FLAGS.filter(f => !web.install.includes(f))
        await runCommand([...web.install, ...extra], { cwd: app, env: installEnv, timeoutMs: INSTALL_TIMEOUT_MS, code: 'install_failed' })
        installs++
        installedFor = lock
      }

      const port = await freePort()
      const serveArgv = web.serve.map(a => a.replaceAll('{host}', HOST).replaceAll('{port}', String(port)))
      let tail = ''
      server = spawn(serveArgv[0], serveArgv.slice(1), {
        cwd: app,
        env: { PATH: pathVar, HOME: home, NODE_ENV: 'development', PORT: String(port) },
        stdio: ['ignore', 'ignore', 'pipe'],
        detached: true,
      })
      server.stderr.on('data', d => { tail = (tail + d).slice(-2000) })
      server.on('error', e => { tail += `\n${e.message}` })
      try {
        await waitForServer(server, port, () => tail)
        await checkLoopbackOnly(port)
        const routes = {}
        const { png, reached } = await shoot({ browser, executable, work, n, port, web, width, urlPath: o.path, clicks: o.clicks, side: step.side, sides: step.sides, routesOut: routes })
        shots.push({ ...step, png, reached, routes })
      } finally {
        await stopServer(server)
        server = null
      }
    }

    const pictures = shots.map(s => {
      const stateNew = s.side === 'before' && s.reached < o.clicks.length
      const d = { side: s.side, path: o.path, clicks: o.clicks }
      if (s.side === 'before' && o.clicks.length) d.clicks_reached = s.reached
      if (stateNew) d.state_new = true
      if (s.side === 'after' && !before) d.before = 'new_screen'
      return { name: `${base}-${s.side}`, png: s.png, source: 'fixtures', commit: s.commit, clock: web.clock, width, details: details(d, s.routes, s.commit) }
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
      before: before ? { commit: before } : { reason: 'new_screen' },
      pictures: pictures.map(p => {
        const r = recorded.pictures.find(x => x.name.toLowerCase() === p.name.toLowerCase())
        return { side: p.details.side, name: r.name, path: r.path, commit: p.commit, width, sha256: r.sha256, ...(p.details.state_new ? { state_new: true } : {}) }
      }),
      routes_from_after: beforeShot ? Object.entries(beforeShot.routes).filter(([, c]) => c === after && c !== before).map(([k]) => k).sort() : [],
      installs,
    }
  } finally {
    if (server) await stopServer(server)
    fs.rmSync(work, { recursive: true, force: true })
    cleanups.delete(cleanup)
  }
}

// ---------- entry ----------

const isMain = process.argv[1] && pathToFileURL(fs.realpathSync(process.argv[1])).href === pathToFileURL(fileURLToPath(import.meta.url)).href
if (isMain) {
  for (const sig of ['SIGINT', 'SIGTERM', 'SIGHUP']) {
    process.on(sig, () => {
      for (const c of cleanups) c()
      process.exit(130)
    })
  }
  const browser = await import('./lib/browser.mjs')
  const { exitCode } = await run(process.argv.slice(2), { browser })
  process.exitCode = exitCode
}
