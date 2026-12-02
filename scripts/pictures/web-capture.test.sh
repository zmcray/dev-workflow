#!/usr/bin/env bash
# Tests for the web picture capture (scripts/pictures/web-capture.mjs) and its parts:
# lib/config.mjs (the pictures block), lib/fixtures.mjs (picking a fixture) and the request
# rules the tool hands the browser layer (lib/browser.mjs).
#
# Hermetic: no browser, no network, no real npm. Each run builds a throwaway git repo of a
# made-up product, with made-up fixtures, a fake `npm` on PATH and the product's own tiny
# serve script, and replaces the browser layer with a stub page that reads its requests out
# of the served index.html. This repo is public: nothing here comes from a real product.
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
import { spawnSync } from 'node:child_process'
import { pathToFileURL } from 'node:url'

const HERE = process.env.HERE
const load = rel => import(pathToFileURL(path.join(HERE, rel)).href)

const T = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'web-capture-test-')))
process.on('exit', () => fs.rmSync(T, { recursive: true, force: true }))
const mk = (...p) => { const d = path.join(T, ...p); fs.mkdirSync(d, { recursive: true }); return d }
// The tool's scratch folders and exported copies go under TMPDIR; HOME holds the npm cache.
const TMP = mk('tmp')
const HOME = mk('home')
process.env.TMPDIR = TMP
process.env.HOME = HOME

const { run } = await load('web-capture.mjs')
const config = await load('lib/config.mjs')
const fixtures = await load('lib/fixtures.mjs')
const browserLib = await load('lib/browser.mjs')
const { readRun } = await load('lib/manifest.mjs')
const { scratchDir } = await load('lib/scratch.mjs')

let failures = 0
let passed = 0
async function test(name, fn) {
  try {
    await fn()
    passed++
    console.log(`ok - ${name}`)
  } catch (e) {
    failures++
    console.log(`not ok - ${name}\n  ${(e.stack || String(e)).split('\n').slice(0, 8).join('\n  ')}`)
  }
}
const throwsCode = (fn, code, message) => assert.throws(fn, e => {
  assert.equal(e.code, code, `wanted ${code}, got ${e.code}: ${e.message}`)
  if (message) assert.match(e.message, message)
  return true
})

// ---------- a made-up product in a throwaway git repo ----------

const git = (cwd, ...args) => {
  const r = spawnSync('git', ['-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', '-c', 'commit.gpgsign=false', ...args], { cwd, encoding: 'utf8' })
  if (r.status !== 0) throw new Error(`git ${args.join(' ')}: ${r.stderr}`)
  return r.stdout.trim()
}

// Every install and serve the tool starts writes one JSON line here.
const LOG = path.join(T, 'calls.jsonl')
const calls = () => (fs.existsSync(LOG) ? fs.readFileSync(LOG, 'utf8').trim().split('\n').filter(Boolean).map(l => JSON.parse(l)) : [])
const clearCalls = () => fs.rmSync(LOG, { force: true })
// The names a child saw. macOS adds __CF_USER_TEXT_ENCODING inside every process it starts;
// it does not come from the environment the tool passes, so it is left out there only.
const envNames = env => Object.keys(env).filter(k => !(process.platform === 'darwin' && k === '__CF_USER_TEXT_ENCODING')).sort()

// A fake npm: logs its arguments, environment and folder, then makes node_modules.
const BIN = mk('fakebin')
fs.writeFileSync(path.join(BIN, 'npm'), `#!/usr/bin/env node
const fs = require('node:fs')
fs.appendFileSync(${JSON.stringify(LOG)}, JSON.stringify({ kind: 'install', argv: process.argv.slice(2), env: process.env, cwd: process.cwd(), files: fs.readdirSync('.'), nested: fs.existsSync('sub') ? fs.readdirSync('sub') : [] }) + '\\n')
fs.mkdirSync('node_modules', { recursive: true })
fs.writeFileSync('node_modules/.installed', 'yes')
`, { mode: 0o755 })
const PARENT_ENV = {
  PATH: `${BIN}:${process.env.PATH}`,
  HOME,
  SUPABASE_SERVICE_ROLE_KEY: 'fake-service-role-key-for-tests',
  LINEAR_API_KEY: 'fake-linear-key-for-tests',
}

// The product's own serve script: logs, then serves index.html from its folder.
const SERVE = `import fs from 'node:fs'
import http from 'node:http'
const arg = n => process.argv[process.argv.indexOf(n) + 1]
fs.appendFileSync(${JSON.stringify(LOG)}, JSON.stringify({ kind: 'serve', argv: process.argv.slice(2), env: process.env, files: fs.readdirSync('.'), installed: fs.existsSync('node_modules/.installed') }) + '\\n')
const host = process.argv.includes('--bind-all') ? '0.0.0.0' : arg('--host')
http.createServer((req, res) => {
  res.setHeader('content-type', 'text/html')
  res.end(fs.readFileSync('index.html'))
}).listen(Number(arg('--port')), host)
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
    ignore_query: ['fresh'],
    width: 1280,
  },
}
const fixture = (request, body, status = 200) => JSON.stringify({ request, status, body })
const PAGE = lines => `<!doctype html><title>Demo</title>\n${lines.map(l => `<!-- ${l} -->`).join('\n')}\n`

let repoCount = 0
// Makes a repo whose origin/main holds `main` files, then one commit per entry of `commits`
// (each a map of file -> content, null deletes). Returns { dir, shas: [main, ...commits] }.
function makeRepo({ block = BLOCK, main = {}, commits = [] } = {}) {
  const dir = mk(`repo-${++repoCount}`)
  git(dir, 'init', '-q', '-b', 'main')
  const write = files => {
    for (const [file, content] of Object.entries(files)) {
      const p = path.join(dir, file)
      if (content === null) fs.rmSync(p, { force: true })
      else {
        fs.mkdirSync(path.dirname(p), { recursive: true })
        fs.writeFileSync(p, content)
      }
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
    'index.html': PAGE(['req: GET /api/tasks']),
    'fixtures/tasks.get.json': fixture('GET /api/tasks', { tasks: ['one'] }),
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
//   el: SELECTOR                   an element a click can find
//   onclick SELECTOR req: GET URL  a request the click makes
function stubBrowser({ found = '/stub/chrome', noBrowser = false } = {}) {
  const log = { launches: [], setups: [], decisions: [], fulfilled: {}, clicks: [], closed: 0, pagesClosed: 0 }
  const api = {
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
            }
          }
          const lines = () => [...html.matchAll(/<!-- (.*?) -->/g)].map(m => m[1])
          return {
            onRequest(fn) { handler = fn },
            async goto(url) {
              base = url
              const d = await send({ url, isNavigation: true, kind: 'document' })
              if (d.action !== 'continue') return
              html = await (await fetch(url)).text()
              for (const line of lines()) await play(line)
            },
            async settle() {},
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
  return api
}

const workDirs = () => fs.readdirSync(TMP).filter(n => n.startsWith('web-capture-'))
let issueCount = 0
const freshOut = () => scratchDir({ repo: 'demo', issue: `T-${++issueCount}` })

async function capture(repo, args, { browser = stubBrowser(), env = PARENT_ENV } = {}) {
  clearCalls()
  let stdout = ''
  let stderr = ''
  const result = await run(args, {
    cwd: repo.dir,
    env,
    browser,
    stdout: { write: s => { stdout += s } },
    stderr: { write: s => { stderr += s } },
  })
  return { ...result, stdout, stderr, browser, calls: calls() }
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

// ---------- refusals before anything starts (R4) ----------

const basic = makeRepo({ commits: [{ 'index.html': PAGE(['req: GET /api/tasks', 'el: #done']) }] })
const [B1, A1] = basic.shas
const args = (extra = []) => ['--before', B1, '--after', A1, '--path', '/', '--out', freshOut(), ...extra]

await test('attaching to a running server is refused before anything starts', async () => {
  for (const extra of [['--url', 'http://127.0.0.1:5173'], ['--port', '5173'], ['--url=http://127.0.0.1:5173'], ['--port=5173'], ['--attach'], ['--base-url', 'http://127.0.0.1:5173']]) {
    const r = await capture(basic, args(extra))
    failed(r, 'attach_refused')
    nothingStarted(r)
  }
})

await test('a path with a scheme, a host or // is refused before anything starts', async () => {
  for (const p of ['http://127.0.0.1:5173/', 'https://app.example.com/today', '//app.example.com/today', '/today//x', 'app.example.com/today', 'today', 'javascript:alert(1)', '/a\\b', '']) {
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
  assert.deepEqual(workDirs(), [])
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
  const repo = makeRepo({ commits: [{ 'index.html': PAGE(['req: GET /api/tasks', `el: ${sel}`]) }] })
  r = await capture(repo, ['--before', repo.shas[0], '--after', repo.shas[1], '--path', '/today', '--click', sel, '--width', '390', '--out', freshOut()])
  const res = ok(r)
  assert.ok(res.pictures.every(p => p.width === 390))
  assert.equal(r.browser.log.setups[0].width, 390)
})

await test('an unknown flag, a missing --out and --no-before with --before are refused', async () => {
  let r = await capture(basic, args(['--headful']))
  failed(r, 'bad_arg')
  nothingStarted(r)
  r = await capture(basic, ['--before', B1, '--after', A1, '--path', '/'])
  failed(r, 'bad_arg')
  r = await capture(basic, args(['--no-before']))
  failed(r, 'bad_arg')
  r = await capture(basic, ['--after', A1, '--path', '/', '--out', freshOut()])
  failed(r, 'bad_arg', /--before|--no-before/)
})

await test('an output folder that breaks the scratch rules is refused before anything starts (R8)', async () => {
  let r = await capture(basic, ['--before', B1, '--after', A1, '--path', '/', '--out', path.join(basic.dir, 'shots')])
  failed(r, 'in_git')
  nothingStarted(r)
  r = await capture(basic, ['--before', B1, '--after', A1, '--path', '/', '--out', path.join(T, 'elsewhere')])
  failed(r, 'outside_scratch')
  nothingStarted(r)
})

await test('a serve or install command that names supabase or docker is refused (R4, R9)', async () => {
  for (const web of [
    { ...BLOCK.web, serve: ['npx', 'supabase', 'start', '{host}', '{port}'] },
    { ...BLOCK.web, install: ['docker', 'compose', 'up'] },
    { ...BLOCK.web, serve: ['sh', '-c', 'DOCKER_HOST=x node serve.mjs', '{host}', '{port}'] },
  ]) {
    const repo = makeRepo({ block: { web }, commits: [{}] })
    const r = await capture(repo, ['--before', repo.shas[0], '--after', repo.shas[1], '--path', '/', '--out', freshOut()])
    failed(r, 'refused_command')
    nothingStarted(r)
  }
})

await test('route check_app answers "not built"; no pictures.web block answers cannot_open', async () => {
  let repo = makeRepo({ block: { web: { route: 'check_app' } }, commits: [{}] })
  let r = await capture(repo, ['--before', repo.shas[0], '--after', repo.shas[1], '--path', '/', '--out', freshOut()])
  failed(r, 'check_app', /not built: no screen needs it yet/)
  nothingStarted(r)
  // No pictures key at all, and a pictures block with no web part.
  for (const block of [null, {}]) {
    repo = makeRepo({ block, commits: [{}] })
    r = await capture(repo, ['--before', repo.shas[0], '--after', repo.shas[1], '--path', '/', '--out', freshOut()])
    failed(r, 'cannot_open')
    nothingStarted(r)
  }
  repo = makeRepo({ main: { '.linear-project.json': null }, commits: [{}] })
  r = await capture(repo, ['--before', repo.shas[0], '--after', repo.shas[1], '--path', '/', '--out', freshOut()])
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
  for (const p of recorded.pictures) {
    assert.equal(p.source, 'fixtures')
    assert.equal(p.width, 1280)
    assert.equal(p.clock, BLOCK.web.clock)
    assert.ok(fs.existsSync(p.path))
    assert.ok(res.pictures.some(q => q.path === p.path && q.sha256 === p.sha256))
  }
  // The stub's PNG carried a text chunk; the cleaner dropped it.
  for (const p of res.pictures) assert.ok(!fs.readFileSync(p.path).includes(Buffer.from('tEXt')))
  assert.deepEqual(r.browser.log.fulfilled[r.browser.log.decisions.find(d => d.url.includes('/api/tasks')).url].body, { tasks: ['one'] })
  assert.deepEqual(workDirs(), [], 'the exported copies are gone after a pass')
  assert.equal(r.browser.log.closed, r.browser.log.launches.length, 'every browser was closed')
  // A fresh empty profile in the tool's own folder, never a user profile.
  for (const l of r.browser.log.launches) {
    assert.ok(l.profileDir.startsWith(TMP + path.sep), l.profileDir)
    assert.ok(!l.profileDir.startsWith(HOME))
  }
})

await test('the serve command gets only the allow-listed environment, on 127.0.0.1 and a free port (R4)', async () => {
  const r = await capture(basic, args())
  ok(r)
  const serves = r.calls.filter(c => c.kind === 'serve')
  assert.equal(serves.length, 2)
  for (const s of serves) {
    assert.deepEqual(envNames(s.env), ['HOME', 'NODE_ENV', 'PATH', 'PORT'])
    assert.equal(s.env.PATH, PARENT_ENV.PATH)
    assert.notEqual(s.env.HOME, HOME)
    assert.ok(s.env.HOME.startsWith(TMP + path.sep), 'HOME is a scratch folder')
    assert.equal(s.argv[s.argv.indexOf('--host') + 1], '127.0.0.1')
    assert.equal(s.argv[s.argv.indexOf('--port') + 1], s.env.PORT)
    assert.ok(Number(s.env.PORT) > 0)
    assert.ok(!JSON.stringify(s).includes('fake-service-role-key-for-tests'))
    assert.ok(!JSON.stringify(s).includes('fake-linear-key-for-tests'))
  }
  const own = r.browser.log.decisions.find(d => d.kind === 'document').url
  assert.match(own, /^http:\/\/127\.0\.0\.1:\d+\/$/)
})

await test('the install runs with --ignore-scripts, --prefer-offline and the allow-listed environment plus the npm cache', async () => {
  const r = await capture(basic, args())
  ok(r)
  const installs = r.calls.filter(c => c.kind === 'install')
  assert.equal(installs.length, 1, 'two commits with the same lockfile share one install')
  const [i] = installs
  assert.deepEqual(i.argv, ['ci', '--ignore-scripts', '--prefer-offline'])
  assert.deepEqual(envNames(i.env), ['HOME', 'NODE_ENV', 'PATH', 'npm_config_cache'])
  assert.equal(i.env.npm_config_cache, path.join(HOME, '.npm'))
  assert.notEqual(i.env.HOME, HOME)
  assert.ok(!JSON.stringify(i).includes('fake-service-role-key-for-tests'))
  // The second commit's serve found the shared install.
  for (const s of r.calls.filter(c => c.kind === 'serve')) assert.equal(s.installed, true)
})

await test('two commits with different lockfiles install twice', async () => {
  const repo = makeRepo({ commits: [{ 'package-lock.json': '{"lockfileVersion":3,"packages":{"a":{}}}\n' }] })
  const r = await capture(repo, ['--before', repo.shas[0], '--after', repo.shas[1], '--path', '/', '--out', freshOut()])
  ok(r)
  assert.equal(r.calls.filter(c => c.kind === 'install').length, 2)
})

await test('an exported copy that holds .env files has them removed before install', async () => {
  const repo = makeRepo({ main: { '.env': 'API_KEY=fake-value\n', '.env.local': 'TOKEN=fake-value\n', 'sub/.env.production': 'X=fake\n', 'sub/keep.txt': 'keep\n' }, commits: [{}] })
  const r = await capture(repo, ['--before', repo.shas[0], '--after', repo.shas[1], '--path', '/', '--out', freshOut()])
  ok(r)
  for (const c of r.calls) {
    assert.ok(!c.files.some(f => f.startsWith('.env')), `${c.kind} saw ${c.files}`)
    if (c.kind === 'install') assert.deepEqual(c.nested, ['keep.txt'])
  }
})

await test('a serve command listening beyond 127.0.0.1 is stopped with serve_exposed', async () => {
  const outside = Object.values(os.networkInterfaces()).flat().find(a => a && !a.internal && a.family === 'IPv4')
  if (!outside) {
    console.log('  (skipped: this machine has no address beyond loopback to probe)')
    return
  }
  const repo = makeRepo({ block: { web: { ...BLOCK.web, serve: ['node', 'serve.mjs', '--bind-all', '--host', '{host}', '--port', '{port}'] } }, commits: [{}] })
  const r = await capture(repo, ['--before', repo.shas[0], '--after', repo.shas[1], '--path', '/', '--out', freshOut()])
  failed(r, 'serve_exposed')
  assert.deepEqual(workDirs(), [])
})

// ---------- the network rules (R4) ----------

const netRepo = lines => makeRepo({ commits: [{ 'index.html': PAGE(['req: GET /api/tasks', ...lines]) }] })
const netCapture = async (lines, extra = []) => {
  const repo = netRepo(lines)
  const out = freshOut()
  const r = await capture(repo, ['--no-before', '--after', repo.shas[1], '--path', '/', '--out', out, ...extra])
  return { r, out }
}
const noPictures = out => throwsCode(() => readRun(out), 'no_marker')

await test('a request to a host off the allow-list stops the capture with refused_host', async () => {
  const { r, out } = await netCapture(['req: GET https://tracker.example.net/pixel.gif'])
  failed(r, 'refused_host', /tracker\.example\.net/)
  assert.equal(r.browser.log.decisions.find(d => d.url.includes('tracker')).action, 'abort')
  noPictures(out)
  assert.deepEqual(workDirs(), [], 'the exported copies are gone after a failure')
  assert.equal(r.browser.log.closed, r.browser.log.launches.length)
})

await test('a navigation to a production address is refused the same way', async () => {
  const { r, out } = await netCapture(['nav: https://app.example.com/today'])
  failed(r, 'refused_host', /app\.example\.com/)
  noPictures(out)
  // Even an allowed host may not be navigated to.
  const second = await netCapture(['nav: https://fonts.example-cdn.test/'])
  failed(second.r, 'refused_host', /fonts\.example-cdn\.test/)
})

await test('a font host GET passes as a plain GET with no cookies; anything else to it is refused', async () => {
  let { r } = await netCapture(['req: GET https://fonts.example-cdn.test/css2?family=Demo cookie', 'redirect: https://static.example-cdn.test/a.woff2 -> https://static.example-cdn.test/b.woff2'])
  ok(r)
  const font = r.browser.log.decisions.find(d => d.url.startsWith('https://fonts.example-cdn.test/'))
  assert.equal(font.action, 'continue')
  assert.ok(font.headers, 'the font request goes on with its headers set by the tool')
  assert.ok(!Object.keys(font.headers).some(h => h.toLowerCase() === 'cookie'), 'the cookie was dropped')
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

await test("a request to loopback on a port other than the tool's own is refused", async () => {
  for (const line of ['req: GET http://127.0.0.1:1/api/tasks', 'req: GET http://localhost/x', 'req: GET http://[::1]/x', 'ws: ws://127.0.0.1:1/socket', 'ws: wss://tracker.example.net/socket']) {
    const { r } = await netCapture([line])
    failed(r, 'refused_host')
  }
  // The tool's own origin, its WebSocket (a dev server's reload channel) and data: pass.
  const { r } = await netCapture(['req: GET /src/main.js', 'req: GET data:text/plain,hi'])
  ok(r)
})

// ---------- fixtures ----------

await test('fixture picking: method and path, exact query, ignore_query, same parameter names, 2xx first, plainest name', () => {
  const dir = mk('fx-pick')
  const files = {
    'history.get.json': fixture('GET /api/history?date=2030-03-14&uid=7', { pick: 'date-uid' }),
    'history.range.get.json': fixture('GET /api/history?from=a&to=b', { pick: 'range' }),
    'tasks.get.json': fixture('GET /api/tasks', { pick: 'tasks-plain' }),
    'tasks.get.error.json': fixture('GET /api/tasks', { pick: 'tasks-error' }, 500),
    'tasks-alt.get.json': fixture('GET /api/tasks', { pick: 'tasks-alt' }),
    'tasks.post.json': fixture('POST /api/tasks', { pick: 'tasks-post' }, 201),
    'day.get.json': fixture('GET /api/day?date=2030-03-14', { pick: 'day-exact' }),
    'day.other.get.json': fixture('GET /api/day?date=2030-03-15', { pick: 'day-other' }),
    'only-error.get.json': fixture('GET /api/broken', { pick: 'broken' }, 503),
    'notes.txt': 'not a fixture',
    'garbage.json': '{ not json',
    'no-request.json': '{"status":200}',
  }
  for (const [f, c] of Object.entries(files)) fs.writeFileSync(path.join(dir, f), c)
  const all = fixtures.readFixtures(dir)
  assert.equal(all.length, 9)
  const pick = (method, url) => fixtures.pickFixture(all, { method, url }, { ignoreQuery: ['fresh'] })?.body?.pick ?? null
  assert.equal(pick('GET', 'http://127.0.0.1:9/api/tasks'), 'tasks-plain', 'a 2xx beats an error twin; the plainest name breaks a tie')
  assert.equal(pick('GET', 'http://127.0.0.1:9/api/tasks?fresh=1'), 'tasks-plain', 'fresh is dropped first')
  assert.equal(pick('POST', 'http://127.0.0.1:9/api/tasks'), 'tasks-post', 'the method must match')
  assert.equal(pick('DELETE', 'http://127.0.0.1:9/api/tasks'), null)
  assert.equal(pick('GET', 'http://127.0.0.1:9/api/tasks/1'), null, 'the path must match')
  assert.equal(pick('GET', 'http://127.0.0.1:9/api/day?date=2030-03-15'), 'day-other', 'an exact query wins')
  assert.equal(pick('GET', 'http://127.0.0.1:9/api/day?date=2030-03-16&fresh=2'), 'day-exact', 'same parameter names, plainest name')
  assert.equal(pick('GET', 'http://127.0.0.1:9/api/history?date=2030-03-14'), null, 'no fixture of a different shape is taken')
  assert.equal(pick('GET', 'http://127.0.0.1:9/api/history?uid=7&date=2030-03-14'), 'date-uid', 'parameter order does not matter')
  assert.equal(pick('GET', 'http://127.0.0.1:9/api/history?from=x&to=y'), 'range')
  assert.equal(pick('GET', 'http://127.0.0.1:9/api/broken'), 'broken', 'an error fixture answers when it is the only one')
  assert.equal(fixtures.requestKey('GET', 'http://127.0.0.1:9/api/history?date=2030-03-14'), 'GET /api/history?date=2030-03-14')
  assert.deepEqual(fixtures.readFixtures(path.join(dir, 'missing')), [])
})

await test('no fixture stops the capture with fixture_missing naming the route', async () => {
  let { r, out } = await netCapture(['req: GET /api/history'])
  failed(r, 'fixture_missing', /^fixture_missing: GET \/api\/history$/)
  noPictures(out)
  ;({ r } = await netCapture(['req: GET /api/history?date=2030-03-14'], []))
  failed(r, 'fixture_missing', /GET \/api\/history\?date=2030-03-14/)
  // An /api request on the tool's own origin never reaches the server.
  assert.ok(!r.browser.log.decisions.some(d => d.url.includes('/api/') && d.action === 'continue'))
})

await test('a fixture present only at the after commit answers the before too, and the manifest names the after commit', async () => {
  const repo = makeRepo({
    main: { 'index.html': PAGE(['req: GET /api/tasks', 'req: GET /api/closed?fresh=9']) },
    commits: [{ 'fixtures/closed.get.json': fixture('GET /api/closed', { closed: 3 }), 'index.html': PAGE(['req: GET /api/tasks', 'req: GET /api/closed?fresh=9', 'el: #x']) }],
  })
  const [before, after] = repo.shas
  const out = freshOut()
  const r = await capture(repo, ['--before', before, '--after', after, '--path', '/', '--out', out])
  const res = ok(r)
  const pics = readRun(out).pictures
  assert.equal(pics.length, 2)
  const b = pics.find(p => p.commit === before)
  const a = pics.find(p => p.commit === after)
  assert.equal(b.details.routes['GET /api/closed'], after)
  assert.equal(b.details.routes['GET /api/tasks'], before)
  assert.equal(a.details.routes['GET /api/closed'], after)
  assert.equal(res.routes_from_after.join(), 'GET /api/closed')
})

// ---------- page settings and clicks ----------

await test('the clock and time zone come from the block; reduced motion is asked for', async () => {
  const r = await capture(basic, args())
  ok(r)
  for (const s of r.browser.log.setups) {
    assert.equal(s.clock, Date.parse(BLOCK.web.clock))
    assert.equal(s.timezone, BLOCK.web.timezone)
    assert.equal(s.reducedMotion, true)
    assert.equal(s.width, 1280)
  }
  for (const l of r.browser.log.launches) assert.deepEqual(l.allowHosts, BLOCK.web.allow_hosts)
  // The script the real browser runs on every page pins Date to that moment.
  const script = browserLib.pinClockScript(Date.parse(BLOCK.web.clock))
  const ctx = vm.createContext({})
  vm.runInContext(script, ctx)
  const now = vm.runInContext('Date.now()', ctx)
  assert.ok(Math.abs(now - Date.parse(BLOCK.web.clock)) < 5000, `Date.now() is ${now}`)
  assert.ok(Math.abs(vm.runInContext('new Date().getTime()', ctx) - Date.parse(BLOCK.web.clock)) < 5000)
  assert.equal(vm.runInContext('new Date(0).getTime()', ctx), 0, 'a date given a value keeps it')
  // The browser layer resolves every host but the allowed ones to nothing.
  const rules = browserLib.hostResolverRules(['fonts.example-cdn.test'])
  assert.match(rules, /MAP \* ~NOTFOUND/)
  assert.match(rules, /EXCLUDE fonts\.example-cdn\.test/)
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
  // A click missing at the after commit is a failure: the state the change shows is not there.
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

// ---------- where the block comes from ----------

await test('the block is read from the default branch: the working tree and the --after commit have no effect', async () => {
  const widened = { web: { ...BLOCK.web, allow_hosts: [...BLOCK.web.allow_hosts, 'tracker.example.net'] } }
  const repo = makeRepo({
    commits: [{ '.linear-project.json': JSON.stringify({ pictures: widened }), 'index.html': PAGE(['req: GET /api/tasks', 'req: GET https://tracker.example.net/p.gif']) }],
  })
  fs.writeFileSync(path.join(repo.dir, '.linear-project.json'), JSON.stringify({ pictures: widened }))
  let r = await capture(repo, ['--no-before', '--after', repo.shas[1], '--path', '/', '--out', freshOut()])
  failed(r, 'refused_host', /tracker\.example\.net/)
  // And the other way: the default branch says check_app, the working tree says fixtures.
  const closed = makeRepo({ block: { web: { route: 'check_app' } }, commits: [{ '.linear-project.json': JSON.stringify({ pictures: BLOCK }) }] })
  fs.writeFileSync(path.join(closed.dir, '.linear-project.json'), JSON.stringify({ pictures: BLOCK }))
  r = await capture(closed, ['--no-before', '--after', closed.shas[1], '--path', '/', '--out', freshOut()])
  failed(r, 'check_app')
  const res = ok(await capture(basic, args()))
  assert.equal(res.config.from, 'default_branch')
  assert.equal(res.config.ref, 'origin/main')
})

await test('--config reads the given file and says so in its output', async () => {
  const repo = makeRepo({ block: null, commits: [{}] })
  const file = path.join(mk('cfg'), 'pictures.json')
  fs.writeFileSync(file, JSON.stringify({ pictures: BLOCK }))
  const r = await capture(repo, ['--config', file, '--before', repo.shas[0], '--after', repo.shas[1], '--path', '/', '--out', freshOut()])
  const res = ok(r)
  assert.equal(res.config.from, 'file')
  assert.equal(res.config.path, file)
  assert.match(r.stderr, /--config/)
  // A bare block works too.
  fs.writeFileSync(file, JSON.stringify(BLOCK))
  ok(await capture(repo, ['--config', file, '--no-before', '--after', repo.shas[1], '--path', '/', '--out', freshOut()]))
})

// ---------- lib/config.mjs: the whole pictures block ----------

const IPHONE = {
  workflow: '.github/workflows/ios.yml',
  artifact_pattern: 'demo-ui-screenshots-*',
  job: 'ios',
  scheme: 'Demo',
  project: 'ios/Demo.xcodeproj',
  device_type: 'iPhone 17 Pro',
  runtime: 'iOS 26.5',
  fixtures_dir: 'fixtures',
  launch: {
    arguments: ['--day-fixture', '--skip-launch-motion', '-demo.requiresUnlock', 'NO'],
    environment: { DEMO_UI_NOW: '1900000000', DEMO_UI_DAY: { fixture_body: 'day.get.json', encoding: 'base64' }, DEMO_UI_CACHE_SCRIPT: { fixture_body: 'cache.json', encoding: 'json' } },
  },
}

await test('config: a whole block with web and iphone parts is checked and returned', () => {
  const c = config.checkPicturesBlock({ web: BLOCK.web, iphone: IPHONE })
  assert.equal(c.web.route, 'fixtures')
  assert.equal(c.web.clock_ms, Date.parse(BLOCK.web.clock))
  assert.deepEqual(c.web.allow_hosts, BLOCK.web.allow_hosts)
  assert.equal(c.iphone.device_type, 'iPhone 17 Pro')
  assert.deepEqual(c.iphone.launch.environment.DEMO_UI_DAY, { fixture_body: 'day.get.json', encoding: 'base64' })
  assert.deepEqual(config.fixtureBodySettings(c.iphone), ['DEMO_UI_CACHE_SCRIPT', 'DEMO_UI_DAY'])
  assert.equal(config.webSettings({ pictures: c }).width, 1280)
  assert.equal(config.iphoneSettings({ pictures: c }).scheme, 'Demo')
  throwsCode(() => config.iphoneSettings({ pictures: config.checkPicturesBlock({ web: BLOCK.web }) }), 'cannot_open')
  throwsCode(() => config.webSettings({ pictures: config.checkPicturesBlock({ iphone: IPHONE }) }), 'cannot_open')
  // Width defaults to 1280.
  const { width, ...noWidth } = BLOCK.web
  assert.equal(config.checkPicturesBlock({ web: noWidth }).web.width, 1280)
})

await test('config: a block that breaks the rules is refused with bad_config', () => {
  const bad = [
    { web: { ...BLOCK.web, route: 'live' } },
    { web: { ...BLOCK.web, surprise: 1 } },
    { web: { ...BLOCK.web, width: 800 } },
    { web: { ...BLOCK.web, fixtures_dir: '../elsewhere' } },
    { web: { ...BLOCK.web, fixtures_dir: '/abs' } },
    { web: { ...BLOCK.web, api_prefix: 'api' } },
    { web: { ...BLOCK.web, api_prefix: '/api/' } },
    { web: { ...BLOCK.web, clock: '2030-03-14 09:30' } },
    { web: { ...BLOCK.web, clock: '2030-03-14T09:30:00' } },
    { web: { ...BLOCK.web, timezone: 'Mars/Olympus' } },
    { web: { ...BLOCK.web, allow_hosts: ['*.example-cdn.test'] } },
    { web: { ...BLOCK.web, allow_hosts: ['localhost'] } },
    { web: { ...BLOCK.web, allow_hosts: ['127.0.0.1'] } },
    { web: { ...BLOCK.web, allow_hosts: ['https://fonts.example-cdn.test'] } },
    { web: { ...BLOCK.web, install: 'npm ci' } },
    { web: { ...BLOCK.web, install: [] } },
    { web: { ...BLOCK.web, serve: ['node', 'serve.mjs', '--port', '{port}'] } },
    { web: { ...BLOCK.web, serve: ['node', 'serve.mjs', '--host', '{host}'] } },
    { web: { ...BLOCK.web, ignore_query: 'fresh' } },
    { web: { ...BLOCK.web, browser: 'relative/chrome' } },
    { web: { route: 'fixtures' } },
    { other: {} },
    { iphone: { ...IPHONE, workflow: 'ios.yml' } },
    { iphone: { ...IPHONE, workflow: '.github/workflows/../x.yml' } },
    { iphone: { ...IPHONE, artifact_pattern: 'a/b' } },
    { iphone: { ...IPHONE, project: '../x.xcodeproj' } },
    { iphone: { ...IPHONE, project: 'ios/Demo' } },
    { iphone: { ...IPHONE, runtime: 'watch 1' } },
    { iphone: { ...IPHONE, surprise: true } },
    { iphone: { ...IPHONE, launch: { ...IPHONE.launch, environment: { DEMO_UI_CACHE_SCRIPT: 'inline-script' } } } },
    { iphone: { ...IPHONE, launch: { ...IPHONE.launch, environment: { DEMO_UI_DAY: { fixture_body: 'sub/day.get.json', encoding: 'base64' } } } } },
    { iphone: { ...IPHONE, launch: { ...IPHONE.launch, environment: { DEMO_UI_DAY: { fixture_body: '../day.get.json', encoding: 'base64' } } } } },
    { iphone: { ...IPHONE, launch: { ...IPHONE.launch, environment: { DEMO_UI_DAY: { fixture_body: 'day.get.json', encoding: 'gzip' } } } } },
    { iphone: { ...IPHONE, launch: { ...IPHONE.launch, environment: { 'lower-case': '1' } } } },
    { iphone: { ...IPHONE, launch: { ...IPHONE.launch, arguments: ['--x; rm -rf /'] } } },
    { iphone: { ...IPHONE, launch: { ...IPHONE.launch, extra: [] } } },
    { iphone: (({ fixtures_dir, ...rest }) => rest)(IPHONE) },
  ]
  for (const block of bad) throwsCode(() => config.checkPicturesBlock(block), 'bad_config')
  throwsCode(() => config.checkPicturesBlock('nope'), 'bad_config')
  // check_app needs nothing else.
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
  // A default branch named otherwise is followed through origin/HEAD.
  git(repo.dir, 'update-ref', 'refs/remotes/origin/trunk', repo.shas[0])
  git(repo.dir, 'symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/trunk')
  git(repo.dir, 'update-ref', '-d', 'refs/remotes/origin/main')
  assert.equal(config.readPicturesConfig({ repoDir: repo.dir }).source.ref, 'origin/trunk')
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

// ---------- lib/browser.mjs: finding a browser ----------

await test('findBrowser takes the configured path, then the Playwright cache, then installed Chrome, else no_browser', () => {
  const home = mk('browser-home')
  throwsCode(() => browserLib.findBrowser({ home, systemPaths: [] }), 'no_browser')
  const exe = (p, mode = 0o755) => { fs.mkdirSync(path.dirname(p), { recursive: true }); fs.writeFileSync(p, '#!/bin/sh\n', { mode }); return p }
  const chrome = exe(path.join(mk('apps'), 'Chrome'))
  assert.equal(browserLib.findBrowser({ home, systemPaths: [chrome] }), chrome)
  const cacheRoot = process.platform === 'darwin' ? path.join(home, 'Library', 'Caches', 'ms-playwright') : path.join(home, '.cache', 'ms-playwright')
  const sub = process.platform === 'darwin' ? (process.arch === 'arm64' ? 'chrome-headless-shell-mac-arm64' : 'chrome-headless-shell-mac-x64') : 'chrome-headless-shell-linux64'
  const shell = exe(path.join(cacheRoot, 'chromium_headless_shell-1200', sub, 'chrome-headless-shell'))
  const newer = exe(path.join(cacheRoot, 'chromium_headless_shell-1234', sub, 'chrome-headless-shell'))
  assert.equal(browserLib.findBrowser({ home, systemPaths: [chrome] }), newer, 'the newest cached headless shell first')
  assert.ok(shell)
  const configured = exe(path.join(mk('cfgd'), 'browser'))
  assert.equal(browserLib.findBrowser({ configured, home, systemPaths: [chrome] }), configured)
  throwsCode(() => browserLib.findBrowser({ configured: path.join(T, 'missing-browser'), home, systemPaths: [chrome] }), 'no_browser')
})

console.log(`\n${passed} passed, ${failures} failed`)
if (failures) process.exit(1)
NODE
