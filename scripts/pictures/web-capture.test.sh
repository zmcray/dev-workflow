#!/usr/bin/env bash
# Tests for the web picture capture (scripts/pictures/web-capture.mjs) and its parts:
# lib/config.mjs (the pictures block), lib/export.mjs (exporting a commit), lib/fixtures.mjs
# (picking a fixture), lib/browser.mjs (the DevTools client) and the request rules.
#
# Hermetic: no browser, no network, no real npm. Each run builds a throwaway git repo of a
# made-up product, with made-up fixtures, a fake `npm` on PATH and the product's own tiny
# serve script. The capture tool gets a stub browser whose page reads its requests out of
# the served index.html; the real browser layer is driven against a fake browser executable
# that speaks just enough of the DevTools protocol. This repo is public: every name, route
# and value here is made up.
set -euo pipefail
export HERE="$(cd "$(dirname "$0")" && pwd)"
node --input-type=module <<'NODE'
import assert from 'node:assert/strict'
import crypto from 'node:crypto'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import vm from 'node:vm'
import zlib from 'node:zlib'
import { spawn, spawnSync } from 'node:child_process'
import http from 'node:http'
import { pathToFileURL } from 'node:url'

const HERE = process.env.HERE
const load = rel => import(pathToFileURL(path.join(HERE, rel)).href)

const T = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'wct-')))
// Every process a case started is ended on exit, its whole group included.
const started = new Set()
process.on('exit', () => {
  for (const pid of started) {
    try { process.kill(-pid, 'SIGKILL') } catch {}
    try { process.kill(pid, 'SIGKILL') } catch {}
  }
  fs.rmSync(T, { recursive: true, force: true })
})
const mk = (...p) => { const d = path.join(T, ...p); fs.mkdirSync(d, { recursive: true }); return d }
// The tool's scratch folders and exported copies go under TMPDIR; HOME holds the npm cache.
// The real home, read before HOME is replaced: the opt-in real-browser cases look there.
const REAL_HOME = os.homedir()
const TMP = mk('tmp')
const HOME = mk('home')
process.env.TMPDIR = TMP
process.env.HOME = HOME

const { run, sweepWorkDirs, absolutePath, requestRules, fitDetails, recipeId } = await load('web-capture.mjs')
const config = await load('lib/config.mjs')
const fixtures = await load('lib/fixtures.mjs')
const exporter = await load('lib/export.mjs')
const browserLib = await load('lib/browser.mjs')
const { readRun } = await load('lib/manifest.mjs')
const { scratchDir } = await load('lib/scratch.mjs')

const workDirs = () => fs.readdirSync(TMP).filter(n => n.startsWith('web-capture-'))
let failures = 0
let passed = 0
let skipped = 0
const SKIP = Symbol('skip')
async function test(name, fn) {
  try {
    const r = await fn()
    // A work folder left behind fails the case that left it, and is cleared for the next.
    const left = workDirs()
    for (const d of left) fs.rmSync(path.join(TMP, d), { recursive: true, force: true })
    assert.deepEqual(left, [], 'the case left an exported copy behind')
    if (r === SKIP) {
      skipped++
      console.log(`SKIPPED - ${name}`)
    } else {
      passed++
      console.log(`ok - ${name}`)
    }
  } catch (e) {
    failures++
    for (const d of workDirs()) fs.rmSync(path.join(TMP, d), { recursive: true, force: true })
    console.log(`not ok - ${name}\n  ${(e.stack || String(e)).split('\n').slice(0, 8).join('\n  ')}`)
  }
}
const throwsCode = (fn, code, message) => assert.throws(fn, e => {
  assert.equal(e.code, code, `wanted ${code}, got ${e.code}: ${e.message}`)
  if (message) assert.match(e.message, message)
  return true
})
const rejectsCode = (p, code, message) => assert.rejects(p, e => {
  assert.equal(e.code, code, `wanted ${code}, got ${e.code}: ${e.message}`)
  if (message) assert.match(e.message, message)
  return true
})
const sleep = ms => new Promise(r => setTimeout(r, ms))
const alive = pid => { try { process.kill(pid, 0); return true } catch { return false } }
const waitDead = async (pid, ms = 6000) => { for (let t = 0; t < ms && alive(pid); t += 50) await sleep(50); return !alive(pid) }
// The pid of a process that has ended.
const deadPid = Number(spawnSync(process.execPath, ['-e', 'process.stdout.write(String(process.pid))'], { encoding: 'utf8' }).stdout)

// ---------- a made-up product in a throwaway git repo ----------

const git = (cwd, ...args) => {
  const r = spawnSync('git', ['-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', '-c', 'commit.gpgsign=false', ...args], { cwd, encoding: 'utf8' })
  if (r.status !== 0) throw new Error(`git ${args.join(' ')}: ${r.stderr}`)
  return r.stdout.trim()
}

// Every install and serve the tool starts writes JSON lines here.
const LOG = path.join(T, 'calls.jsonl')
const readLog = file => (fs.existsSync(file) ? fs.readFileSync(file, 'utf8').trim().split('\n').filter(Boolean).map(l => JSON.parse(l)) : [])
const calls = () => readLog(LOG)
const clearCalls = () => fs.rmSync(LOG, { force: true })
// The names a child saw. macOS adds __CF_USER_TEXT_ENCODING inside every process it starts;
// it does not come from the environment the tool passes, so it is left out there only.
const envNames = env => Object.keys(env).filter(k => !(process.platform === 'darwin' && k === '__CF_USER_TEXT_ENCODING')).sort()

// A listing of a folder (node_modules left out): path -> 'file' | 'dir' | 'link'.
const WALK = `const walk = (d, out = {}, pre = '') => { for (const e of fs.readdirSync(d, { withFileTypes: true })) { if (e.name === 'node_modules') continue; const rel = pre + e.name; out[rel] = e.isSymbolicLink() ? 'link' : e.isDirectory() ? 'dir' : 'file'; if (e.isDirectory() && !e.isSymbolicLink()) walk(d + '/' + e.name, out, rel + '/') } return out }`

// A fake npm: logs its arguments, environment and folder, then makes node_modules, at the
// top and in pkgs/a when that folder exists. `npm fail` exits 1.
const BIN = mk('fakebin')
fs.writeFileSync(path.join(BIN, 'npm'), `#!/usr/bin/env node
const fs = require('node:fs')
${WALK}
fs.appendFileSync(${JSON.stringify(LOG)}, JSON.stringify({ kind: 'install', pid: process.pid, argv: process.argv.slice(2), env: process.env, cwd: process.cwd(), paths: walk('.') }) + '\\n')
if (process.argv[2] === 'fail') { process.stderr.write('made-up install failure\\n'); process.exit(1) }
fs.mkdirSync('node_modules', { recursive: true })
fs.writeFileSync('node_modules/.installed', 'yes')
if (fs.existsSync('pkgs/a')) { fs.mkdirSync('pkgs/a/node_modules', { recursive: true }); fs.writeFileSync('pkgs/a/node_modules/.installed', 'yes') }
`, { mode: 0o755 })
// The parent shell holds keys a deny-list would miss. None may reach install or serve.
const SECRETS = {
  SUPABASE_SERVICE_ROLE_KEY: 'fake-service-role-key-for-tests',
  LINEAR_API_KEY: 'fake-linear-key-for-tests',
  'npm_config_//registry.example-pkgs.test/:_authToken': 'fake-npm-token-for-tests',
  GH_PAT: 'fake-gh-pat-for-tests',
  DATABASE_URL: 'postgres://fake:fake-db-password@db.example.invalid/demo',
  VITE_DEMO_API_URL: 'https://api.example.invalid/fake-vite-url',
  NODE_OPTIONS: '--max-old-space-size=1234',
}
const PARENT_ENV = { PATH: `relbin:.:${BIN}:${process.env.PATH}`, HOME, ...SECRETS }
const CHILD_PATH = absolutePath(PARENT_ENV.PATH)
const noSecrets = obj => { const s = JSON.stringify(obj); for (const v of Object.values(SECRETS)) assert.ok(!s.includes(v), `a child saw ${v}`) }

// The product's own serve script: logs, then serves index.html from its folder.
//   --bind-all     listens on every address
//   --leave-child  also starts a child, in its group, that ignores TERM
//   --first-exits  hands the server to a TERM-ignoring child and exits 0
//   --other-group  hands the server to a child in a group of its own, and stays up
const SERVE = `import fs from 'node:fs'
import http from 'node:http'
import { spawn } from 'node:child_process'
${WALK}
const arg = n => process.argv[process.argv.indexOf(n) + 1]
const has = f => process.argv.includes(f)
const log = o => fs.appendFileSync(${JSON.stringify(LOG)}, JSON.stringify(o) + '\\n')
// A file of the folder by its path (scripts as JavaScript); /missing... answers 404; any
// other path gets index.html.
const serve = () => http.createServer((req, res) => {
  const p = decodeURIComponent(new URL(req.url, 'http://x').pathname).slice(1)
  if (p.startsWith('missing')) { res.statusCode = 404; res.end('missing'); return }
  const file = p && !p.includes('..') && fs.existsSync(p) && fs.statSync(p).isFile() ? p : 'index.html'
  res.setHeader('content-type', file.endsWith('.js') ? 'text/javascript' : 'text/html')
  res.end(fs.readFileSync(file))
}).listen(Number(arg('--port')), has('--bind-all') ? '0.0.0.0' : arg('--host'))
const rest = process.argv.slice(2).filter(a => !['--first-exits', '--other-group', '--leave-child'].includes(a))
if (has('--child')) {
  process.on('SIGTERM', () => {})
  log({ kind: 'child', pid: process.pid })
  if (has('--serve')) serve()
  else setInterval(() => {}, 1000)
} else {
  log({ kind: 'serve', pid: process.pid, argv: process.argv.slice(2), env: process.env, paths: walk('.'), installed: fs.existsSync('node_modules/.installed'), nested: fs.existsSync('pkgs/a/node_modules/.installed') })
  if (has('--leave-child')) spawn(process.execPath, ['serve.mjs', '--child'], { stdio: 'ignore' })
  if (has('--first-exits')) {
    spawn(process.execPath, ['serve.mjs', '--child', '--serve', ...rest], { stdio: 'ignore' })
    setTimeout(() => process.exit(0), 100)
  } else if (has('--other-group')) {
    spawn(process.execPath, ['serve.mjs', '--child', '--serve', ...rest], { stdio: 'ignore', detached: true }).unref()
    setInterval(() => {}, 1000)
  } else serve()
}
`

const BLOCK = {
  web: {
    route: 'fixtures',
    fixtures_dir: 'fixtures',
    install: ['npm', 'ci'],
    serve: ['node', 'serve.mjs', '--host', '{host}', '--port', '{port}'],
    api_prefix: '/api',
    clock: '2030-03-14T09:30:00-05:00',
    timezone: 'America/Chicago',
    allow_hosts: ['fonts.example-cdn.test', 'static.example-cdn.test'],
    ignore_query: ['nocache'],
    width: 1280,
  },
}
const withWeb = extra => ({ web: { ...BLOCK.web, ...extra } })
const fixture = (request, body, status = 200) => JSON.stringify({ request, status, body })
const PAGE = lines => `<!doctype html><title>Demo</title>\n${lines.map(l => `<!-- ${l} -->`).join('\n')}\n`

let repoCount = 0
// Makes a repo whose origin/main holds `main` files, then one commit per entry of `commits`
// (each a map of file -> content; null deletes; { link: target } makes a symlink).
// Returns { dir, shas: [main, ...commits] }.
function makeRepo({ block = BLOCK, main = {}, commits = [] } = {}) {
  const dir = mk(`repo-${++repoCount}`)
  git(dir, 'init', '-q', '-b', 'main')
  const write = files => {
    for (const [file, content] of Object.entries(files)) {
      const p = path.join(dir, file)
      fs.rmSync(p, { force: true, recursive: true })
      if (content === null) continue
      fs.mkdirSync(path.dirname(p), { recursive: true })
      if (typeof content === 'object') fs.symlinkSync(content.link, p)
      else fs.writeFileSync(p, content)
    }
    git(dir, 'add', '-A')
    git(dir, 'commit', '-q', '-m', 'change', '--allow-empty')
    return git(dir, 'rev-parse', 'HEAD')
  }
  const base = {
    '.linear-project.json': JSON.stringify({ name: 'demo', ...(block ? { pictures: block } : {}) }, null, 2),
    'package.json': '{"name":"demo","private":true}\n',
    'package-lock.json': '{"lockfileVersion":3}\n',
    'serve.mjs': SERVE,
    'index.html': PAGE(['req: GET /api/notes']),
    'fixtures/notes.get.json': fixture('GET /api/notes', { notes: ['one'] }),
    ...main,
  }
  const shas = [write(base)]
  git(dir, 'update-ref', 'refs/remotes/origin/main', shas[0])
  git(dir, 'symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/main')
  for (const files of commits) shas.push(write(files))
  return { dir, shas }
}

// ---------- the stub browser ----------

// A made-up PNG whose one pixel's colour comes from `seed`, so different pages differ.
function png(seed) {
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
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), crcChunk('IHDR', ihdr),
    crcChunk('tEXt', Buffer.from('Comment\0stub', 'latin1')),
    crcChunk('IDAT', zlib.deflateSync(Buffer.from([0, r, g, b, 255]))), crcChunk('IEND', Buffer.alloc(0))])
}

// Replaces lib/browser.mjs. The page fetches the served index.html for real, then plays the
// requests its comments list through the tool's request rules:
//   req: METHOD URL [cookie]       a request (a relative URL is on the page's own origin)
//   redirect: URL -> URL           a request, then the hop its answer redirects to
//   nav: URL                       a navigation away
//   ws: URL                        a WebSocket
//   popup: URL                     a pop-up window
//   el: SELECTOR                   an element a click can find
//   onclick SELECTOR req: ...      a request the click makes
//   busy                           the page never goes quiet
//   hang                           opening the page never finishes
function stubBrowser({ found = '/stub/chrome', noBrowser = false } = {}) {
  const log = { launches: [], setups: [], decisions: [], fulfilled: {}, clicks: [], closed: 0, pagesClosed: 0 }
  return {
    log,
    findBrowser(opts) {
      log.find = opts
      if (noBrowser) throw Object.assign(new Error('no headless browser found'), { code: 'no_browser' })
      return found
    },
    async launchBrowser(opts) {
      log.launches.push(opts)
      return {
        async newPage(setup) {
          log.setups.push(setup)
          let handler = null
          let html = ''
          let base = ''
          const clicked = []
          const send = async req => {
            const full = { method: 'GET', headers: {}, isNavigation: false, kind: 'fetch', ...req }
            const d = await handler(full)
            log.decisions.push({ url: full.url, method: full.method, kind: full.kind, action: d.action, headers: d.headers })
            if (d.action === 'fulfill') log.fulfilled[full.url] = { status: d.status, body: JSON.parse(Buffer.from(d.body).toString('utf8') || 'null') }
            return d
          }
          const lines = () => [...html.matchAll(/<!-- (.*?) -->/g)].map(m => m[1])
          const play = async line => {
            let m
            if ((m = /^req: (\S+) (\S+)( cookie)?$/.exec(line))) {
              await send({ method: m[1], url: new URL(m[2], base).href, headers: m[3] ? { Cookie: 'session=private', Accept: 'text/css' } : {} })
            } else if ((m = /^redirect: (\S+) -> (\S+)$/.exec(line))) {
              const first = await send({ url: m[1] })
              if (first.action === 'continue') await send({ url: m[2], redirectedFrom: m[1] })
            } else if ((m = /^nav: (\S+)$/.exec(line))) {
              await send({ url: m[1], isNavigation: true, kind: 'document' })
            } else if ((m = /^ws: (\S+)$/.exec(line))) {
              await send({ url: m[1], kind: 'websocket' })
            } else if ((m = /^popup: (\S+)$/.exec(line))) {
              await send({ url: m[1], isNavigation: true, kind: 'popup' })
            }
          }
          return {
            onRequest(fn) { handler = fn },
            async goto(url) {
              base = url
              const d = await send({ url, isNavigation: true, kind: 'document' })
              if (d.action !== 'continue') return
              html = await (await fetch(url)).text()
              if (lines().includes('hang')) return new Promise(() => {})
              for (const line of lines()) await play(line)
            },
            async settle({ shouldStop = () => false } = {}) {
              if (!lines().includes('busy')) return
              for (let t = 0; t < 300; t += 20) {
                if (shouldStop()) return
                await sleep(20)
              }
              throw Object.assign(new Error('capture_failed: the page did not go quiet'), { code: 'capture_failed' })
            },
            async click(selector) {
              log.clicks.push(selector)
              if (!lines().includes(`el: ${selector}`)) return false
              clicked.push(selector)
              for (const line of lines()) {
                const m = /^onclick (\S+) (req: .*)$/.exec(line)
                if (m && m[1] === selector) await play(m[2])
              }
              return true
            },
            async screenshot() { return png(html + clicked.join('|') + setup.width) },
            async close() { log.pagesClosed++ },
          }
        },
        async close() { log.closed++ },
      }
    },
  }
}

let issueCount = 0
const freshOut = () => scratchDir({ repo: 'demo', issue: `T-${++issueCount}` })

// browser: null runs the real browser layer (lib/browser.mjs).
async function capture(repo, args, { browser = stubBrowser(), env = PARENT_ENV, cwd = repo.dir, limits } = {}) {
  clearCalls()
  let stdout = ''
  let stderr = ''
  const result = await run(args, {
    cwd,
    env,
    browser: browser ?? undefined,
    // A short TERM grace keeps the cases that wait it out quick; the default is 3 s.
    limits: { termGraceMs: 300, ...limits },
    stdout: { write: s => { stdout += s } },
    stderr: { write: s => { stderr += s } },
  })
  const c = calls()
  for (const x of c) if (x.pid) started.add(x.pid)
  return { ...result, stdout, stderr, browser, calls: c }
}
const ok = r => {
  assert.equal(r.result?.ok, true, `capture failed: ${JSON.stringify(r.result)}\n${r.stderr}`)
  return r.result
}
const failed = (r, code, message) => {
  assert.equal(r.result?.ok, false, `wanted ${code}, capture passed: ${JSON.stringify(r.result)}`)
  assert.equal(r.result.code, code, `wanted ${code}, got ${r.result.code}: ${r.result.message}`)
  if (message) assert.match(r.result.message, message)
  assert.notEqual(r.exitCode, 0)
  return r.result
}
// Nothing started: no browser, no install, no server, no exported copy.
const nothingStarted = r => {
  assert.equal(r.browser.log.launches.length, 0, 'a browser was launched')
  assert.deepEqual(r.calls, [], 'an install or serve command ran')
  assert.deepEqual(workDirs(), [], 'an exported copy was made')
}
const capturePair = (repo, extra = [], opts) => capture(repo, ['--before', repo.shas[0], '--after', repo.shas[1], '--path', '/', '--out', freshOut(), ...extra], opts)

// ---------- refusals before anything starts (R4) ----------

const basic = makeRepo({ commits: [{ 'index.html': PAGE(['req: GET /api/notes', 'el: #done']) }] })
const [B1, A1] = basic.shas
const args = (extra = []) => ['--before', B1, '--after', A1, '--path', '/', '--out', freshOut(), ...extra]

await test('attaching to a running server is refused before anything starts', async () => {
  for (const extra of [['--url', 'http://127.0.0.1:5173'], ['--port', '5173'], ['--host', '127.0.0.1'], ['--url=http://127.0.0.1:5173'], ['--port=5173'], ['--host=0.0.0.0'], ['--attach'], ['--base-url', 'http://127.0.0.1:5173']]) {
    const r = await capture(basic, args(extra))
    failed(r, 'attach_refused')
    nothingStarted(r)
  }
})

await test('a path with a scheme, a host or // is refused before anything starts', async () => {
  for (const p of ['http://127.0.0.1:5173/', 'https://app.example.com/inbox', '//app.example.com/inbox', '/inbox//x', 'app.example.com/inbox', 'inbox', 'javascript:alert(1)', '/a\\b', '']) {
    const r = await capture(basic, ['--before', B1, '--after', A1, '--path', p, '--out', freshOut()])
    failed(r, 'bad_path')
    nothingStarted(r)
  }
})

await test('the real command refuses --url too, and prints the refusal as JSON', async () => {
  const r = spawnSync(process.execPath, [path.join(HERE, 'web-capture.mjs'), '--url', 'http://127.0.0.1:5173', '--path', '/', '--after', A1, '--out', freshOut()], { cwd: basic.dir, encoding: 'utf8', env: { ...process.env, ...PARENT_ENV } })
  assert.notEqual(r.status, 0)
  const out = JSON.parse(r.stdout)
  assert.equal(out.ok, false)
  assert.equal(out.code, 'attach_refused')
})

await test('more than three clicks, a selector outside the allowed characters and a width other than 1280 or 390 are refused', async () => {
  let r = await capture(basic, args(['--click', '#a', '--click', '#b', '--click', '#c', '--click', '#d']))
  failed(r, 'bad_click')
  nothingStarted(r)
  for (const sel of ["#a'", 'a(b)', '#a;b', 'a{b}', '#a\nb', 'a`b`', '#a$b', '']) {
    r = await capture(basic, args(['--click', sel]))
    failed(r, 'bad_click')
    nothingStarted(r)
  }
  for (const w of ['800', '1280px', '0', '391']) {
    r = await capture(basic, args(['--width', w]))
    failed(r, 'bad_width')
    nothingStarted(r)
  }
  // Every allowed character, at 390 wide, passes.
  const sel = 'button[data-tab="done"] > span.label_x-1'
  const repo = makeRepo({ commits: [{ 'index.html': PAGE(['req: GET /api/notes', `el: ${sel}`]) }] })
  r = await capture(repo, ['--before', repo.shas[0], '--after', repo.shas[1], '--path', '/inbox', '--click', sel, '--width', '390', '--out', freshOut()])
  const res = ok(r)
  assert.ok(res.pictures.every(p => p.width === 390))
  assert.equal(r.browser.log.setups[0].width, 390)
})

await test('an unknown flag, a missing --out, --no-before with --before, a bad --name and a bad commit are refused', async () => {
  let r = await capture(basic, args(['--headful']))
  failed(r, 'bad_arg')
  nothingStarted(r)
  r = await capture(basic, ['--before', B1, '--after', A1, '--path', '/'])
  failed(r, 'bad_arg')
  r = await capture(basic, args(['--no-before']))
  failed(r, 'bad_arg')
  r = await capture(basic, ['--after', A1, '--path', '/', '--out', freshOut()])
  failed(r, 'bad_arg', /--before|--no-before/)
  for (const name of ['../up', 'a/b', '-dash', 'sp ace', '']) {
    r = await capture(basic, args(['--name', name]))
    failed(r, 'bad_name')
    nothingStarted(r)
  }
  for (const c of ['nope0123', '-x', 'HEAD;rm']) {
    r = await capture(basic, ['--before', B1, '--after', c, '--path', '/', '--out', freshOut()])
    failed(r, 'bad_commit')
    nothingStarted(r)
  }
})

await test('an output folder that breaks the scratch rules is refused before anything starts (R8)', async () => {
  let r = await capture(basic, ['--before', B1, '--after', A1, '--path', '/', '--out', path.join(basic.dir, 'shots')])
  failed(r, 'in_git')
  nothingStarted(r)
  r = await capture(basic, ['--before', B1, '--after', A1, '--path', '/', '--out', path.join(T, 'elsewhere')])
  failed(r, 'outside_scratch')
  nothingStarted(r)
})

await test('the tool runs only from the repo root', async () => {
  fs.mkdirSync(path.join(basic.dir, 'sub'), { recursive: true })
  const r = await capture(basic, args(), { cwd: path.join(basic.dir, 'sub') })
  failed(r, 'not_repo_root')
  nothingStarted(r)
})

await test('a serve or install command that names supabase or docker is refused (R4, R9)', async () => {
  for (const block of [
    withWeb({ serve: ['npx', 'supabase', 'start', '{host}', '{port}'] }),
    withWeb({ install: ['docker', 'compose', 'up'] }),
    withWeb({ serve: ['sh', '-c', 'DOCKER_HOST=x node serve.mjs', '{host}', '{port}'] }),
  ]) {
    const repo = makeRepo({ block, commits: [{}] })
    const r = await capturePair(repo)
    failed(r, 'refused_command')
    nothingStarted(r)
  }
})

await test('route check_app answers "not built"; no pictures.web block answers cannot_open', async () => {
  let repo = makeRepo({ block: { web: { route: 'check_app' } }, commits: [{}] })
  let r = await capturePair(repo)
  failed(r, 'check_app', /not built: no screen needs it yet/)
  nothingStarted(r)
  // No pictures key at all, and a pictures block with no web part.
  for (const block of [null, {}]) {
    repo = makeRepo({ block, commits: [{}] })
    r = await capturePair(repo)
    failed(r, 'cannot_open')
    nothingStarted(r)
  }
  repo = makeRepo({ main: { '.linear-project.json': null }, commits: [{}] })
  r = await capturePair(repo)
  failed(r, 'cannot_open')
  nothingStarted(r)
})

await test('no headless browser answers no_browser before any install', async () => {
  const r = await capture(basic, args(), { browser: stubBrowser({ noBrowser: true }) })
  failed(r, 'no_browser')
  nothingStarted(r)
})

// ---------- a whole capture ----------

await test('a pair is taken, cleaned and recorded from fixtures', async () => {
  const out = freshOut()
  const r = await capture(basic, ['--before', B1, '--after', A1, '--path', '/', '--out', out])
  const res = ok(r)
  assert.equal(r.exitCode, 0)
  assert.deepEqual(JSON.parse(r.stdout), res)
  const recorded = readRun(out)
  assert.equal(recorded.tool, 'web-capture')
  assert.equal(recorded.pictures.length, 2)
  const bySide = Object.fromEntries(res.pictures.map(p => [p.side, p]))
  assert.equal(bySide.before.commit, B1)
  assert.equal(bySide.after.commit, A1)
  assert.equal(bySide.before.name, 'root-1280-before')
  for (const p of recorded.pictures) {
    assert.equal(p.source, 'fixtures')
    assert.equal(p.width, 1280)
    assert.equal(p.clock, BLOCK.web.clock)
    assert.ok(fs.existsSync(p.path))
    assert.ok(res.pictures.some(q => q.path === p.path && q.sha256 === p.sha256))
  }
  // The stub's PNG carried a text chunk; the cleaner dropped it.
  for (const p of res.pictures) assert.ok(!fs.readFileSync(p.path).includes(Buffer.from('tEXt')))
  assert.deepEqual(r.browser.log.fulfilled[r.browser.log.decisions.find(d => d.url.includes('/api/notes')).url].body, { notes: ['one'] })
  assert.equal(r.browser.log.closed, r.browser.log.launches.length, 'every browser was closed')
  // A fresh empty profile in the tool's own folder, never a user profile; PATH as given to children.
  for (const l of r.browser.log.launches) {
    assert.ok(l.profileDir.startsWith(TMP + path.sep), l.profileDir)
    assert.equal(l.path, CHILD_PATH)
  }
})

await test('--name names the pictures', async () => {
  const out = freshOut()
  const res = ok(await capture(basic, ['--before', B1, '--after', A1, '--path', '/', '--name', 'front_page.v2', '--out', out]))
  assert.deepEqual(res.pictures.map(p => p.name).sort(), ['front_page.v2-after', 'front_page.v2-before'])
  assert.deepEqual(readRun(out).pictures.map(p => p.name).sort(), ['front_page.v2-after', 'front_page.v2-before'])
})

await test('the serve command gets only the allow-listed environment, on 127.0.0.1 and a free port (R4)', async () => {
  const r = await capture(basic, args())
  ok(r)
  const serves = r.calls.filter(c => c.kind === 'serve')
  assert.equal(serves.length, 2)
  for (const s of serves) {
    assert.deepEqual(envNames(s.env), ['HOME', 'NODE_ENV', 'PATH', 'PORT'])
    assert.equal(s.env.PATH, CHILD_PATH)
    assert.ok(!s.env.PATH.split(':').some(p => !p.startsWith('/')), 'no relative PATH entry')
    assert.notEqual(s.env.HOME, HOME)
    assert.ok(s.env.HOME.startsWith(TMP + path.sep), 'HOME is a scratch folder')
    assert.equal(s.argv[s.argv.indexOf('--host') + 1], '127.0.0.1')
    assert.equal(s.argv[s.argv.indexOf('--port') + 1], s.env.PORT)
    assert.ok(Number(s.env.PORT) > 0)
    noSecrets(s)
  }
  const own = r.browser.log.decisions.find(d => d.kind === 'document').url
  assert.match(own, /^http:\/\/127\.0\.0\.1:\d+\/$/)
})

await test('the install runs with --ignore-scripts and --prefer-offline last, in the allow-listed environment plus the npm cache', async () => {
  const r = await capture(basic, args())
  ok(r)
  const installs = r.calls.filter(c => c.kind === 'install')
  assert.equal(installs.length, 1, 'two commits with the same lockfiles share one install')
  const [i] = installs
  assert.deepEqual(i.argv, ['ci', '--ignore-scripts', '--prefer-offline'])
  assert.deepEqual(envNames(i.env), ['HOME', 'NODE_ENV', 'PATH', 'npm_config_cache'])
  assert.equal(i.env.npm_config_cache, path.join(HOME, '.npm'))
  assert.equal(i.env.PATH, CHILD_PATH)
  assert.notEqual(i.env.HOME, HOME)
  noSecrets(i)
  for (const s of r.calls.filter(c => c.kind === 'serve')) assert.equal(s.installed, true)
  // Flags in the block come before the two the tool adds.
  const repo = makeRepo({ block: withWeb({ install: ['npm', 'ci', '--no-audit'] }), commits: [{}] })
  const r2 = await capturePair(repo)
  ok(r2)
  assert.deepEqual(r2.calls.find(c => c.kind === 'install').argv, ['ci', '--no-audit', '--ignore-scripts', '--prefer-offline'])
})

await test('a lockfile changed in a subfolder, or at the root, means a second install', async () => {
  for (const change of [{ 'package-lock.json': '{"lockfileVersion":3,"packages":{"a":{}}}\n' }, { 'pkgs/a/package-lock.json': '{"lockfileVersion":3,"packages":{"b":{}}}\n' }]) {
    const repo = makeRepo({ main: { 'pkgs/a/package.json': '{}', 'pkgs/a/package-lock.json': '{"lockfileVersion":3}\n' }, commits: [change] })
    const r = await capturePair(repo)
    ok(r)
    assert.equal(r.calls.filter(c => c.kind === 'install').length, 2)
  }
})

await test('a shared install keeps node_modules folders at every depth', async () => {
  const repo = makeRepo({ main: { 'pkgs/a/package.json': '{}', 'pkgs/a/index.js': 'old\n' }, commits: [{ 'pkgs/a/index.js': 'new\n', 'index.html': PAGE(['req: GET /api/notes', 'el: #x']) }] })
  const r = await capturePair(repo)
  ok(r)
  assert.equal(r.calls.filter(c => c.kind === 'install').length, 1)
  const serves = r.calls.filter(c => c.kind === 'serve')
  assert.deepEqual(serves.map(s => s.nested), [true, true])
  assert.deepEqual(serves.map(s => s.installed), [true, true])
})

await test('an install that fails stops with install_failed; a serve command that fails stops with serve_failed', async () => {
  let repo = makeRepo({ block: withWeb({ install: ['npm', 'fail'] }), commits: [{}] })
  let r = await capturePair(repo)
  failed(r, 'install_failed', /made-up install failure/)
  repo = makeRepo({ block: withWeb({ serve: ['node', 'missing.mjs', '{host}', '{port}'] }), commits: [{}] })
  r = await capturePair(repo)
  failed(r, 'serve_failed')
})

await test('.env files in any letter case are removed before install', async () => {
  const repo = makeRepo({ main: { '.env': 'API_KEY=fake-value\n', '.env.local': 'TOKEN=fake-value\n', 'sub/.env.production': 'X=fake\n', 'sub/keep.txt': 'keep\n' }, commits: [{ '.env': null, '.ENV': 'Y=fake\n', 'sub/.Env.local': 'Z=fake\n' }] })
  const r = await capturePair(repo)
  ok(r)
  for (const c of r.calls.filter(x => x.paths)) {
    const envs = Object.keys(c.paths).filter(p => path.basename(p).toLowerCase().startsWith('.env'))
    assert.deepEqual(envs, [], `${c.kind} saw ${envs}`)
    assert.equal(c.paths['sub/keep.txt'], 'file')
  }
})

await test('a symlink leading outside the export is removed; one inside stays; a symlinked fixtures folder is refused', async () => {
  const outside = path.join(mk('outside'), 'secret.txt')
  fs.writeFileSync(outside, 'made-up secret\n')
  const repo = makeRepo({ main: { 'public/leak': { link: outside }, 'public/up': { link: '../../..' }, 'inside-link': { link: 'index.html' }, 'fixtures/leak.get.json': { link: outside } }, commits: [{}] })
  const r = await capturePair(repo)
  ok(r)
  for (const c of r.calls.filter(x => x.paths)) {
    assert.equal(c.paths['public/leak'], undefined)
    assert.equal(c.paths['public/up'], undefined)
    assert.equal(c.paths['inside-link'], 'link')
  }
  const linked = makeRepo({ main: { 'real-fixtures/notes.get.json': fixture('GET /api/notes', { notes: [] }), fixtures: { link: 'real-fixtures' } }, commits: [{}] })
  failed(await capturePair(linked), 'symlink_refused')
})

await test('a serve command listening beyond 127.0.0.1 is stopped with serve_exposed', async () => {
  const outside = Object.values(os.networkInterfaces()).flat().find(a => a && !a.internal && a.family === 'IPv4')
  if (!outside) return SKIP
  const repo = makeRepo({ block: withWeb({ serve: ['node', 'serve.mjs', '--bind-all', '--host', '{host}', '--port', '{port}'] }), commits: [{}] })
  failed(await capturePair(repo), 'serve_exposed')
})

await test('the whole server group is ended: a TERM-ignoring child, and a first process that exits while the server stays up', async () => {
  let repo = makeRepo({ block: withWeb({ serve: ['node', 'serve.mjs', '--leave-child', '--host', '{host}', '--port', '{port}'] }), commits: [{}] })
  let r = await capturePair(repo)
  ok(r)
  let children = r.calls.filter(c => c.kind === 'child').map(c => c.pid)
  assert.equal(children.length, 2)
  for (const pid of children) assert.ok(await waitDead(pid, 1000), `child ${pid} is still running`)
  repo = makeRepo({ block: withWeb({ serve: ['node', 'serve.mjs', '--first-exits', '--host', '{host}', '--port', '{port}'] }), commits: [{}] })
  r = await capturePair(repo)
  ok(r)
  children = r.calls.filter(c => c.kind === 'child').map(c => c.pid)
  assert.equal(children.length, 2)
  for (const pid of children) assert.ok(await waitDead(pid, 1000), `server ${pid} is still running`)
})

await test("a listener outside the serve command's process group is refused with serve_failed", async () => {
  const repo = makeRepo({ block: withWeb({ serve: ['node', 'serve.mjs', '--other-group', '--host', '{host}', '--port', '{port}'] }), commits: [{}] })
  const r = await capturePair(repo)
  for (const c of r.calls.filter(x => x.kind === 'child')) { started.add(c.pid); try { process.kill(c.pid, 'SIGKILL') } catch {} }
  failed(r, 'serve_failed', /not the serve command's|cannot confirm/)
  assert.equal(r.browser.log.launches.length, 0, 'no page was opened')
})

await test('work folders a dead capture left are swept; a live one stays; a leftover process is killed only when it names its folder', async () => {
  const dead = path.join(TMP, 'web-capture-dead01')
  const live = path.join(TMP, 'web-capture-live01')
  fs.mkdirSync(path.join(dead, 'app'), { recursive: true })
  fs.mkdirSync(live)
  fs.writeFileSync(path.join(dead, 'owner.json'), JSON.stringify({ pid: deadPid }))
  fs.writeFileSync(path.join(live, 'owner.json'), JSON.stringify({ pid: process.pid }))
  const leftover = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)', path.join(dead, 'app')], { stdio: 'ignore' })
  const bystander = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)', 'web-capture-other'], { stdio: 'ignore' })
  started.add(leftover.pid)
  started.add(bystander.pid)
  await sleep(200)
  try {
    ok(await capture(basic, args()))
    assert.ok(!fs.existsSync(dead), 'the dead capture\'s folder is gone')
    assert.ok(fs.existsSync(live), 'a live capture\'s folder stays')
    assert.ok(await waitDead(leftover.pid, 2000), 'the process naming the dead folder was killed')
    assert.ok(alive(bystander.pid), 'a process that does not name it was left alone')
    assert.deepEqual(sweepWorkDirs(TMP), [])
  } finally {
    fs.rmSync(live, { recursive: true, force: true })
    bystander.kill('SIGKILL')
  }
})

await test('SIGTERM mid-install ends the install group and the work folder, prints interrupted and exits 143', async () => {
  const slowBin = mk('slowbin')
  const slowLog = path.join(T, 'slow.jsonl')
  fs.writeFileSync(path.join(slowBin, 'npm'), `#!/usr/bin/env node
require('node:fs').appendFileSync(${JSON.stringify(slowLog)}, JSON.stringify({ pid: process.pid }) + '\\n')
process.on('SIGTERM', () => {})
setInterval(() => {}, 1000)
`, { mode: 0o755 })
  const exe = path.join(mk('cli-browser'), 'chrome')
  fs.writeFileSync(exe, '#!/bin/sh\nexit 1\n', { mode: 0o755 })
  const cfg = path.join(mk('cli-cfg'), 'pictures.json')
  fs.writeFileSync(cfg, JSON.stringify({ pictures: withWeb({ browser: exe }) }))
  const child = spawn(process.execPath, [path.join(HERE, 'web-capture.mjs'), '--config', cfg, '--before', B1, '--after', A1, '--path', '/', '--out', freshOut()], {
    cwd: basic.dir, env: { ...PARENT_ENV, PATH: `${slowBin}:${process.env.PATH}`, TMPDIR: TMP }, stdio: ['ignore', 'pipe', 'pipe'],
  })
  started.add(child.pid)
  let out = ''
  child.stdout.on('data', d => { out += d })
  const exited = new Promise(r => child.on('exit', (code, signal) => r({ code, signal })))
  for (let t = 0; t < 10000 && !readLog(slowLog).length; t += 50) await sleep(50)
  const [{ pid: npmPid }] = readLog(slowLog)
  started.add(npmPid)
  assert.ok(workDirs().length === 1, 'the capture has its work folder')
  child.kill('SIGTERM')
  const { code } = await exited
  assert.equal(code, 143)
  assert.equal(JSON.parse(out).code, 'interrupted')
  assert.ok(await waitDead(npmPid, 2000), 'the install was killed')
  assert.deepEqual(workDirs(), [])
})

// ---------- the network rules (R4) ----------

const netRepo = lines => makeRepo({ commits: [{ 'index.html': PAGE(['req: GET /api/notes', ...lines]) }] })
const netCapture = async (lines, opts) => {
  const repo = netRepo(lines)
  const out = freshOut()
  const r = await capture(repo, ['--no-before', '--after', repo.shas[1], '--path', '/', '--out', out], opts)
  return { r, out }
}
const noPictures = out => throwsCode(() => readRun(out), 'no_marker')

await test('a request to a host off the allow-list stops the capture with refused_host', async () => {
  const { r, out } = await netCapture(['req: GET https://tracker.example.net/pixel.gif'])
  failed(r, 'refused_host', /tracker\.example\.net/)
  assert.equal(r.browser.log.decisions.find(d => d.url.includes('tracker')).action, 'abort')
  noPictures(out)
  assert.equal(r.browser.log.closed, r.browser.log.launches.length)
})

await test('a navigation to a production address, or a pop-up, is refused the same way', async () => {
  let { r, out } = await netCapture(['nav: https://app.example.com/inbox'])
  failed(r, 'refused_host', /app\.example\.com/)
  noPictures(out)
  // Even an allowed host may not be navigated to.
  ;({ r } = await netCapture(['nav: https://fonts.example-cdn.test/']))
  failed(r, 'refused_host', /fonts\.example-cdn\.test/)
  ;({ r } = await netCapture(['popup: http://127.0.0.1:9/x']))
  failed(r, 'refused_host', /pop-up/)
})

await test('a font host GET goes on with its Cookie header dropped; anything else to it is refused', async () => {
  let { r } = await netCapture(['req: GET https://fonts.example-cdn.test/css2?family=Demo cookie', 'redirect: https://static.example-cdn.test/a.woff2 -> https://static.example-cdn.test/b.woff2'])
  ok(r)
  const font = r.browser.log.decisions.find(d => d.url.startsWith('https://fonts.example-cdn.test/'))
  assert.equal(font.action, 'continue')
  assert.deepEqual(font.headers, { Accept: 'text/css' })
  assert.equal(r.browser.log.decisions.filter(d => d.url.includes('static.example-cdn.test') && d.action === 'continue').length, 2)
  for (const line of ['req: POST https://fonts.example-cdn.test/css2', 'req: GET http://fonts.example-cdn.test/css2', 'req: GET https://fonts.example-cdn.test:8443/css2', 'req: GET https://sub.fonts.example-cdn.test/css2']) {
    ;({ r } = await netCapture([line]))
    failed(r, 'refused_host')
  }
})

await test("a font host's redirect to a host off the list is refused at that hop", async () => {
  const { r, out } = await netCapture(['redirect: https://fonts.example-cdn.test/css2 -> https://elsewhere.example.org/css2'])
  failed(r, 'refused_host', /elsewhere\.example\.org/)
  const hops = r.browser.log.decisions.filter(d => d.url.includes('example'))
  assert.deepEqual(hops.map(d => d.action), ['continue', 'abort'])
  noPictures(out)
})

await test("a request to loopback on a port other than the tool's own is refused; the own origin and /apiary pass unanswered", async () => {
  for (const line of ['req: GET http://127.0.0.1:1/api/notes', 'req: GET http://localhost/x', 'req: GET http://[::1]/x', 'ws: ws://127.0.0.1:1/socket', 'ws: wss://tracker.example.net/socket']) {
    const { r } = await netCapture([line])
    failed(r, 'refused_host')
  }
  const { r } = await netCapture(['req: GET /src/main.js', 'req: GET data:text/plain,hi', 'req: GET /apiary/hive.js', 'req: GET /apix'])
  ok(r)
  for (const p of ['/apiary/hive.js', '/apix']) assert.equal(r.browser.log.decisions.find(d => d.url.endsWith(p)).action, 'continue', `${p} is not under /api`)
})

await test('a recorded stop wins over a page that never goes quiet', async () => {
  const { r } = await netCapture(['busy', 'req: GET /api/missing'])
  failed(r, 'fixture_missing', /GET \/api\/missing/)
})

await test('a capture over its time limit fails with capture_failed and its browser is closed', async () => {
  const { r } = await netCapture(['hang'], { limits: { captureMs: 400 } })
  failed(r, 'capture_failed', /took over/)
  assert.equal(r.browser.log.closed, 1)
})

// ---------- fixtures ----------

await test('fixture picking: method and path, exact query, ignore_query, same parameter names, 2xx first, plainest name', () => {
  const dir = mk('fx-pick')
  const files = {
    'log.get.json': fixture('GET /api/log?date=2030-03-14&uid=7', { pick: 'date-uid' }),
    'log.range.get.json': fixture('GET /api/log?from=a&to=b', { pick: 'range' }),
    // The error twin has the plainer name: only the status rule can pick the 2xx.
    'notes.json': fixture('GET /api/notes', { pick: 'notes-error' }, 500),
    'notes.get.json': fixture('GET /api/notes', { pick: 'notes-plain' }),
    'notes-alt.get.json': fixture('GET /api/notes', { pick: 'notes-alt' }),
    'notes.post.json': fixture('POST /api/notes {"text":"made-up"}', { pick: 'notes-post' }, 201),
    'agenda.get.json': fixture('GET /api/agenda?date=2030-03-14', { pick: 'agenda-exact' }),
    'agenda.other.get.json': fixture('GET /api/agenda?date=2030-03-15', { pick: 'agenda-other' }),
    'feed.get.json': fixture('GET /api/feed?nocache=1', { pick: 'feed' }),
    'only-error.get.json': fixture('GET /api/broken', { pick: 'broken' }, 503),
    'readme.txt': 'not a fixture',
    'garbage.json': '{ not json',
    'no-request.json': '{"status":200}',
  }
  for (const [f, c] of Object.entries(files)) fs.writeFileSync(path.join(dir, f), c)
  const all = fixtures.readFixtures(dir)
  assert.equal(all.length, 10)
  const pick = (method, url) => fixtures.pickFixture(all, { method, url }, { ignoreQuery: ['nocache'] })?.body?.pick ?? null
  assert.equal(pick('GET', 'http://127.0.0.1:9/api/notes'), 'notes-plain', 'a 2xx beats an error twin, even one with a plainer name')
  assert.equal(pick('GET', 'http://127.0.0.1:9/api/notes?nocache=1'), 'notes-plain', 'nocache is dropped first')
  assert.equal(pick('GET', 'http://127.0.0.1:9/api/feed'), 'feed', 'ignore_query is dropped from the fixture too')
  assert.equal(pick('POST', 'http://127.0.0.1:9/api/notes'), 'notes-post', 'the method must match; a request line may carry a body')
  assert.equal(pick('DELETE', 'http://127.0.0.1:9/api/notes'), null)
  assert.equal(pick('GET', 'http://127.0.0.1:9/api/notes/1'), null, 'the path must match')
  assert.equal(pick('GET', 'http://127.0.0.1:9/api/agenda?date=2030-03-15'), 'agenda-other', 'an exact query wins')
  assert.equal(pick('GET', 'http://127.0.0.1:9/api/agenda?date=2030-03-16&nocache=2'), 'agenda-exact', 'same parameter names, plainest name')
  assert.equal(pick('GET', 'http://127.0.0.1:9/api/log?date=2030-03-14'), null, 'no fixture of a different shape is taken')
  assert.equal(pick('GET', 'http://127.0.0.1:9/api/log?uid=7&date=2030-03-14'), 'date-uid', 'parameter order does not matter')
  assert.equal(pick('GET', 'http://127.0.0.1:9/api/log?from=x&to=y'), 'range')
  assert.equal(pick('GET', 'http://127.0.0.1:9/api/broken'), 'broken', 'an error fixture answers when it is the only one')
  // The plainest-name rule alone, among 2xx files.
  assert.equal(fixtures.pickFixture(all.filter(f => f.file !== 'notes.json'), { method: 'GET', url: '/api/notes' })?.body?.pick, 'notes-plain')
  assert.equal(fixtures.requestKey('GET', 'http://127.0.0.1:9/api/log?date=2030-03-14&nocache=3', ['nocache']), 'GET /api/log?date=2030-03-14')
  assert.equal(fixtures.routeOf('GET /api/log?date=1'), 'GET /api/log')
  assert.deepEqual(fixtures.readFixtures(path.join(dir, 'missing')), [])
})

await test('fixture files whose names differ only by letter case are refused', () => {
  const dir = mk('fx-case')
  fs.writeFileSync(path.join(dir, 'Notes.get.json'), fixture('GET /api/notes', 1))
  fs.writeFileSync(path.join(dir, 'notes.get.json'), fixture('GET /api/notes', 2))
  if (fs.readdirSync(dir).length < 2) return SKIP
  throwsCode(() => fixtures.readFixtures(dir), 'fixture_case_clash')
})

await test('readFixtureBody reads one fixture body by plain file name', () => {
  const dir = mk('fx-body')
  fs.writeFileSync(path.join(dir, 'agenda.get.json'), fixture('GET /api/agenda', { items: [1, 2] }))
  fs.writeFileSync(path.join(dir, 'plain.json'), '{"items":[]}')
  fs.symlinkSync(path.join(dir, 'agenda.get.json'), path.join(dir, 'linked.json'))
  assert.deepEqual(fixtures.readFixtureBody(dir, 'agenda.get.json'), { items: [1, 2] })
  throwsCode(() => fixtures.readFixtureBody(dir, '../agenda.get.json'), 'bad_fixture')
  throwsCode(() => fixtures.readFixtureBody(dir, 'sub/agenda.get.json'), 'bad_fixture')
  throwsCode(() => fixtures.readFixtureBody(dir, 'plain.json'), 'bad_fixture')
  throwsCode(() => fixtures.readFixtureBody(dir, 'linked.json'), 'bad_fixture')
  throwsCode(() => fixtures.readFixtureBody(dir, 'gone.json'), 'fixture_missing')
})

await test('a write the page makes after a click is answered from a fixture whose request line carries a body', async () => {
  const repo = makeRepo({ main: { 'fixtures/notes.post.json': fixture('POST /api/notes {"text":"made-up note"}', { saved: true }, 201) }, commits: [{ 'index.html': PAGE(['req: GET /api/notes', 'el: #save', 'onclick #save req: POST /api/notes']) }] })
  const r = await capture(repo, ['--no-before', '--after', repo.shas[1], '--path', '/', '--click', '#save', '--out', freshOut()])
  ok(r)
  const post = Object.entries(r.browser.log.fulfilled).find(([u]) => u.endsWith('/api/notes') && r.browser.log.decisions.some(d => d.url === u && d.method === 'POST'))
  assert.ok(post, 'the POST was fulfilled')
  assert.deepEqual(r.browser.log.fulfilled[post[0]], { status: 201, body: { saved: true } })
})

await test('no fixture stops the capture with fixture_missing naming the request', async () => {
  let { r, out } = await netCapture(['req: GET /api/log'])
  failed(r, 'fixture_missing', /^fixture_missing: GET \/api\/log$/)
  noPictures(out)
  ;({ r } = await netCapture(['req: GET /api/log?date=2030-03-14']))
  failed(r, 'fixture_missing', /GET \/api\/log\?date=2030-03-14/)
  assert.ok(!r.browser.log.decisions.some(d => d.url.includes('/api/') && d.action === 'continue'))
})

await test('a fixture present only at the after commit answers the before too, and the manifest names the after commit', async () => {
  const repo = makeRepo({
    main: { 'index.html': PAGE(['req: GET /api/notes', 'req: GET /api/archive?nocache=9']) },
    commits: [{ 'fixtures/archive.get.json': fixture('GET /api/archive', { archived: 3 }), 'index.html': PAGE(['req: GET /api/notes', 'req: GET /api/archive?nocache=9', 'el: #x']) }],
  })
  const [before, after] = repo.shas
  const out = freshOut()
  const res = ok(await capturePair(repo, [], {}).then(r => r).catch(e => { throw e }))
  void out
  const pics = readRun(res.dir).pictures
  assert.equal(pics.length, 2)
  const b = pics.find(p => p.commit === before)
  const a = pics.find(p => p.commit === after)
  assert.equal(b.details.routes['GET /api/archive'], after)
  assert.equal(b.details.routes['GET /api/notes'], before)
  assert.equal(a.details.routes['GET /api/archive'], after)
  assert.deepEqual(res.routes_from_after, ['GET /api/archive'])
})

await test('two queries on one path are recorded apart, and the path is listed when the after commit answered either', async () => {
  const repo = makeRepo({
    main: { 'fixtures/log.day.get.json': fixture('GET /api/log?day=1', { day: 1 }), 'index.html': PAGE(['req: GET /api/log?page=2', 'req: GET /api/log?day=1']) },
    commits: [{ 'fixtures/log.page.get.json': fixture('GET /api/log?page=2', { page: 2 }) }],
  })
  const [before, after] = repo.shas
  const res = ok(await capturePair(repo))
  const b = readRun(res.dir).pictures.find(p => p.commit === before)
  assert.equal(b.details.routes['GET /api/log?page=2'], after)
  assert.equal(b.details.routes['GET /api/log?day=1'], before)
  assert.deepEqual(res.routes_from_after, ['GET /api/log'])
})

await test('manifest details too long for the library are trimmed, and the capture still records', async () => {
  const many = Array.from({ length: 160 }, (_, i) => `req: GET /api/notes?item=entry-number-${i}`)
  const repo = makeRepo({ main: { 'fixtures/notes.item.get.json': fixture('GET /api/notes?item=0', { one: 1 }), 'index.html': PAGE(many) }, commits: [{ 'index.html': PAGE([...many, 'el: #x']) }] })
  const res = ok(await capturePair(repo))
  for (const p of readRun(res.dir).pictures) {
    assert.equal(p.details.routes_truncated, true)
    assert.ok(JSON.stringify(p.details).length <= 4096)
  }
  const d = fitDetails({ side: 'after' }, Object.fromEntries(Array.from({ length: 300 }, (_, i) => [`GET /api/x?i=${i}`, 'b'.repeat(40)])), 'a'.repeat(40))
  assert.ok(JSON.stringify(d).length <= 4096)
})

// ---------- page settings, clicks and names ----------

await test('the clock and time zone come from the block; reduced motion is asked for', async () => {
  const r = await capture(basic, args())
  ok(r)
  for (const s of r.browser.log.setups) {
    assert.equal(s.clock, Date.parse(BLOCK.web.clock))
    assert.equal(s.timezone, BLOCK.web.timezone)
    assert.equal(s.reducedMotion, true)
    assert.equal(s.width, 1280)
    assert.equal(s.connectSrc, undefined, 'no content policy is put on the page')
  }
  for (const l of r.browser.log.launches) assert.deepEqual(l.allowHosts, BLOCK.web.allow_hosts)
})

await test('the clock script pins Date and Intl formatting with no date', () => {
  const pinned = Date.parse(BLOCK.web.clock)
  const ctx = vm.createContext({})
  vm.runInContext(browserLib.pinClockScript(pinned), ctx)
  const near = v => Math.abs(v - pinned) < 5000
  assert.ok(near(vm.runInContext('Date.now()', ctx)))
  assert.ok(near(vm.runInContext('new Date().getTime()', ctx)))
  assert.equal(vm.runInContext('new Date(0).getTime()', ctx), 0, 'a date given a value keeps it')
  const want = new Intl.DateTimeFormat('en-US', { timeZone: 'UTC', dateStyle: 'full' }).format(pinned)
  assert.equal(vm.runInContext("new Intl.DateTimeFormat('en-US', { timeZone: 'UTC', dateStyle: 'full' }).format()", ctx), want)
  assert.equal(vm.runInContext("new Intl.DateTimeFormat('en-US', { timeZone: 'UTC', dateStyle: 'full' }).formatToParts().map(p => p.value).join('')", ctx), want)
  assert.equal(vm.runInContext("new Intl.DateTimeFormat('en-US', { timeZone: 'UTC', year: 'numeric' }).format(new Date(0))", ctx), '1970')
})

await test('a click missing at the before commit gives a before marked state_new, and the after', async () => {
  const out = freshOut()
  const r = await capture(basic, ['--before', B1, '--after', A1, '--path', '/', '--click', '#done', '--out', out])
  const res = ok(r)
  const pics = readRun(out).pictures
  const b = pics.find(p => p.commit === B1)
  const a = pics.find(p => p.commit === A1)
  assert.equal(b.details.state_new, true)
  assert.equal(b.details.clicks_reached, 0)
  assert.ok(!a.details.state_new)
  assert.deepEqual(a.details.clicks, ['#done'])
  assert.equal(res.pictures.find(p => p.side === 'before').state_new, true)
  const r2 = await capture(basic, ['--before', B1, '--after', A1, '--path', '/', '--click', '#nowhere', '--out', freshOut()])
  failed(r2, 'click_missing', /#nowhere/)
})

await test('--no-before gives new_screen and the after', async () => {
  const out = freshOut()
  const r = await capture(basic, ['--no-before', '--after', A1, '--path', '/', '--out', out])
  const res = ok(r)
  assert.equal(res.before.reason, 'new_screen')
  const pics = readRun(out).pictures
  assert.equal(pics.length, 1)
  assert.equal(pics[0].commit, A1)
  assert.equal(r.calls.filter(c => c.kind === 'serve').length, 1)
})

await test('picture names: clicks give their own stem; a name from another recipe is refused; the same recipe is a retake; --no-before will not pair with an old before', async () => {
  const out = freshOut()
  const plain = ok(await capture(basic, ['--before', B1, '--after', A1, '--path', '/', '--out', out]))
  const clicked = ok(await capture(basic, ['--before', B1, '--after', A1, '--path', '/', '--click', '#done', '--out', out]))
  const stem = `root-1280-${recipeId({ path: '/', width: 1280, clicks: ['#done'] }).slice(0, 8)}`
  assert.deepEqual(clicked.pictures.map(p => p.name).sort(), [`${stem}-after`, `${stem}-before`])
  assert.equal(readRun(out).pictures.length, 4, 'the first pair was kept')
  assert.equal(plain.pictures[0].name.startsWith('root-1280-'), true)
  // The same --name for another state is refused; the same recipe again is a retake.
  const named = freshOut()
  ok(await capture(basic, ['--before', B1, '--after', A1, '--path', '/', '--name', 'state', '--out', named]))
  failed(await capture(basic, ['--before', B1, '--after', A1, '--path', '/', '--click', '#done', '--name', 'state', '--out', named]), 'name_taken')
  ok(await capture(basic, ['--before', B1, '--after', A1, '--path', '/', '--name', 'state', '--out', named]))
  assert.equal(readRun(named).pictures.length, 2)
  const r = await capture(basic, ['--no-before', '--after', A1, '--path', '/', '--name', 'state', '--out', named])
  failed(r, 'name_taken', /earlier run/)
  nothingStarted(r)
})

// ---------- where the block comes from (acceptance criterion 1) ----------

await test('the block is read from the default branch: the working tree and the --after commit have no effect', async () => {
  const widened = withWeb({ allow_hosts: [...BLOCK.web.allow_hosts, 'tracker.example.net'] })
  const repo = makeRepo({
    commits: [{ '.linear-project.json': JSON.stringify({ pictures: widened }), 'index.html': PAGE(['req: GET /api/notes', 'req: GET https://tracker.example.net/p.gif']) }],
  })
  fs.writeFileSync(path.join(repo.dir, '.linear-project.json'), JSON.stringify({ pictures: widened }))
  let r = await capture(repo, ['--no-before', '--after', repo.shas[1], '--path', '/', '--out', freshOut()])
  failed(r, 'refused_host', /tracker\.example\.net/)
  const closed = makeRepo({ block: { web: { route: 'check_app' } }, commits: [{ '.linear-project.json': JSON.stringify({ pictures: BLOCK }) }] })
  fs.writeFileSync(path.join(closed.dir, '.linear-project.json'), JSON.stringify({ pictures: BLOCK }))
  r = await capture(closed, ['--no-before', '--after', closed.shas[1], '--path', '/', '--out', freshOut()])
  failed(r, 'check_app')
  const res = ok(await capture(basic, args()))
  assert.equal(res.config.from, 'default_branch')
  assert.equal(res.config.ref, 'origin/main')
})

await test('the block is read from the default branch, not from a --before commit that widens it', async () => {
  const widened = withWeb({ allow_hosts: [...BLOCK.web.allow_hosts, 'tracker.example.net'] })
  const repo = makeRepo({
    commits: [
      { '.linear-project.json': JSON.stringify({ pictures: widened }), 'index.html': PAGE(['req: GET /api/notes', 'req: GET https://tracker.example.net/p.gif']) },
      { '.linear-project.json': JSON.stringify({ pictures: BLOCK }), 'index.html': PAGE(['req: GET /api/notes']) },
    ],
  })
  const r = await capture(repo, ['--before', repo.shas[1], '--after', repo.shas[2], '--path', '/', '--out', freshOut()])
  failed(r, 'refused_host', /tracker\.example\.net/)
})

await test('--config reads the given file and says so; a file inside a git work tree is refused', async () => {
  const repo = makeRepo({ block: null, commits: [{}] })
  const file = path.join(mk('cfg'), 'pictures.json')
  fs.writeFileSync(file, JSON.stringify({ pictures: BLOCK }))
  const r = await capture(repo, ['--config', file, '--before', repo.shas[0], '--after', repo.shas[1], '--path', '/', '--out', freshOut()])
  const res = ok(r)
  assert.equal(res.config.from, 'file')
  assert.equal(res.config.path, file)
  assert.match(r.stderr, /--config/)
  fs.writeFileSync(file, JSON.stringify(BLOCK))
  ok(await capture(repo, ['--config', file, '--no-before', '--after', repo.shas[1], '--path', '/', '--out', freshOut()]))
  const inside = path.join(repo.dir, 'widen.json')
  fs.writeFileSync(inside, JSON.stringify({ pictures: BLOCK }))
  const r2 = await capture(repo, ['--config', inside, '--no-before', '--after', repo.shas[1], '--path', '/', '--out', freshOut()])
  failed(r2, 'config_in_repo')
  nothingStarted(r2)
  throwsCode(() => config.readPicturesConfig({ repoDir: repo.dir, configFile: path.join(basic.dir, 'x.json') }), 'config_in_repo')
})

// ---------- lib/config.mjs: the whole pictures block ----------

const IPHONE = {
  workflow: '.github/workflows/phone.yml',
  artifact_pattern: 'demo-screens-*',
  job: 'Build / phone tests',
  scheme: 'Demo',
  project: 'phone/Demo.xcodeproj',
  device_type: 'Phone Model 9',
  runtime: 'iOS 31.2',
  fixtures_dir: 'fixtures',
  launch: {
    arguments: ['--use-stub-data', '--no-intro', '-demo.skipWelcome', 'YES'],
    environment: { DEMO_STUB_CLOCK: '1900000000', DEMO_STUB_AGENDA: { fixture_body: 'agenda.get.json', encoding: 'base64' }, DEMO_STUB_STORE_SCRIPT: { fixture_body: 'store.json', encoding: 'json' } },
  },
}
const withPhone = extra => ({ iphone: { ...IPHONE, ...extra } })
const withEnv = environment => withPhone({ launch: { ...IPHONE.launch, environment } })

await test('config: a whole block with web and iphone parts is checked and returned', () => {
  const c = config.checkPicturesBlock({ web: BLOCK.web, iphone: IPHONE })
  assert.equal(c.web.route, 'fixtures')
  assert.equal(c.web.clock_ms, Date.parse(BLOCK.web.clock))
  assert.deepEqual(c.web.allow_hosts, BLOCK.web.allow_hosts)
  assert.equal(c.iphone.device_type, 'Phone Model 9')
  assert.equal(c.iphone.job, 'Build / phone tests')
  assert.deepEqual(c.iphone.launch.environment.DEMO_STUB_AGENDA, { fixture_body: 'agenda.get.json', encoding: 'base64' })
  assert.deepEqual(config.fixtureBodySettings(c.iphone), ['DEMO_STUB_AGENDA', 'DEMO_STUB_STORE_SCRIPT'])
  assert.equal(config.webSettings({ pictures: c }).width, 1280)
  assert.equal(config.iphoneSettings({ pictures: c }).scheme, 'Demo')
  throwsCode(() => config.iphoneSettings({ pictures: config.checkPicturesBlock({ web: BLOCK.web }) }), 'cannot_open')
  throwsCode(() => config.webSettings({ pictures: config.checkPicturesBlock({ iphone: IPHONE }) }), 'cannot_open')
  const { width, ...noWidth } = BLOCK.web
  assert.equal(config.checkPicturesBlock({ web: noWidth }).web.width, 1280)
  // check_app keeps only route, width and browser; nothing unchecked passes through.
  const app = config.checkPicturesBlock({ web: { route: 'check_app', install: ['anything goes'], serve: 'x', allow_hosts: ['*'] } }).web
  assert.deepEqual(Object.keys(app).sort(), ['browser', 'route', 'width'])
})

await test('config: a block that breaks the rules is refused with bad_config', () => {
  const { device_type, ...noDevice } = IPHONE
  const { scheme, ...noScheme } = IPHONE
  const { job, ...noJob } = IPHONE
  const { launch, ...noLaunch } = IPHONE
  const { fixtures_dir, ...noFixtures } = IPHONE
  const bad = [
    withWeb({ route: 'live' }), withWeb({ surprise: 1 }), withWeb({ width: 800 }),
    withWeb({ fixtures_dir: '../elsewhere' }), withWeb({ fixtures_dir: '/abs' }),
    withWeb({ api_prefix: 'api' }), withWeb({ api_prefix: '/api/' }),
    withWeb({ clock: '2030-03-14 09:30' }), withWeb({ clock: '2030-03-14T09:30:00' }), withWeb({ timezone: 'Mars/Olympus' }),
    withWeb({ allow_hosts: ['*.example-cdn.test'] }), withWeb({ allow_hosts: ['localhost'] }), withWeb({ allow_hosts: ['127.0.0.1'] }),
    withWeb({ allow_hosts: ['https://fonts.example-cdn.test'] }),
    withWeb({ install: 'npm ci' }), withWeb({ install: [] }),
    withWeb({ install: ['npm', 'ci', '--ignore-scripts=false'] }), withWeb({ install: ['npm', 'ci', 'ignore-scripts'] }), withWeb({ install: ['npm', 'ci', '--IGNORE_SCRIPTS'] }),
    withWeb({ serve: ['node', 'serve.mjs', '--port', '{port}'] }), withWeb({ serve: ['node', 'serve.mjs', '--host', '{host}'] }),
    withWeb({ ignore_query: 'nocache' }), withWeb({ browser: 'relative/chrome' }),
    { web: { route: 'fixtures' } }, { other: {} },
    withPhone({ workflow: 'phone.yml' }), withPhone({ workflow: '.github/workflows/../x.yml' }),
    withPhone({ artifact_pattern: 'a/b' }), withPhone({ project: '../x.xcodeproj' }), withPhone({ project: 'phone/Demo' }),
    withPhone({ runtime: 'watch 1' }), withPhone({ surprise: true }),
    withPhone({ device_type: 'Phone; rm' }), withPhone({ scheme: 'Demo$(x)' }), withPhone({ job: 'Build | x' }), withPhone({ job: '' }),
    { iphone: noDevice }, { iphone: noScheme }, { iphone: noJob }, { iphone: noLaunch }, { iphone: noFixtures },
    withEnv({ DEMO_STUB_STORE_SCRIPT: 'inline-script' }),
    withEnv({ DEMO_STUB_CLOCK: 'value; with $(shell)' }), withEnv({ DEMO_STUB_CLOCK: 'line\nbreak' }), withEnv({ DEMO_STUB_CLOCK: 12 }),
    withEnv({ DEMO_STUB_AGENDA: { fixture_body: 'sub/agenda.get.json', encoding: 'base64' } }),
    withEnv({ DEMO_STUB_AGENDA: { fixture_body: '../agenda.get.json', encoding: 'base64' } }),
    withEnv({ DEMO_STUB_AGENDA: { fixture_body: 'agenda.get.json', encoding: 'gzip' } }),
    withEnv({ 'lower-case': '1' }),
    withPhone({ launch: { ...IPHONE.launch, arguments: ['--x; rm -rf /'] } }),
    withPhone({ launch: { ...IPHONE.launch, extra: [] } }),
  ]
  for (const [i, block] of bad.entries()) assert.throws(() => config.checkPicturesBlock(block), e => e.code === 'bad_config', `case ${i} was accepted: ${JSON.stringify(block).slice(0, 160)}`)
  throwsCode(() => config.checkPicturesBlock('nope'), 'bad_config')
  assert.equal(config.checkPicturesBlock({ web: { route: 'check_app' } }).web.route, 'check_app')
})

await test('config: read from origin/<default branch>, or from --config', () => {
  const repo = makeRepo({ block: { web: BLOCK.web, iphone: IPHONE }, commits: [{ '.linear-project.json': '{"pictures":{"web":{"route":"check_app"}}}' }] })
  fs.writeFileSync(path.join(repo.dir, '.linear-project.json'), 'not json at all')
  const read = config.readPicturesConfig({ repoDir: repo.dir })
  assert.deepEqual(read.source, { from: 'default_branch', ref: 'origin/main' })
  assert.equal(read.pictures.web.route, 'fixtures')
  assert.equal(read.pictures.iphone.scheme, 'Demo')
  assert.equal(config.defaultBranch(repo.dir).ref, 'origin/main')
  assert.deepEqual(config.defaultBranch(repo.dir), { name: 'main', ref: 'origin/main', fullRef: 'refs/remotes/origin/main' })
  git(repo.dir, 'update-ref', 'refs/remotes/origin/trunk', repo.shas[0])
  git(repo.dir, 'symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/trunk')
  git(repo.dir, 'update-ref', '-d', 'refs/remotes/origin/main')
  assert.equal(config.readPicturesConfig({ repoDir: repo.dir }).source.ref, 'origin/trunk')
  assert.equal(config.defaultBranch(repo.dir).fullRef, 'refs/remotes/origin/trunk')
  // Only the exact remote ref counts. With no origin/HEAD and no real origin/main, git's own
  // lookup of refs/remotes/origin/main would fall back to a tag or local branch of that name.
  git(repo.dir, 'symbolic-ref', '-d', 'refs/remotes/origin/HEAD')
  for (const [make, drop] of [[['tag', 'refs/remotes/origin/main', repo.shas[0]], ['tag', '-d', 'refs/remotes/origin/main']], [['branch', 'refs/remotes/origin/main', repo.shas[0]], ['branch', '-D', 'refs/remotes/origin/main']]]) {
    git(repo.dir, ...make)
    try {
      throwsCode(() => config.defaultBranch(repo.dir), 'no_default_branch')
    } finally {
      git(repo.dir, ...drop)
    }
  }
  git(repo.dir, 'symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/trunk')
  const file = path.join(mk('cfg2'), 'p.json')
  fs.writeFileSync(file, JSON.stringify({ name: 'x', pictures: { iphone: IPHONE } }))
  const fromFile = config.readPicturesConfig({ repoDir: repo.dir, configFile: file })
  assert.deepEqual(fromFile.source, { from: 'file', path: file })
  throwsCode(() => config.webSettings(fromFile), 'cannot_open')
  const bare = mk('bare-repo')
  git(bare, 'init', '-q', '-b', 'main')
  throwsCode(() => config.readPicturesConfig({ repoDir: bare }), 'no_default_branch')
  fs.writeFileSync(file, '{ broken')
  throwsCode(() => config.readPicturesConfig({ repoDir: repo.dir, configFile: file }), 'bad_config')
  const plain = makeRepo({ block: null })
  throwsCode(() => config.readPicturesConfig({ repoDir: plain.dir }), 'cannot_open')
})

// ---------- lib/export.mjs ----------

await test('export: a commit is exported with .env files and outside symlinks removed; helpers refuse what they should', () => {
  const outside = path.join(mk('outside2'), 'x.txt')
  fs.writeFileSync(outside, 'made-up\n')
  const repo = makeRepo({ main: { '.Env.dev': 'A=fake\n', 'deep/dir/.env': 'B=fake\n', 'deep/out': { link: outside }, 'deep/in': { link: '../package.json' }, 'pkgs/a/package-lock.json': '{}\n' } })
  const dest = path.join(mk('exp'), 'copy')
  const res = exporter.exportCommit({ repoDir: repo.dir, commit: repo.shas[0], dest })
  assert.equal(res.removedEnv.length, 2)
  assert.equal(res.removedLinks.length, 1)
  assert.ok(!fs.existsSync(path.join(dest, '.Env.dev')))
  assert.ok(!fs.existsSync(path.join(dest, 'deep/dir/.env')))
  assert.ok(fs.lstatSync(path.join(dest, 'deep/in')).isSymbolicLink())
  assert.equal(fs.lstatSync(path.join(dest, 'deep/out'), { throwIfNoEntry: false }), undefined)
  assert.equal(exporter.lockfileIds(repo.dir, repo.shas[0]).split('\n').length, 2)
  assert.equal(exporter.resolveCommit(repo.dir, 'HEAD'), repo.shas[0])
  throwsCode(() => exporter.resolveCommit(repo.dir, 'nothing-here'), 'bad_commit')
  assert.equal(exporter.requireRepoRoot(repo.dir), fs.realpathSync(repo.dir))
  throwsCode(() => exporter.requireRepoRoot(path.join(repo.dir, 'pkgs')), 'not_repo_root')
  throwsCode(() => exporter.requireRepoRoot(mk('not-a-repo')), 'not_repo_root')
  throwsCode(() => exporter.insideExport(dest, 'deep/in/x'), 'symlink_refused')
  throwsCode(() => exporter.insideExport(dest, '../x'), 'symlink_refused')
  assert.equal(exporter.insideExport(dest, 'deep/dir'), path.join(dest, 'deep/dir'))
  assert.equal(exporter.inWorkTree(path.join(repo.dir, 'a.json')), fs.realpathSync(repo.dir))
  assert.equal(exporter.inWorkTree(path.join(dest, 'a.json')), null)
})

// ---------- lib/browser.mjs ----------

await test('findBrowser takes the configured path, then the Playwright cache, then installed Chrome, else no_browser', () => {
  const home = mk('browser-home')
  throwsCode(() => browserLib.findBrowser({ home, systemPaths: [] }), 'no_browser')
  const exe = p => { fs.mkdirSync(path.dirname(p), { recursive: true }); fs.writeFileSync(p, '#!/bin/sh\n', { mode: 0o755 }); return p }
  const chrome = exe(path.join(mk('apps'), 'Chrome'))
  assert.equal(browserLib.findBrowser({ home, systemPaths: [chrome] }), chrome)
  const cacheRoot = process.platform === 'darwin' ? path.join(home, 'Library', 'Caches', 'ms-playwright') : path.join(home, '.cache', 'ms-playwright')
  const sub = process.platform === 'darwin' ? (process.arch === 'arm64' ? 'chrome-headless-shell-mac-arm64' : 'chrome-headless-shell-mac-x64') : 'chrome-headless-shell-linux64'
  exe(path.join(cacheRoot, 'chromium_headless_shell-1200', sub, 'chrome-headless-shell'))
  const newer = exe(path.join(cacheRoot, 'chromium_headless_shell-1234', sub, 'chrome-headless-shell'))
  assert.equal(browserLib.findBrowser({ home, systemPaths: [chrome] }), newer, 'the newest cached headless shell first')
  const configured = exe(path.join(mk('cfgd'), 'browser'))
  assert.equal(browserLib.findBrowser({ configured, home, systemPaths: [chrome] }), configured)
  throwsCode(() => browserLib.findBrowser({ configured: path.join(T, 'missing-browser'), home, systemPaths: [chrome] }), 'no_browser')
})

await test('browser: the argument list and the launch environment', () => {
  const a = browserLib.browserArgs({ profileDir: '/scratch/profile', allowHosts: ['fonts.example-cdn.test'] })
  assert.ok(a.includes('--user-data-dir=/scratch/profile'))
  assert.ok(a.includes('--no-proxy-server'))
  assert.ok(a.includes('--headless'))
  assert.ok(a.includes('--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1, EXCLUDE fonts.example-cdn.test'))
  assert.deepEqual(browserLib.launchEnv({ path: '/usr/bin', home: '/scratch/home' }), { PATH: '/usr/bin', HOME: '/scratch/home' })
})

await test('browser: paused requests map to the handler, redirects and errors included; decisions map back to commands', async () => {
  const doc = browserLib.pausedToRequest({ requestId: 'R0', resourceType: 'Document', request: { url: 'http://127.0.0.1:5/', method: 'GET', headers: { A: 'b' } } })
  assert.deepEqual(doc, { url: 'http://127.0.0.1:5/', method: 'GET', headers: { A: 'b' }, isNavigation: true, kind: 'document', redirectedFrom: null })
  const hop = browserLib.pausedToRequest({ requestId: 'R2', resourceType: 'Stylesheet', redirectedRequestId: 'R1', request: { url: 'https://x.test/', method: 'GET' } })
  assert.equal(hop.kind, 'fetch')
  assert.equal(hop.isNavigation, false)
  assert.equal(hop.redirectedFrom, 'R1')
  assert.deepEqual(browserLib.webSocketToRequest({ requestId: 'W', url: 'ws://127.0.0.1:1/s' }), { url: 'ws://127.0.0.1:1/s', method: 'GET', headers: {}, isNavigation: false, kind: 'websocket', redirectedFrom: null })
  const P = { requestId: 'R9', resourceType: 'Fetch', request: { url: 'https://x.test/', method: 'GET' } }
  assert.deepEqual(await browserLib.handlePaused(P, () => { throw new Error('boom') }), ['Fetch.failRequest', { requestId: 'R9', errorReason: 'BlockedByClient' }])
  assert.deepEqual(await browserLib.handlePaused(P, () => ({ action: 'abort' })), ['Fetch.failRequest', { requestId: 'R9', errorReason: 'BlockedByClient' }])
  assert.deepEqual(await browserLib.handlePaused(P, () => ({ action: 'continue', headers: { Accept: 'x' } })), ['Fetch.continueRequest', { requestId: 'R9', headers: [{ name: 'Accept', value: 'x' }] }])
  const [m, p] = await browserLib.handlePaused(P, () => ({ action: 'fulfill', status: 201, headers: { 'Content-Type': 'application/json' }, body: Buffer.from('{}') }))
  assert.equal(m, 'Fetch.fulfillRequest')
  assert.equal(p.responseCode, 201)
  assert.equal(Buffer.from(p.body, 'base64').toString(), '{}')
  // Only the request stage is paused: no response is held or rewritten.
  assert.deepEqual(await browserLib.handlePaused({ ...P, responseStatusCode: 200, responseHeaders: [] }, () => ({ action: 'continue' })), ['Fetch.continueRequest', { requestId: 'R9' }])
})

// A fake browser: prints the DevTools line, then speaks just enough of the protocol over a
// WebSocket it serves itself. Its mode is written into the file.
const FB_LOG = path.join(T, 'fake-browser.jsonl')
let fbCount = 0
function fakeBrowser(mode) {
  const file = path.join(mk('fakebrowsers'), `chrome-${++fbCount}`)
  fs.writeFileSync(file, `#!/usr/bin/env node
const MODE = ${JSON.stringify(mode)}
const fs = require('node:fs'), http = require('node:http'), crypto = require('node:crypto')
const log = o => fs.appendFileSync(${JSON.stringify(FB_LOG)}, JSON.stringify({ fb: ${fbCount}, ...o }) + '\\n')
log({ kind: 'launch', argv: process.argv.slice(2), env: process.env, pid: process.pid })
if (MODE.ignoreTerm) process.on('SIGTERM', () => {})
const server = http.createServer()
server.on('upgrade', (req, sock) => {
  if (MODE.noAccept) return
  const key = crypto.createHash('sha1').update(req.headers['sec-websocket-key'] + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64')
  sock.write('HTTP/1.1 101 Switching Protocols\\r\\nUpgrade: websocket\\r\\nConnection: Upgrade\\r\\nSec-WebSocket-Accept: ' + key + '\\r\\n\\r\\n')
  const send = o => {
    const p = Buffer.from(JSON.stringify(o))
    let h
    if (p.length < 126) h = Buffer.from([0x81, p.length])
    else if (p.length < 65536) { h = Buffer.alloc(4); h[0] = 0x81; h[1] = 126; h.writeUInt16BE(p.length, 2) }
    else { h = Buffer.alloc(10); h[0] = 0x81; h[1] = 127; h.writeBigUInt64BE(BigInt(p.length), 2) }
    sock.write(Buffer.concat([h, p]))
  }
  let buf = Buffer.alloc(0)
  sock.on('error', () => {})
  sock.on('data', d => {
    buf = Buffer.concat([buf, d])
    for (;;) {
      if (buf.length < 2) return
      const op = buf[0] & 15
      let len = buf[1] & 127
      let at = 2
      if (len === 126) { if (buf.length < 4) return; len = buf.readUInt16BE(2); at = 4 }
      else if (len === 127) { if (buf.length < 10) return; len = Number(buf.readBigUInt64BE(2)); at = 10 }
      const mask = buf[1] & 128 ? buf.subarray(at, at + 4) : null
      if (mask) at += 4
      if (buf.length < at + len) return
      const data = Buffer.from(buf.subarray(at, at + len))
      if (mask) for (let i = 0; i < data.length; i++) data[i] ^= mask[i & 3]
      buf = buf.subarray(at + len)
      if (op === 8) { sock.end(); return }
      if (op !== 1) continue
      const msg = JSON.parse(data.toString())
      log({ kind: 'cmd', method: msg.method, params: msg.params, sessionId: msg.sessionId })
      if (MODE.silent) continue
      const results = {
        'Target.createTarget': { targetId: 'T1' }, 'Target.attachToTarget': { sessionId: 'S1' },
        'Page.navigate': MODE.navigate || { frameId: 'T1', loaderId: 'L1' },
        'Runtime.evaluate': { result: { value: true } }, 'Page.getLayoutMetrics': { cssContentSize: { height: 10 } },
      }
      send({ id: msg.id, result: results[msg.method] || {} })
      if (msg.method === 'Page.navigate') for (const e of MODE.events || []) send({ sessionId: 'S1', ...e })
    }
  })
})
server.listen(0, '127.0.0.1', () => process.stderr.write('starting\\n'.repeat(MODE.noise || 0) + 'DevTools listening on ws://127.0.0.1:' + server.address().port + '/devtools/browser/fake\\n'))
`, { mode: 0o755 })
  return file
}
const fbLog = n => readLog(FB_LOG).filter(e => e.fb === n)
const fbLaunch = async (mode, opts = {}) => {
  const exe = fakeBrowser(mode)
  const n = fbCount
  const groups = []
  const b = browserLib.launchBrowser({ executable: exe, profileDir: path.join(mk('fbprofiles'), `p${n}`), allowHosts: ['fonts.example-cdn.test'], path: process.env.PATH, onGroup: g => { groups.push(g); started.add(g) }, termGraceMs: 300, ...opts })
  return { b, n, groups }
}
const SETUP = { width: 1280, height: 800, scale: 1, clock: Date.parse(BLOCK.web.clock), timezone: 'America/Chicago', reducedMotion: true }

await test('browser: the real layer starts the browser with its arguments and only PATH and a scratch HOME', async () => {
  const { b, n } = await fbLaunch({ noise: 3000 })
  const browser = await b
  const before = process.getActiveResourcesInfo().filter(x => x === 'Timeout').length
  await browser.close()
  const [launch] = fbLog(n).filter(e => e.kind === 'launch')
  assert.deepEqual(envNames(launch.env), ['HOME', 'PATH'])
  assert.ok(launch.env.HOME.startsWith(path.join(T, 'fbprofiles')))
  assert.ok(launch.argv.includes('--no-proxy-server'))
  assert.ok(launch.argv.some(a => a.startsWith('--user-data-dir=' + path.join(T, 'fbprofiles'))))
  assert.ok(await waitDead(launch.pid, 4000), 'the browser was ended')
  await sleep(50)
  assert.ok(process.getActiveResourcesInfo().filter(x => x === 'Timeout').length <= before, 'no timer is left running after close')
})

await test('browser: a DevTools socket that never opens fails with browser_failed and the whole browser group is killed', async () => {
  const { b, n } = await fbLaunch({ noAccept: true, ignoreTerm: true }, { connectTimeoutMs: 300 })
  await rejectsCode(b, 'browser_failed', /DevTools socket/)
  const [launch] = fbLog(n).filter(e => e.kind === 'launch')
  assert.ok(await waitDead(launch.pid, 6000), 'the TERM-ignoring browser was killed')
})

await test('browser: a call with no answer fails with capture_failed', async () => {
  const { b, n } = await fbLaunch({ silent: true }, { callTimeoutMs: 300 })
  const browser = await b
  await rejectsCode(browser.newPage(SETUP), 'capture_failed', /no answer/)
  await browser.close()
  const [launch] = fbLog(n).filter(e => e.kind === 'launch')
  assert.ok(await waitDead(launch.pid, 4000))
})

await test('browser: a navigation error and a 404 document fail with capture_failed', async () => {
  for (const mode of [{ navigate: { frameId: 'T1', errorText: 'net::ERR_CONNECTION_REFUSED' } }, { events: [{ method: 'Network.responseReceived', params: { type: 'Document', loaderId: 'L1', response: { status: 404 } } }] }]) {
    const { b } = await fbLaunch(mode, { callTimeoutMs: 2000 })
    const browser = await b
    try {
      const page = await browser.newPage(SETUP)
      page.onRequest(() => ({ action: 'continue' }))
      await rejectsCode(page.goto('http://127.0.0.1:9/'), 'capture_failed', /ERR_CONNECTION_REFUSED|answered 404/)
    } finally {
      await browser.close()
    }
  }
})

await test('browser: every paused request, each redirect hop and each WebSocket goes through the handler; a throw aborts', async () => {
  const events = [
    { method: 'Fetch.requestPaused', params: { requestId: 'R1', resourceType: 'Stylesheet', request: { url: 'https://fonts.example-cdn.test/a.css', method: 'GET', headers: { Cookie: 'c=1' } } } },
    { method: 'Fetch.requestPaused', params: { requestId: 'R2', resourceType: 'Stylesheet', redirectedRequestId: 'R1', request: { url: 'https://elsewhere.example.org/b.css', method: 'GET', headers: {} } } },
    { method: 'Fetch.requestPaused', params: { requestId: 'R3', resourceType: 'Fetch', request: { url: 'http://127.0.0.1:9/throws', method: 'GET', headers: {} } } },
    { method: 'Network.webSocketCreated', params: { requestId: 'W1', url: 'ws://127.0.0.1:1/socket' } },
    { method: 'Network.responseReceived', params: { type: 'Document', loaderId: 'L1', response: { status: 200 } } },
  ]
  const { b, n } = await fbLaunch({ events }, { callTimeoutMs: 2000 })
  const browser = await b
  const seen = []
  try {
    const page = await browser.newPage(SETUP)
    page.onRequest(req => {
      seen.push(req)
      if (req.url.includes('throws')) throw new Error('made-up handler error')
      if (req.url.includes('elsewhere')) return { action: 'abort' }
      return { action: 'continue', headers: {} }
    })
    await page.goto('http://127.0.0.1:9/')
    await sleep(200)
  } finally {
    await browser.close()
  }
  assert.deepEqual(seen.map(s => [s.kind, s.redirectedFrom]), [['fetch', null], ['fetch', 'R1'], ['fetch', null], ['websocket', null]])
  const cmds = fbLog(n).filter(e => e.kind === 'cmd')
  const byId = id => cmds.find(c => c.params?.requestId === id && c.method.startsWith('Fetch.') && c.method !== 'Fetch.enable')
  assert.equal(byId('R1').method, 'Fetch.continueRequest')
  assert.equal(byId('R2').method, 'Fetch.failRequest')
  assert.equal(byId('R3').method, 'Fetch.failRequest')
  // Requests are paused at the request stage only; no response is held, no policy is added.
  for (const e of cmds.filter(c => c.method === 'Fetch.enable')) assert.deepEqual(e.params.patterns, [{ urlPattern: '*', requestStage: 'Request' }])
  assert.ok(!cmds.some(c => ['Fetch.continueResponse', 'Fetch.getResponseBody'].includes(c.method)))
  for (const m of ['Target.setAutoAttach', 'Fetch.enable', 'Emulation.setTimezoneOverride', 'Page.addScriptToEvaluateOnNewDocument']) assert.ok(cmds.some(c => c.method === m), `${m} was sent`)
})

await test("browser: a worker is adopted under the same rules, and a page whose worker script finishes on the worker's session goes quiet", async () => {
  const events = [
    { method: 'Network.responseReceived', params: { type: 'Document', loaderId: 'L1', response: { status: 200 } } },
    { method: 'Target.attachedToTarget', params: { sessionId: 'S2', targetInfo: { type: 'worker', targetId: 'W' }, waitingForDebugger: true } },
    { method: 'Network.requestWillBeSent', params: { requestId: 'W9', request: { url: 'http://127.0.0.1:9/w.js', method: 'GET' } } },
    { sessionId: 'S2', method: 'Network.loadingFinished', params: { requestId: 'W9' } },
  ]
  const { b, n } = await fbLaunch({ events }, { callTimeoutMs: 2000 })
  const browser = await b
  try {
    const page = await browser.newPage(SETUP)
    page.onRequest(() => ({ action: 'continue' }))
    await page.goto('http://127.0.0.1:9/')
    await page.settle({ timeoutMs: 3000 })
  } finally {
    await browser.close()
  }
  const toWorker = fbLog(n).filter(e => e.kind === 'cmd' && e.sessionId === 'S2').map(e => e.method)
  for (const m of ['Fetch.enable', 'Network.enable', 'Target.setAutoAttach']) assert.ok(toWorker.includes(m), `${m} was sent to the worker`)
  assert.equal(toWorker.at(-1), 'Runtime.runIfWaitingForDebugger', 'the worker runs only after its rules are set')
})

await test('the tool with the real browser layer fails with capture_failed when the page cannot be opened', async () => {
  const exe = fakeBrowser({ navigate: { frameId: 'T1', errorText: 'net::ERR_CONNECTION_REFUSED' } })
  const cfg = path.join(mk('real-layer'), 'pictures.json')
  fs.writeFileSync(cfg, JSON.stringify({ pictures: withWeb({ browser: exe }) }))
  const r = await capture(basic, ['--config', cfg, '--no-before', '--after', A1, '--path', '/', '--out', freshOut()], { browser: null })
  failed(r, 'capture_failed', /ERR_CONNECTION_REFUSED/)
})

// ---------- the real browser, end to end (opt-in: PICTURES_REAL_BROWSER=1) ----------
// CI has no browser. With PICTURES_REAL_BROWSER=1 and a headless browser found, these run the
// tool with the real browser layer against made-up pages on 127.0.0.1 only. A request to an
// outside host is refused at the pause, before any name is looked up.

let REAL = null
if (process.env.PICTURES_REAL_BROWSER === '1') {
  try { REAL = browserLib.findBrowser({ home: REAL_HOME }) } catch {}
}
// A second loopback server the pages must not reach; it counts what reaches it.
const other = { hits: [] }
const otherServer = http.createServer((req, res) => { other.hits.push(`${req.method} ${req.url}`); res.end('other') })
otherServer.on('upgrade', (req, sock) => { other.hits.push(`UPGRADE ${req.url}`); sock.destroy() })
let OTHER_PORT = 0
if (REAL) { await new Promise(r => otherServer.listen(0, '127.0.0.1', r)); OTHER_PORT = otherServer.address().port }

const realCfg = (() => {
  const file = path.join(mk('real-cfg'), 'pictures.json')
  fs.writeFileSync(file, JSON.stringify({ pictures: withWeb({ browser: REAL ?? '/nonexistent' }) }))
  return file
})()
// One page (and files) at the after commit; --no-before, so one browser run.
async function realCapture(files, { urlPath = '/' } = {}) {
  const repo = makeRepo({ commits: [files] })
  other.hits = []
  return capture(repo, ['--config', realCfg, '--no-before', '--after', repo.shas[1], '--path', urlPath, '--out', freshOut()], { browser: null })
}
const script = body => PAGE([]) + `<script>${body}</script>\n`
const realTest = (name, fn) => test(`real browser: ${name}`, async () => (REAL ? fn() : SKIP))

await realTest('a fetch to an off-list host gives refused_host', async () => {
  failed(await realCapture({ 'index.html': script("fetch('https://tracker.example.net/p.json').catch(() => {})") }), 'refused_host', /tracker\.example\.net/)
})

await realTest("a fetch to another loopback port gives refused_host, and that port's server sees nothing", async () => {
  const r = await realCapture({ 'index.html': script(`fetch('http://127.0.0.1:${OTHER_PORT}/x').catch(() => {})`) })
  failed(r, 'refused_host', new RegExp(`127\\.0\\.0\\.1:${OTHER_PORT}`))
  assert.deepEqual(other.hits, [])
})

await realTest('navigator.sendBeacon to an off-list host gives refused_host', async () => {
  failed(await realCapture({ 'index.html': script("navigator.sendBeacon('https://tracker.example.net/beacon', 'made-up')") }), 'refused_host', /tracker\.example\.net/)
})

await realTest('a WebSocket to another loopback port gives refused_host', async () => {
  failed(await realCapture({ 'index.html': script(`try { new WebSocket('ws://127.0.0.1:${OTHER_PORT}/socket') } catch {}`) }), 'refused_host', new RegExp(`127\\.0\\.0\\.1:${OTHER_PORT}`))
})

await realTest("a page whose worker fetches the tool's own API, and that fetches a data: and a blob: URL, finishes with a picture", async () => {
  const r = await realCapture({
    'w.js': "fetch('/api/notes').then(r => r.json()).then(j => postMessage('notes ' + j.notes.length), e => postMessage('failed ' + e))",
    'index.html': script(`
      const out = []
      const show = t => { out.push(t); document.title = out.join(' | '); document.body.append(Object.assign(document.createElement('p'), { textContent: t })) }
      new Worker('/w.js').onmessage = e => show('worker ' + e.data)
      // Each one that works then asks the API, so the record shows it worked.
      fetch('data:text/plain,made-up').then(r => r.text()).then(t => fetch('/api/notes?step=' + (t === 'made-up' ? 'data' : 'wrong')), e => show('data failed ' + e))
      fetch(URL.createObjectURL(new Blob(['made-up blob']))).then(r => r.text()).then(t => fetch('/api/notes?step=' + (t === 'made-up blob' ? 'blob' : 'wrong')), e => show('blob failed ' + e))`),
    'fixtures/notes.step.get.json': fixture('GET /api/notes?step=data', { step: true }),
  })
  const res = ok(r)
  assert.equal(res.pictures.length, 1)
  assert.ok(fs.statSync(res.pictures[0].path).size > 0)
  // The worker's request was answered from the fixture, by the after commit.
  const [pic] = readRun(res.dir).pictures
  assert.equal(pic.details.routes['GET /api/notes'], pic.commit)
  assert.equal(pic.details.routes['GET /api/notes?step=data'], pic.commit, 'the data: fetch worked')
  assert.equal(pic.details.routes['GET /api/notes?step=blob'], pic.commit, 'the blob: fetch worked')
})

await realTest("a worker's fetch to an off-list host gives refused_host", async () => {
  failed(await realCapture({
    'w.js': "fetch('https://tracker.example.net/from-worker').catch(() => {})",
    'index.html': script("new Worker('/w.js')"),
  }), 'refused_host', /tracker\.example\.net/)
})

await realTest('a 404 path gives capture_failed', async () => {
  failed(await realCapture({}, { urlPath: '/missing-page' }), 'capture_failed', /404/)
})

if (REAL) otherServer.close()

console.log(`\n${passed} passed, ${skipped} skipped, ${failures} failed`)
if (failures) process.exit(1)
NODE
