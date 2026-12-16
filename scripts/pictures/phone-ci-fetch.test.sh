#!/usr/bin/env bash
# Tests for the iPhone picture fetch from CI screenshot sets (scripts/pictures/phone-ci-fetch.mjs)
# and its gh layer (scripts/pictures/lib/github.mjs).
#
# Hermetic: no gh, no network, no token. Each case builds a throwaway git repo of a made-up
# product whose origin points at a made-up github.com repo. Most cases replace the gh calls
# of lib/github.mjs with a stub that serves made-up runs, artifacts, jobs and screenshot sets.
# Others run the real lib/github.mjs against a fake `gh` executable (a small Node script, first
# on PATH) that pages and filters its made-up runs as the API does, to check argument lists,
# the environment gh gets, timeouts, failures, output that is not JSON and the download
# watch. This repo is public: every name, id and value here is made up.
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

const T = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'pcf-')))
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
const TMP = mk('tmp')
const HOME = mk('home')
process.env.TMPDIR = TMP
process.env.HOME = HOME

const tool = await load('phone-ci-fetch.mjs')
const { run, screenshotName, sweepWorkDirs, resolveShot, readSet } = tool
const github = await load('lib/github.mjs')
const { readRun } = await load('lib/manifest.mjs')
const { scratchDir, removeScratchDir } = await load('lib/scratch.mjs')
const { MAX_BYTES } = await load('lib/png.mjs')

const WORK = /^phone-ci-fetch-/
const workDirs = (tmp = TMP) => fs.readdirSync(tmp).filter(n => WORK.test(n))
let failures = 0
let passed = 0
let skipped = 0
const SKIP = Symbol('skip')
async function test(name, fn) {
  const t0 = Date.now()
  try {
    const r = await fn()
    // A work folder left behind fails the case that left it, and is cleared for the next.
    const left = workDirs()
    for (const d of left) fs.rmSync(path.join(TMP, d), { recursive: true, force: true })
    assert.deepEqual(left, [], 'the case left a work folder behind')
    if (r === SKIP) {
      skipped++
      console.log(`SKIPPED - ${name}`)
    } else {
      passed++
      console.log(`ok - ${name}${process.env.PCF_TIMES ? ` (${Date.now() - t0} ms)` : ''}`)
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
const rejectsCode = (p, code) => assert.rejects(p, e => {
  assert.equal(e.code, code, `wanted ${code}, got ${e.code}: ${e.message}`)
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
const PATTERN = 'demo-shots-*'
const JOB = 'phone tests'
const block = (iphone = {}) => ({
  iphone: {
    workflow: WORKFLOW,
    artifact_pattern: PATTERN,
    job: JOB,
    scheme: 'Demo',
    project: 'app/Demo.xcodeproj',
    device_type: 'iPhone 99',
    runtime: 'iOS 99.1',
    launch: { arguments: ['--demo-stub'], environment: {} },
    ...iphone,
  },
})
const cfgFile = (name, iphone) => { const f = path.join(mk('cfg'), name); fs.writeFileSync(f, JSON.stringify({ pictures: block(iphone) })); return f }
const CFG = cfgFile('pictures.json')

const git = (cwd, args, env = {}) => {
  const r = spawnSync('git', ['-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', '-c', 'commit.gpgsign=false', ...args], { cwd, encoding: 'utf8', env: { ...process.env, ...env } })
  if (r.status !== 0) throw new Error(`git ${args.join(' ')}: ${r.stderr}`)
  return r.stdout.trim()
}

let repoCount = 0
// A repo with main c0..c4 (c4 is the merge commit, at origin/main) and a side commit s1 off
// c2 that is not an ancestor of c4. `ageDays` sets every commit's date that many days back;
// `signWith` signs c4 with that (made-up) gpg program.
function makeRepo({ origin = ORIGIN, ageDays = 0, signWith } = {}) {
  const dir = mk(`repo-${++repoCount}`)
  git(dir, ['init', '-q', '-b', 'main'])
  if (origin) git(dir, ['remote', 'add', 'origin', origin])
  const when = new Date(Date.now() - ageDays * 86400_000).toISOString()
  const commit = (n, extra = []) => {
    fs.writeFileSync(path.join(dir, 'file.txt'), `${n}\n`)
    git(dir, ['add', '-A'])
    git(dir, ['commit', '-q', ...extra, '-m', n], { GIT_COMMITTER_DATE: when, GIT_AUTHOR_DATE: when })
    return git(dir, ['rev-parse', 'HEAD'])
  }
  const c = ['c0', 'c1', 'c2'].map(n => commit(n))
  git(dir, ['checkout', '-q', '-b', 'side'])
  const s1 = commit('s1')
  git(dir, ['checkout', '-q', 'main'])
  c.push(commit('c3'))
  if (signWith) git(dir, ['config', 'gpg.program', signWith])
  c.push(commit('c4', signWith ? ['-S'] : []))
  git(dir, ['update-ref', 'refs/remotes/origin/main', c[4]])
  git(dir, ['symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/main'])
  return { dir, c, s1, merge: c[4] }
}
const repo = makeRepo()
const UNKNOWN = 'abcdef0123456789abcdef0123456789abcdef01'
// A repo with no commits, for what reads only its git config.
const bareRepo = origin => {
  const dir = mk(`repo-${++repoCount}`)
  git(dir, ['init', '-q'])
  if (origin) git(dir, ['remote', 'add', 'origin', origin])
  return { dir }
}

// A made-up PNG whose one pixel's colour comes from `seed`, with a text chunk the cleaner
// drops; `total` pads that chunk so the file is exactly that many bytes.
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
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), crcChunk('IHDR', ihdr),
    crcChunk('tEXt', pad), idat, crcChunk('IEND', Buffer.alloc(0))])
}
const uuid = () => crypto.randomUUID().toUpperCase()
// A CI screenshot file name: the per-run suffix and a doubled .png, as CI writes them.
const shotFile = (name, n = 0) => `${name}_${n}_${uuid()}.png.png`

// ---------- the stub gh layer ----------

const NOW = Date.now()
const ago = hours => new Date(NOW - hours * 3600_000).toISOString().replace(/\.\d{3}Z$/, 'Z')
let runSeq = 7000
// A run as lib/github.mjs normalizes it.
const ciRun = (sha, extra = {}) => {
  const hours = extra.hours ?? 1
  delete extra.hours
  return { id: ++runSeq, attempt: 1, head_sha: sha, head_branch: 'main', event: 'push', status: 'completed', conclusion: 'success', path: WORKFLOW, created_at: ago(hours), started_at: ago(hours), repo: SLUG, ...extra }
}
const art = (run, extra = {}) => ({ id: run.id * 10, name: `demo-shots-${run.id}-${run.attempt}`, size: 4096, expired: false, created_at: run.started_at, ...extra })

// world: { runs, capped, artifacts: { runId: [...] }, jobs: { runId: [...] }, throwOn: { name: Error },
//          sets: { artifactName: { file: Buffer | string | { dir } | { link } | { outside } | { bytes } } } }
function stub(world) {
  const calls = []
  const client = {
    async listRuns(q) { calls.push({ fn: 'listRuns', q }); return { runs: structuredClone(world.runs), capped: !q.headSha && !!world.capped } },
    async runArtifacts(id) { calls.push({ fn: 'runArtifacts', id }); return structuredClone(world.artifacts?.[id] ?? []) },
    async runJobs(id) { calls.push({ fn: 'runJobs', id }); return structuredClone(world.jobs?.[id] ?? [{ name: JOB, status: 'completed', conclusion: 'success' }]) },
    async downloadArtifact({ runId, name, dir, tmpDir }) {
      calls.push({ fn: 'downloadArtifact', runId, name, dir, tmpDir })
      assert.deepEqual(fs.readdirSync(dir), [], 'each set goes into a new empty folder')
      if (world.throwOn?.[name]) throw world.throwOn[name]
      writeSet(dir, world.sets?.[name] ?? {})
    },
  }
  const layer = { ...github, makeClient: opts => { calls.push({ fn: 'makeClient', repo: opts.repo }); return client } }
  return { layer, calls }
}
function writeSet(dir, files) {
  for (const [name, v] of Object.entries(files)) {
    const p = path.join(dir, name)
    if (Buffer.isBuffer(v)) fs.writeFileSync(p, v)
    else if (typeof v === 'string') fs.writeFileSync(p, v)
    else if (v.dir) { fs.mkdirSync(p); writeSet(p, v.dir) }
    else if (v.link) fs.symlinkSync(v.link, p)
    else if (v.outside) fs.writeFileSync(path.join(dir, '..', name), png('outside'))
    else if (v.bytes) fs.writeFileSync(p, Buffer.alloc(v.bytes))
  }
}

let outCount = 0
const freshOut = () => scratchDir({ repo: 'demo-app', issue: `DEMO-${++outCount}` })
const sink = () => { let s = ''; return { write: d => { s += d }, text: () => s } }
const FAST = { ghMs: 2000, downloadMs: 2000, totalMs: 20000, termGraceMs: 150 }

async function fetchWith(world, args, { r = repo, env = { PATH: process.env.PATH, HOME }, limits = FAST, now = NOW, config = CFG } = {}) {
  const { layer, calls } = stub(world)
  const stdout = sink()
  const stderr = sink()
  const argv = [...(config ? ['--config', config] : []), ...args]
  const res = await run(argv, { cwd: r.dir, env, github: layer, stdout, stderr, limits, now })
  assert.deepEqual(JSON.parse(stdout.text()), res.result, 'one JSON object is printed')
  return { ...res, calls, stdout: stdout.text(), stderr: stderr.text() }
}
const RETRYABLE = ['ci_pending', 'gh_failed', 'gh_auth', 'gh_timeout', 'gh_bad_output', 'timeout', 'no_gh', 'interrupted', 'disk_full']
const ok = r => {
  assert.equal(r.exitCode, 0, `wanted ok, got ${JSON.stringify(r.result)}`)
  assert.equal(r.result.ok, true)
  assert.equal(typeof r.result.seconds, 'number')
  return r.result
}
const failed = (r, code, message) => {
  assert.equal(r.exitCode, 1)
  assert.equal(r.result.ok, false)
  assert.equal(r.result.code, code, `wanted ${code}, got ${r.result.code}: ${r.result.message}`)
  if (message) assert.match(r.result.message, message)
  assert.equal(r.result.retryable, RETRYABLE.includes(code), `${code}: retryable`)
  assert.equal(typeof r.result.seconds, 'number')
  return r.result
}
const downloads = calls => calls.filter(c => c.fn === 'downloadArtifact')
const shotIn = (res, name) => res.screenshots.find(s => s.name === name)
const shotArgs = (...shots) => shots.flatMap(s => ['--shot', s])

// The usual world: after run on c4 with a set, before run on c3 with a set.
function usual({ afterFiles, beforeFiles, extraRuns = [] } = {}) {
  const after = ciRun(repo.merge, { hours: 1 })
  const before = ciRun(repo.c[3], { hours: 5 })
  const aArt = art(after)
  const bArt = art(before)
  return {
    after, before, aArt, bArt,
    world: {
      runs: [after, before, ...extraRuns.map(x => x.run)],
      artifacts: { [after.id]: [aArt], [before.id]: [bArt], ...Object.fromEntries(extraRuns.filter(x => x.files).map(x => [x.run.id, [art(x.run)]])) },
      sets: {
        [aArt.name]: afterFiles ?? { [shotFile('Home-Screen')]: png('home after'), [shotFile('New-Card')]: png('card after') },
        [bArt.name]: beforeFiles ?? { [shotFile('Home-Screen')]: png('home before'), [shotFile('Old-Card')]: png('old card') },
        ...Object.fromEntries(extraRuns.filter(x => x.files).map(x => [art(x.run).name, x.files])),
      },
    },
  }
}
const home = (extra = []) => ['--commit', repo.merge, '--shot', 'Home-Screen', ...extra, '--out', freshOut()]

// ---------- names ----------

await test('a screenshot name drops the trailing .png run, then the per-run suffix', async () => {
  assert.equal(screenshotName('Home-Screen_0_3CA93063-E17E-43E0-B5DA-DB8F10C511C9.png.png'), 'Home-Screen')
  assert.equal(screenshotName('Home-Screen_12_3ca93063-e17e-43e0-b5da-db8f10c511c9.png'), 'Home-Screen')
  assert.equal(screenshotName('Home-Screen.png'), 'Home-Screen')
  assert.equal(screenshotName('Home-Screen.PNG_0_3CA93063-E17E-43E0-B5DA-DB8F10C511C9.png'), 'Home-Screen')
  // Only the trailing run of .png goes: a .png inside the name stays.
  assert.equal(screenshotName('Ho.pngme.png'), 'Ho.pngme')
  assert.equal(screenshotName('Ho.pngme_0_3CA93063-E17E-43E0-B5DA-DB8F10C511C9.png.png'), 'Ho.pngme')
  assert.equal(screenshotName('notes.txt'), null)
  assert.equal(screenshotName('.png'), null)
  // 186 characters at most, so iphone-<name>-before fits the library's 200.
  assert.equal(screenshotName(`${'A'.repeat(186)}.png`), 'A'.repeat(186))
  assert.equal(screenshotName(`${'A'.repeat(187)}.png`), null)
})

// ---------- arguments ----------

await test('arguments: required flags, three shots at most, before keys for named shots only', async () => {
  const out = freshOut()
  const world = usual().world
  failed(await fetchWith(world, ['--shot', 'Home-Screen', '--out', out]), 'bad_arg', /--commit/)
  failed(await fetchWith(world, ['--commit', repo.merge, '--out', out]), 'bad_arg', /--shot/)
  failed(await fetchWith(world, ['--commit', repo.merge, '--shot', 'A']), 'bad_arg', /--out/)
  failed(await fetchWith(world, ['--commit', repo.merge, ...shotArgs('A', 'B', 'C', 'D'), '--out', out]), 'bad_arg', /three/)
  failed(await fetchWith(world, ['--commit', repo.merge, ...shotArgs('A', 'A'), '--out', out]), 'bad_arg', /twice/)
  failed(await fetchWith(world, ['--commit', repo.merge, ...shotArgs('A', 'a'), '--out', out]), 'bad_arg', /twice/)
  failed(await fetchWith(world, ['--commit', repo.merge, '--shot', 'A', '--before-of', 'B=none', '--out', out]), 'bad_arg', /not named/)
  failed(await fetchWith(world, ['--commit', repo.merge, '--shot', 'A', '--before-of', 'A', '--out', out]), 'bad_arg', /=/)
  failed(await fetchWith(world, ['--commit', repo.merge, '--shot', 'A', '--before-of', 'A=none', '--before-of', 'A=launch', '--out', out]), 'bad_arg', /twice/)
  failed(await fetchWith(world, ['--commit', repo.merge, '--shot', 'A', '--before-of', 'A=A', '--out', out]), 'bad_arg', /itself/)
  failed(await fetchWith(world, ['--commit', repo.merge, '--shot', 'A', '--wat', '--out', out]), 'bad_arg', /unknown/)
})

await test('no flag can point the tool at another repo or host', async () => {
  const out = freshOut()
  for (const flag of ['--repo', '--hostname', '--host', '--owner', '--api-url', '--gh', '--token', '-R'])
    failed(await fetchWith(usual().world, ['--commit', repo.merge, '--shot', 'A', flag, 'evil/elsewhere', '--out', out]), 'repo_refused')
  failed(await fetchWith(usual().world, ['--commit', repo.merge, '--shot', 'A', '--repo=evil/elsewhere', '--out', out]), 'repo_refused')
})

await test('a shot named with the per-run suffix, a .png, odd characters, or over 186 characters is refused', async () => {
  const out = freshOut()
  for (const bad of ['Home-Screen.png', 'Home-Screen_0_3CA93063-E17E-43E0-B5DA-DB8F10C511C9', '../etc', 'a/b', '-flag', 'has space', '', 'A'.repeat(187)])
    failed(await fetchWith(usual().world, ['--commit', repo.merge, '--shot', bad, '--out', out]), 'bad_name')
  failed(await fetchWith(usual().world, ['--commit', repo.merge, '--shot', 'A', '--before-of', 'A=x/y', '--out', out]), 'bad_name')
})

await test('an output folder outside the scratch folder is refused before any gh call', async () => {
  const r = await fetchWith(usual().world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', path.join(T, 'elsewhere')])
  failed(r, 'outside_scratch')
  assert.equal(r.calls.length, 0)
})

await test('--config may not be a symlink', async () => {
  const link = path.join(mk('cfg-link'), 'pictures.json')
  fs.symlinkSync(CFG, link)
  const r = await fetchWith(usual().world, home(), { config: link })
  failed(r, 'config_symlink')
  assert.equal(r.calls.length, 0)
})

await test('the artifact pattern: runs of * collapse, more than three * are refused', async () => {
  ok(await fetchWith(usual().world, home(), { config: cfgFile('stars.json', { artifact_pattern: 'demo-**-***' }) }))
  failed(await fetchWith(usual().world, home(), { config: cfgFile('many.json', { artifact_pattern: 'd*e*m*o*' }) }), 'bad_config', /three/)
})

// ---------- the repo gh talks to ----------

await test('the repo comes from origin and must be on github.com', async () => {
  const at = url => github.parseGithubUrl(url)
  assert.equal(at('https://github.com/example-owner/demo-app.git'), 'example-owner/demo-app')
  assert.equal(at('https://github.com/example-owner/demo-app'), 'example-owner/demo-app')
  assert.equal(at('git@github.com:example-owner/demo-app.git'), 'example-owner/demo-app')
  assert.equal(at('ssh://git@github.com/example-owner/demo-app.git'), 'example-owner/demo-app')
  assert.equal(at('https://someone@GitHub.com/example-owner/demo.app'), 'example-owner/demo.app')
  for (const bad of ['https://gitlab.example.test/example-owner/demo-app.git', 'https://github.com.evil.test/example-owner/demo-app',
    'https://ghe.example.test/example-owner/demo-app', 'git://github.com/example-owner/demo-app', 'https://github.com/example-owner',
    'https://github.com/example-owner/demo-app/extra', 'https://github.com/example-owner/..', 'file:///tmp/demo', '/tmp/demo-app',
    'git@gitlab.example.test:example-owner/demo-app.git', 'git@github.com.evil.test:example-owner/demo-app.git', 'https://github.com:8443/example-owner/demo-app',
    'https://github.com/example-owner/demo%2Dapp', 'https://github%2Ecom/example-owner/demo-app', 'https://github.com/example-owner%2Fevil/demo-app', 'git@github.com:example-owner/demo%2e%2e'])
    assert.equal(at(bad), null, bad)
  // Two real repos: the URL from git config, and no origin at all.
  assert.equal(github.repoFromOrigin(repo.dir), SLUG)
  throwsCode(() => github.repoFromOrigin(bareRepo(null).dir), 'not_github')
})

await test("a repo whose origin has a token in its URL is used, and the token is never printed", async () => {
  assert.equal(github.parseGithubUrl('https://x-access:fake-url-token-123@github.com/example-owner/demo-app.git'), SLUG)
  const bad = bareRepo('https://x-access:fake-url-token-123@gitlab.example.test/example-owner/demo-app.git')
  assert.throws(() => github.repoFromOrigin(bad.dir), e => e.code === 'not_github' && !e.message.includes('fake-url-token-123'))
})

await test('the environment: a git planted in the repo is not run, and GIT_DIR does not change the repo', async () => {
  const marker = path.join(T, 'planted-git-ran')
  const planted = path.join(repo.dir, 'git')
  fs.writeFileSync(planted, `#!/bin/sh\ntouch '${marker}'\nexit 1\n`, { mode: 0o755 })
  const prev = process.cwd()
  process.chdir(repo.dir)
  try {
    ok(await fetchWith(usual().world, home(), { env: { PATH: ':.:/usr/bin:/bin', HOME } }))
  } finally {
    process.chdir(prev)
    fs.rmSync(planted)
  }
  assert.ok(!fs.existsSync(marker), 'the planted git ran')
  // GIT_DIR naming another repo with another origin.
  const other = bareRepo('https://github.com/evil-owner/evil-repo.git').dir
  const env = { PATH: process.env.PATH, HOME, GIT_DIR: path.join(other, '.git'), GIT_WORK_TREE: other }
  assert.equal(github.repoFromOrigin(repo.dir, { env }), SLUG)
  const res = await fetchWith(usual().world, home(), { env })
  ok(res)
  assert.equal(res.calls.find(c => c.fn === 'makeClient').repo, SLUG)
})

// ---------- choosing the two sets (AC1) ----------

await test('a pair: the set of the merge commit and the nearest earlier set, two downloads only', async () => {
  const u = usual()
  const out = freshOut()
  const r = await fetchWith(u.world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', out])
  const res = ok(r)
  assert.equal(r.calls.find(c => c.fn === 'makeClient').repo, SLUG)
  assert.deepEqual(downloads(r.calls).map(c => c.name).sort(), [u.aArt.name, u.bArt.name].sort())
  assert.equal(res.repo, SLUG)
  assert.equal(res.merge_commit, repo.merge)
  assert.deepEqual(res.after, { run_id: u.after.id, run_latest_attempt: 1, commit: repo.merge, artifact: u.aArt.name, started_at: u.after.started_at })
  assert.deepEqual(res.before, { run_id: u.before.id, run_latest_attempt: 1, commit: repo.c[3], artifact: u.bArt.name, started_at: u.before.started_at })
  // The before list is bounded by the after run's creation.
  assert.equal(r.calls.filter(c => c.fn === 'listRuns')[1].q.until, u.after.created_at)
  const s = shotIn(res, 'Home-Screen')
  assert.equal(s.status, 'pair')
  assert.equal(s.after.commit, repo.merge)
  assert.equal(s.before.commit, repo.c[3])
  assert.ok(fs.existsSync(s.after.path) && fs.existsSync(s.before.path))
  // Recorded through the library: practice data from ci_screenshots, cleaned, with the run's facts.
  const recorded = readRun(out).pictures
  assert.deepEqual(recorded.map(p => p.name).sort(), ['iphone-Home-Screen-after', 'iphone-Home-Screen-before'])
  for (const p of recorded) {
    assert.equal(p.source, 'ci_screenshots')
    assert.equal(p.tool, 'phone-ci-fetch')
    assert.equal(p.device, 'iPhone 99, iOS 99.1')
    assert.equal(p.details.screenshot, 'Home-Screen')
    assert.equal(p.details.workflow, WORKFLOW)
    assert.equal(p.details.merge_commit, repo.merge)
    assert.equal(p.details.run_latest_attempt, 1)
  }
  const a = recorded.find(p => p.details.side === 'after')
  assert.equal(a.commit, repo.merge)
  assert.equal(a.clock, u.after.started_at)
  assert.equal(a.details.run_id, u.after.id)
  assert.equal(a.details.artifact, u.aArt.name)
  assert.equal(path.basename(s.after.path), path.basename(a.path), 'the returned path is the recorded file (lower case)')
  assert.equal(path.basename(a.path), path.basename(a.path).toLowerCase())
  assert.ok(!fs.readFileSync(a.path).includes(Buffer.from('tEXt')), 'the picture went through the cleaner')
  removeScratchDir(out)
})

await test('a run that skipped the iPhone job, or uploaded no set, is passed over for the before', async () => {
  const u = usual()
  const skippedRun = ciRun(repo.c[3], { hours: 3 })
  const emptyRun = ciRun(repo.c[3], { hours: 2 })
  u.world.runs.push(skippedRun, emptyRun)
  u.world.jobs = { [skippedRun.id]: [{ name: JOB, status: 'completed', conclusion: 'skipped' }] }
  const res = ok(await fetchWith(u.world, home()))
  assert.equal(res.before.run_id, u.before.id)
  assert.equal(res.passed_over.before.no_set, 2)
})

await test('runs on another branch, workflow, event or an unrelated commit are passed over (AC1)', async () => {
  const set = { [shotFile('Home-Screen')]: png('decoy') }
  const decoys = [
    { run: ciRun(repo.c[3], { hours: 2, head_branch: 'feature-x' }), files: set },
    { run: ciRun(repo.c[3], { hours: 2, path: '.github/workflows/other.yml' }), files: set },
    { run: ciRun(repo.c[3], { hours: 2, event: 'pull_request' }), files: set },
    { run: ciRun(repo.s1, { hours: 2 }), files: set },
    { run: ciRun(UNKNOWN, { hours: 2 }), files: set },
    { run: ciRun(repo.c[3], { hours: 2, repo: 'someone-else/demo-app' }), files: set },
    { run: ciRun(repo.c[3], { hours: 2, conclusion: 'failure' }), files: set },
  ]
  const u = usual({ extraRuns: decoys })
  const r = await fetchWith(u.world, home())
  const res = ok(r)
  assert.equal(res.before.run_id, u.before.id)
  assert.deepEqual(res.passed_over.before, { other_branch: 1, other_workflow: 1, other_event: 1, not_ancestor: 1, unknown_commit: 1, other_repo: 1, not_success: 1 })
  assert.deepEqual(downloads(r.calls).map(c => c.runId).sort(), [u.after.id, u.before.id].sort())
  // The same decoys on the merge commit itself are no after set either.
  const onMerge = [
    ciRun(repo.merge, { head_branch: 'feature-x' }),
    ciRun(repo.merge, { path: '.github/workflows/other.yml' }),
    ciRun(repo.merge, { event: 'pull_request' }),
  ]
  const w2 = { runs: onMerge, artifacts: Object.fromEntries(onMerge.map(x => [x.id, [art(x)]])), sets: Object.fromEntries(onMerge.map(x => [art(x).name, set])) }
  const p = failed(await fetchWith(w2, home()), 'ci_pending')
  assert.equal(p.reason, 'no_run')
  assert.deepEqual(p.passed_over, { other_branch: 1, other_workflow: 1, other_event: 1 })
})

await test('the before is the nearest ancestor with a set, not the newest run', async () => {
  // The parent c3 started 5 hours ago; the older c2 was re-run 3 hours ago.
  const after = ciRun(repo.merge, { event: 'workflow_dispatch', hours: 1 })
  const parent = ciRun(repo.c[3], { event: 'schedule', hours: 5 })
  const older = ciRun(repo.c[2], { hours: 3 })
  const world = {
    runs: [older, after, parent],
    artifacts: { [after.id]: [art(after)], [older.id]: [art(older)], [parent.id]: [art(parent)] },
    sets: { [art(after).name]: { [shotFile('Home-Screen')]: png('a') }, [art(older).name]: { [shotFile('Home-Screen')]: png('o') }, [art(parent).name]: { [shotFile('Home-Screen')]: png('p') } },
  }
  const res = ok(await fetchWith(world, home()))
  assert.equal(res.after.run_id, after.id)
  assert.equal(res.before.run_id, parent.id)
  // A nearer ancestor with no set falls through to the next; within one commit the newest start wins.
  const empty = ciRun(repo.c[3], { hours: 2 })
  const c2old = ciRun(repo.c[2], { hours: 8 })
  const w2 = {
    runs: [after, empty, older, c2old],
    artifacts: { [after.id]: [art(after)], [older.id]: [art(older)], [c2old.id]: [art(c2old)] },
    sets: { ...world.sets, [art(c2old).name]: { [shotFile('Home-Screen')]: png('c2 old') } },
  }
  const res2 = ok(await fetchWith(w2, home()))
  assert.equal(res2.before.run_id, older.id)
  assert.equal(res2.passed_over.before.no_set, 1)
})

await test('the before search stops at 60 artifact lists, nearest first, and says search_capped', async () => {
  const after = ciRun(repo.merge)
  const empties = Array.from({ length: 61 }, (_, i) => ciRun(repo.c[3 - (i % 4)], { hours: 2 + i / 10 }))
  // The farthest run has a set, past the cap.
  const far = ciRun(repo.c[0], { hours: 30 })
  const world = { runs: [after, ...empties, far], artifacts: { [after.id]: [art(after)], [far.id]: [art(far)] }, sets: { [art(after).name]: { [shotFile('Home-Screen')]: png('a') }, [art(far).name]: { [shotFile('Home-Screen')]: png('f') } } }
  const r = await fetchWith(world, home())
  const res = ok(r)
  assert.equal(res.before, null)
  assert.deepEqual(shotIn(res, 'Home-Screen').before, { reason: 'search_capped' })
  assert.equal(res.passed_over.before.capped_by, 'artifact_lists')
  assert.equal(r.calls.filter(c => c.fn === 'runArtifacts').length, 61, 'the after list and 60 before lists')
  // The run pages ran out: search_capped too.
  const w2 = { runs: [after], capped: true, artifacts: world.artifacts, sets: world.sets }
  const res2 = ok(await fetchWith(w2, home()))
  assert.deepEqual(shotIn(res2, 'Home-Screen').before, { reason: 'search_capped' })
  assert.equal(res2.passed_over.before.capped_by, 'run_pages')
})

await test('a merge commit that is not on the default branch is refused', async () => {
  failed(await fetchWith(usual().world, ['--commit', repo.s1, '--shot', 'Home-Screen', '--out', freshOut()]), 'not_on_default_branch')
  failed(await fetchWith(usual().world, ['--commit', 'no-such-ref', '--shot', 'Home-Screen', '--out', freshOut()]), 'bad_commit')
})

await test('the default branch is checked by its full ref: a tag or local branch named like origin/main does not decide it', async () => {
  let r = await fetchWith(usual().world, ['--commit', repo.s1, '--shot', 'Home-Screen', '--out', freshOut()])
  failed(r, 'not_on_default_branch', /is not on refs\/remotes\/origin\/main /)
  assert.deepEqual(r.calls, [])
  // git resolves a tag, then a local branch, before the remote branch of the same short name.
  for (const [make, drop] of [[['tag', 'origin/main', repo.s1], ['tag', '-d', 'origin/main']], [['branch', 'origin/main', repo.s1], ['branch', '-D', 'origin/main']]]) {
    git(repo.dir, make)
    try {
      r = await fetchWith(usual().world, ['--commit', repo.s1, '--shot', 'Home-Screen', '--out', freshOut()])
      failed(r, 'not_on_default_branch', /is not on refs\/remotes\/origin\/main /)
      assert.deepEqual(r.calls, [], `${make[0]} origin/main: no gh call`)
      // A commit on the default branch still passes while the name is shadowed.
      ok(await fetchWith(usual().world, home()))
    } finally {
      git(repo.dir, drop)
    }
  }
})

// ---------- names in the two sets (AC2) ----------

await test('the before decision, as a table (resolveShot)', async () => {
  const h = (name, extra = {}) => ({ file: `${name}.png`, name, ...extra })
  const hits = map => ({ hits: n => map[n.toLowerCase()] ?? [] })
  const L = 'f'.repeat(40)
  const R = (after, before, key) => resolveShot({ shot: 'S', key, after, before, launchCommit: L })
  // Both sets.
  assert.deepEqual(R([h('S')], hits({ s: [h('S', { file: 'b' })] })), { name: 'S', status: 'pair', after: { hit: h('S') }, before: { hit: h('S', { file: 'b' }) } })
  // After only, with each key.
  const onlyOther = hits({ o: [h('O')] })
  assert.deepEqual(R([h('S')], onlyOther).before, { reason: 'not_named' })
  assert.deepEqual(R([h('S')], onlyOther, 'none').before, { reason: 'new_screen' })
  assert.deepEqual(R([h('S')], onlyOther, 'launch').before, { reason: 'launch', commit: L })
  assert.deepEqual(R([h('S')], onlyOther, 'O'), { name: 'S', status: 'pair', after: { hit: h('S') }, before: { hit: h('O'), from: 'O' } })
  for (const k of [undefined, 'none', 'launch']) assert.equal(R([h('S')], onlyOther, k).status, 'after_only')
  // The same name in the earlier set wins over a key, which is reported as ignored.
  for (const k of ['none', 'launch', 'O']) {
    const s = R([h('S')], hits({ s: [h('S')], o: [h('O')] }), k)
    assert.equal(s.status, 'pair')
    assert.deepEqual(s.before, { hit: h('S') })
    assert.equal(s.before_key_ignored, true)
  }
  assert.equal(R([h('S')], hits({ s: [h('S')] })).before_key_ignored, undefined)
  // The earlier name is missing, ambiguous, or unreadable.
  assert.deepEqual(R([h('S')], onlyOther, 'Gone').before, { reason: 'earlier_missing', from: 'Gone' })
  assert.deepEqual(R([h('S')], hits({ o: [h('O'), h('o')] }), 'O').before, { reason: 'earlier_ambiguous', files: 2, from: 'O' })
  assert.deepEqual(R([h('S')], hits({ o: [h('O', { code: 'not_png' })] }), 'O').before, { reason: 'before_unreadable', code: 'not_png', from: 'O' })
  assert.deepEqual(R([h('S')], hits({ s: [h('S'), h('s')] })).before, { reason: 'earlier_ambiguous', files: 2 })
  assert.deepEqual(R([h('S')], hits({ s: [h('S', { code: 'file_too_large' })] })).before, { reason: 'before_unreadable', code: 'file_too_large' })
  // No earlier set, with each key.
  for (const before of [{ reason: 'no_earlier_set' }, { reason: 'search_capped' }, { reason: 'before_unreadable', code: 'unsafe_set' }]) {
    assert.deepEqual(R([h('S')], before).before, before)
    assert.deepEqual(R([h('S')], before, 'O').before, before)
    assert.deepEqual(R([h('S')], before, 'none').before, { reason: 'new_screen' })
    assert.deepEqual(R([h('S')], before, 'launch').before, { reason: 'launch', commit: L })
  }
  // The after side.
  assert.deepEqual(R([], onlyOther), { name: 'S', status: 'screenshot_missing', after: { reason: 'screenshot_missing' }, before: null })
  assert.deepEqual(R([h('S'), h('s')], onlyOther), { name: 'S', status: 'ambiguous', after: { reason: 'ambiguous', files: 2 }, before: null })
  assert.deepEqual(R([h('S', { code: 'not_png' })], onlyOther), { name: 'S', status: 'unreadable', after: { reason: 'unreadable', code: 'not_png' }, before: null })
})

await test('a name only in the after set takes its before from the before: key, or reads not_named', async () => {
  const u = usual({
    afterFiles: {
      [shotFile('Home-Screen')]: png('h a'), [shotFile('Card-Open')]: png('card open'), [shotFile('Welcome')]: png('welcome'),
      [shotFile('Brand-New')]: png('brand new'), [shotFile('Nobody-Said')]: png('nobody'), [shotFile('Gone-Before')]: png('gone'),
    },
    beforeFiles: { [shotFile('Home-Screen')]: png('h b'), [shotFile('Card-List')]: png('card list') },
  })
  const res = ok(await fetchWith(u.world, ['--commit', repo.merge, '--shot', 'Card-Open', '--before-of', 'Card-Open=Card-List',
    '--shot', 'Welcome', '--before-of', 'Welcome=launch', '--shot', 'Brand-New', '--before-of', 'Brand-New=none', '--out', freshOut()]))
  const card = shotIn(res, 'Card-Open')
  assert.equal(card.status, 'pair')
  assert.equal(card.before.from, 'Card-List')
  assert.equal(card.before.commit, repo.c[3])
  const welcome = shotIn(res, 'Welcome')
  assert.equal(welcome.status, 'after_only')
  assert.deepEqual(welcome.before, { reason: 'launch', commit: repo.c[3] })
  assert.equal(shotIn(res, 'Brand-New').status, 'after_only')
  assert.deepEqual(shotIn(res, 'Brand-New').before, { reason: 'new_screen' })
  const recorded = readRun(res.dir).pictures
  assert.equal(recorded.find(p => p.name === 'iphone-Card-Open-before').details.before_from, 'Card-List')
  assert.equal(recorded.find(p => p.name === 'iphone-Brand-New-after').details.before, 'new_screen')
  assert.ok(!recorded.some(p => p.name === 'iphone-Welcome-before'), 'the launch before is the simulator tool\'s')

  const res2 = ok(await fetchWith(u.world, ['--commit', repo.merge, ...shotArgs('Nobody-Said', 'Gone-Before', 'Home-Screen'), '--before-of', 'Gone-Before=Not-There', '--before-of', 'Home-Screen=none', '--out', freshOut()]))
  assert.deepEqual(shotIn(res2, 'Nobody-Said').before, { reason: 'not_named' })
  assert.equal(shotIn(res2, 'Nobody-Said').status, 'after_only')
  assert.deepEqual(shotIn(res2, 'Gone-Before').before, { reason: 'earlier_missing', from: 'Not-There' })
  assert.equal(shotIn(res2, 'Home-Screen').status, 'pair')
  assert.equal(shotIn(res2, 'Home-Screen').before_key_ignored, true)
})

await test('the launch commit is the merge commit\'s first parent, with or without an earlier set', async () => {
  const after = ciRun(repo.merge)
  const world = { runs: [after], artifacts: { [after.id]: [art(after)] }, sets: { [art(after).name]: { [shotFile('Welcome')]: png('w') } } }
  const args = ['--commit', repo.merge, '--shot', 'Welcome', '--before-of', 'Welcome=launch', '--out', freshOut()]
  assert.deepEqual(shotIn(ok(await fetchWith(world, args)), 'Welcome').before, { reason: 'launch', commit: repo.c[3] })
  const u = usual({ afterFiles: { [shotFile('Welcome')]: png('w') } })
  // The earlier set is on c2: the launch commit is still c3.
  u.world.runs[1] = { ...u.before, head_sha: repo.c[2] }
  assert.deepEqual(shotIn(ok(await fetchWith(u.world, ['--commit', repo.merge, '--shot', 'Welcome', '--before-of', 'Welcome=launch', '--out', freshOut()])), 'Welcome').before, { reason: 'launch', commit: repo.c[3] })
})

await test('a name in neither set reads screenshot_missing; one only in the before set too', async () => {
  const u = usual()
  const res = ok(await fetchWith(u.world, ['--commit', repo.merge, ...shotArgs('Not-Anywhere', 'Old-Card', 'Home-Screen'), '--out', freshOut()]))
  assert.equal(shotIn(res, 'Not-Anywhere').status, 'screenshot_missing')
  assert.deepEqual(shotIn(res, 'Not-Anywhere').after, { reason: 'screenshot_missing' })
  assert.equal(shotIn(res, 'Old-Card').status, 'screenshot_missing')
  assert.equal(shotIn(res, 'Home-Screen').status, 'pair')
  assert.equal(readRun(res.dir).pictures.length, 2)
  // Nothing found at all: ok, no folder written.
  const out = freshOut()
  const none = ok(await fetchWith(u.world, ['--commit', repo.merge, '--shot', 'Not-Anywhere', '--out', out]))
  assert.equal(none.dir, null)
  assert.ok(!fs.existsSync(out))
})

await test('the same screenshot with different suffixes and a doubled .png pairs; names match in any case', async () => {
  const u = usual({
    afterFiles: { 'Home-Screen_1_0A1B2C3D-0000-4000-8000-00000000000A.png.png': png('a') },
    beforeFiles: { 'home-screen_0_0A1B2C3D-0000-4000-8000-00000000000B.png': png('b') },
  })
  const res = ok(await fetchWith(u.world, home()))
  assert.equal(shotIn(res, 'Home-Screen').status, 'pair')
  const recorded = readRun(res.dir).pictures
  assert.equal(recorded.find(p => p.details.side === 'before').details.file, 'home-screen_0_0A1B2C3D-0000-4000-8000-00000000000B.png')
})

await test('two files in one set that reduce to the same name read ambiguous, and are not recorded', async () => {
  const u = usual({ afterFiles: { [shotFile('Home-Screen', 0)]: png('one'), [shotFile('Home-Screen', 1)]: png('two'), [shotFile('Other')]: png('o') } })
  const res = ok(await fetchWith(u.world, ['--commit', repo.merge, ...shotArgs('Home-Screen', 'Other'), '--out', freshOut()]))
  assert.equal(shotIn(res, 'Home-Screen').status, 'ambiguous')
  assert.deepEqual(shotIn(res, 'Home-Screen').after, { reason: 'ambiguous', files: 2 })
  assert.ok(!readRun(res.dir).pictures.some(p => p.details.screenshot === 'Home-Screen'))
})

await test('no earlier set within 7 days: the after alone, before no_earlier_set (none still reads new_screen)', async () => {
  const after = ciRun(repo.merge)
  const world = { runs: [after], artifacts: { [after.id]: [art(after)] }, sets: { [art(after).name]: { [shotFile('Home-Screen')]: png('a'), [shotFile('Fresh')]: png('f') } } }
  const r = await fetchWith(world, ['--commit', repo.merge, ...shotArgs('Home-Screen', 'Fresh'), '--before-of', 'Fresh=none', '--out', freshOut()])
  const res = ok(r)
  assert.equal(res.before, null)
  assert.deepEqual(shotIn(res, 'Home-Screen').before, { reason: 'no_earlier_set' })
  assert.deepEqual(shotIn(res, 'Fresh').before, { reason: 'new_screen' })
  assert.equal(downloads(r.calls).length, 1)
})

// ---------- a reused --out ----------

await test('a reused --out: another merge commit is refused before any gh call', async () => {
  const out = freshOut()
  ok(await fetchWith(usual().world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', out]))
  const was = readRun(out).pictures.map(p => p.sha256).sort()
  const r = await fetchWith(usual().world, ['--commit', repo.c[3], '--shot', 'Home-Screen', '--out', out])
  failed(r, 'name_taken', /another merge commit.*fresh --out/)
  assert.equal(r.calls.length, 0, 'nothing was asked of gh')
  assert.deepEqual(readRun(out).pictures.map(p => p.sha256).sort(), was)
  // Another shot, or another tool's picture of the name, does not block it.
  ok(await fetchWith(usual().world, ['--commit', repo.c[3], '--shot', 'Old-Card', '--out', freshOut()]))
  removeScratchDir(out)
})

await test('a reused --out: a picture this call would not rewrite is refused, for each outcome', async () => {
  const u = usual()
  const outcomes = {
    after_only: { [u.bArt.name]: { [shotFile('Other')]: png('o') } },
    screenshot_missing: { [u.aArt.name]: { [shotFile('Other')]: png('o') } },
    ambiguous: { [u.aArt.name]: { [shotFile('Home-Screen', 0)]: png('1'), [shotFile('Home-Screen', 1)]: png('2') } },
    unreadable: { [u.aArt.name]: { [shotFile('Home-Screen')]: Buffer.from('made-up, not a png') } },
  }
  for (const [outcome, sets] of Object.entries(outcomes)) {
    const out = freshOut()
    ok(await fetchWith(u.world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', out]))
    const was = readRun(out).pictures.map(p => p.sha256).sort()
    const r = await fetchWith({ ...u.world, sets: { ...u.world.sets, ...sets } }, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', out])
    failed(r, 'name_taken', /without rewriting it/)
    assert.deepEqual(readRun(out).pictures.map(p => p.sha256).sort(), was, `${outcome}: nothing was recorded`)
    removeScratchDir(out)
  }
  // The same merge and the same outcome twice is fine, and rewrites.
  const out = freshOut()
  ok(await fetchWith(u.world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', out]))
  const again = ok(await fetchWith({ ...u.world, sets: { ...u.world.sets, [u.aArt.name]: { [shotFile('Home-Screen')]: png('home after, rerun') } } }, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', out]))
  assert.equal(shotIn(again, 'Home-Screen').status, 'pair')
  assert.equal(readRun(out).pictures.length, 2)
  const onlyAfter = { ...u.world, sets: { ...u.world.sets, [u.bArt.name]: {} } }
  const out2 = freshOut()
  ok(await fetchWith(onlyAfter, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', out2]))
  assert.equal(shotIn(ok(await fetchWith(onlyAfter, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', out2])), 'Home-Screen').status, 'after_only')
  removeScratchDir(out)
  removeScratchDir(out2)
})

// ---------- pending and unavailable (AC3) ----------

for (const [label, extra, reason, conclusion] of [
  ['in progress', { status: 'in_progress', conclusion: null }, 'in_progress'],
  ['queued', { status: 'queued', conclusion: null }, 'in_progress'],
  ['failed', { conclusion: 'failure' }, 'not_success', 'failure'],
  ['cancelled', { conclusion: 'cancelled' }, 'not_success', 'cancelled'],
]) {
  await test(`the merge commit's run ${label}: ci_pending, nothing downloaded`, async () => {
    const after = ciRun(repo.merge, extra)
    // A failed attempt may have uploaded a set; it is not used.
    const world = { runs: [after, ciRun(repo.c[3])], artifacts: { [after.id]: [art(after)] }, sets: { [art(after).name]: { [shotFile('Home-Screen')]: png('a') } } }
    const r = await fetchWith(world, home())
    const res = failed(r, 'ci_pending')
    assert.equal(res.reason, reason)
    assert.equal(res.conclusion, conclusion)
    assert.equal(res.run_id, after.id)
    assert.equal(res.run_latest_attempt, 1)
    assert.equal(downloads(r.calls).length, 0)
  })
}

await test('no run for a recent merge commit yet: ci_pending (no_run)', async () => {
  const res = failed(await fetchWith({ runs: [ciRun(repo.c[3])] }, home()), 'ci_pending')
  assert.equal(res.reason, 'no_run')
})

// ---------- a merge with no run of its own: a later run that contains it ----------

// The full suite no longer runs on every push, so many merges have no run. Here the merge is
// c3 and c4 landed after it.
const atC3 = (extra = []) => ['--commit', repo.c[3], '--shot', 'Home-Screen', ...extra, '--out', freshOut()]
const withSets = (runs, all = runs) => ({
  runs: all,
  artifacts: Object.fromEntries(runs.map(x => [x.id, [art(x)]])),
  sets: Object.fromEntries(runs.map(x => [art(x).name, { [shotFile('Home-Screen')]: png(`home ${x.id}`) }])),
})

await test('no run of the merge commit: the after set is the earliest later scheduled or dispatched run that contains it', async () => {
  const merge = repo.c[3]
  const dispatched = ciRun(repo.c[4], { event: 'workflow_dispatch', hours: 3 })
  const scheduled = ciRun(repo.c[4], { event: 'schedule', hours: 1 })
  // Earlier still, but it uploaded no set: passed over for the next.
  const noSet = ciRun(repo.c[4], { event: 'schedule', hours: 4 })
  const before = ciRun(repo.c[2], { event: 'schedule', hours: 30 })
  const decoys = [
    ciRun(repo.c[4], { event: 'push', hours: 6 }),
    ciRun(repo.c[4], { event: 'workflow_dispatch', hours: 6, head_branch: 'feature-x' }),
    ciRun(repo.c[4], { event: 'workflow_dispatch', hours: 6, conclusion: 'failure' }),
    ciRun(repo.s1, { event: 'workflow_dispatch', hours: 6 }),
    ciRun(UNKNOWN, { event: 'schedule', hours: 6 }),
  ]
  const world = withSets([dispatched, scheduled, before, ...decoys], [scheduled, dispatched, noSet, before, ...decoys])
  const out = freshOut()
  const r = await fetchWith(world, ['--commit', merge, '--shot', 'Home-Screen', '--out', out])
  const res = ok(r)
  assert.equal(res.merge_commit, merge)
  // The run is recorded: its id, its event, its own head commit, and that it contains the merge.
  assert.deepEqual(res.after, { run_id: dispatched.id, run_latest_attempt: 1, commit: repo.c[4], artifact: art(dispatched).name, started_at: dispatched.started_at, event: 'workflow_dispatch', contains_merge: true })
  // not_descendant: the side commit's run, and the before run of c2.
  assert.deepEqual(res.passed_over.after, { no_set: 1, other_event: 1, other_branch: 1, not_success: 1, not_descendant: 2, unknown_commit: 1 })
  // The before is still the nearest ancestor of the merge itself.
  assert.equal(res.before.run_id, before.id)
  assert.deepEqual(downloads(r.calls).map(c => c.runId).sort(), [dispatched.id, before.id].sort())
  const s = shotIn(res, 'Home-Screen')
  assert.equal(s.status, 'pair')
  assert.equal(s.after.run_id, dispatched.id)
  assert.equal(s.after.commit, repo.c[4])
  assert.equal(s.before.commit, repo.c[2])
  const a = readRun(out).pictures.find(p => p.details.side === 'after')
  assert.equal(a.commit, repo.c[4])
  assert.equal(a.details.merge_commit, merge)
  assert.equal(a.details.run_id, dispatched.id)
  assert.equal(a.details.contains_merge, true)
  // Three lists: the merge commit's own runs, the successful runs since it, then the before.
  const lists = r.calls.filter(c => c.fn === 'listRuns').map(c => c.q)
  assert.equal(lists.length, 3)
  assert.equal(lists[0].headSha, merge)
  assert.equal(lists[1].headSha, undefined)
  assert.match(lists[1].since, /^\d{4}-\d{2}-\d{2}$/)
  assert.equal(lists[1].until, undefined)
  assert.equal(lists[2].until, dispatched.created_at)
  removeScratchDir(out)
  // A run of the merge commit itself still wins over a later one.
  const own = ciRun(merge, { event: 'workflow_dispatch', hours: 2 })
  const res2 = ok(await fetchWith(withSets([own, dispatched, before]), atC3()))
  assert.deepEqual(res2.after, { run_id: own.id, run_latest_attempt: 1, commit: merge, artifact: art(own).name, started_at: own.started_at })
  assert.deepEqual(res2.passed_over.after, {})
})

await test('no later run that contains the merge yet: ci_pending (no_run), retryable; one with no set listed yet: no_set_yet', async () => {
  // The merge is the tip, c4: a run of an earlier commit or of a side commit does not contain it.
  const p = failed(await fetchWith(withSets([ciRun(repo.c[3], { event: 'schedule', hours: 2 }), ciRun(repo.s1, { event: 'workflow_dispatch', hours: 1 })]), home()), 'ci_pending', /later scheduled or dispatched run/)
  assert.equal(p.reason, 'no_run')
  assert.equal(p.retryable, true)
  assert.deepEqual(p.passed_over, { not_descendant: 2 })
  // A dispatched run that contains c3 is still going.
  const going = ciRun(repo.c[4], { event: 'workflow_dispatch', status: 'in_progress', conclusion: null })
  const p2 = failed(await fetchWith({ runs: [going] }, atC3()), 'ci_pending')
  assert.equal(p2.reason, 'no_run')
  assert.deepEqual(p2.passed_over, { not_success: 1 })
  // The earliest that contains it finished 5 minutes ago and lists no set yet: wait for it,
  // rather than take a later run's set.
  const settling = ciRun(repo.c[4], { event: 'workflow_dispatch', hours: 0.5, updated_at: ago(5 / 60) })
  const later = ciRun(repo.c[4], { event: 'schedule', hours: 0.1 })
  const r3 = await fetchWith(withSets([later], [later, settling]), atC3())
  const p3 = failed(r3, 'ci_pending')
  assert.equal(p3.reason, 'no_set_yet')
  assert.equal(p3.run_id, settling.id)
  assert.equal(downloads(r3.calls).length, 0)
})

await test('a set on attempt 4 after three failed attempts is found and used', async () => {
  const after = ciRun(repo.merge, { attempt: 4 })
  const before = ciRun(repo.c[3], { hours: 6 })
  const a4 = { id: 1, name: `demo-shots-${after.id}-4`, size: 4096, expired: false, created_at: ago(0.5) }
  const a3 = { id: 2, name: `demo-shots-${after.id}-3`, size: 4096, expired: false, created_at: ago(0.8) }
  const other = { id: 3, name: `demo-results-${after.id}-3`, size: 4096, expired: false, created_at: ago(0.2) }
  const world = {
    runs: [after, before],
    artifacts: { [after.id]: [a3, other, a4], [before.id]: [art(before)] },
    sets: { [a4.name]: { [shotFile('Home-Screen')]: png('attempt 4') }, [a3.name]: { [shotFile('Home-Screen')]: png('attempt 3') }, [art(before).name]: { [shotFile('Home-Screen')]: png('b') } },
  }
  const r = await fetchWith(world, home())
  const res = ok(r)
  assert.equal(res.after.run_latest_attempt, 4)
  assert.equal(res.after.artifact, a4.name)
  assert.ok(downloads(r.calls).some(c => c.name === a4.name))
  assert.ok(!downloads(r.calls).some(c => c.name === a3.name || c.name === other.name))
})

await test('two live matching artifacts with one name: ambiguous_set, permanent', async () => {
  const u = usual()
  u.world.artifacts[u.after.id] = [u.aArt, { ...u.aArt, id: u.aArt.id + 1 }]
  const r = await fetchWith(u.world, home())
  assert.equal(failed(r, 'ambiguous_set').run_id, u.after.id)
  assert.equal(downloads(r.calls).length, 0)
})

await test('the iPhone job skipped for the merge commit: ci_unavailable (job_skipped), also in a failed run', async () => {
  const after = ciRun(repo.merge)
  const world = { runs: [after, ciRun(repo.c[3])], jobs: { [after.id]: [{ name: 'other job', status: 'completed', conclusion: 'success' }, { name: JOB, status: 'completed', conclusion: 'skipped' }] } }
  assert.equal(failed(await fetchWith(world, home()), 'ci_unavailable').reason, 'job_skipped')
  // A run that failed in another job, with the iPhone job skipped: no attempt will make a set.
  const failedRun = ciRun(repo.merge, { conclusion: 'failure' })
  const wf = { runs: [failedRun], jobs: { [failedRun.id]: [{ name: 'lint', status: 'completed', conclusion: 'failure' }, { name: JOB, status: 'completed', conclusion: 'skipped' }] } }
  assert.equal(failed(await fetchWith(wf, home()), 'ci_unavailable').reason, 'job_skipped')
  // The job ran but no set: no_set; no such job: job_not_found.
  const w2 = { runs: [after] }
  assert.equal(failed(await fetchWith(w2, home()), 'ci_unavailable').reason, 'no_set')
  const w3 = { runs: [after], jobs: { [after.id]: [{ name: 'other job', status: 'completed', conclusion: 'success' }] } }
  assert.equal(failed(await fetchWith(w3, home()), 'ci_unavailable').reason, 'job_not_found')
})

await test('a run that finished under 10 minutes ago with no set yet: ci_pending (no_set_yet)', async () => {
  const recent = ciRun(repo.merge, { hours: 0.5, updated_at: ago(5 / 60) })
  const res = failed(await fetchWith({ runs: [recent] }, home()), 'ci_pending')
  assert.equal(res.reason, 'no_set_yet')
  // A skipped job is known at once.
  const skipped = { runs: [recent], jobs: { [recent.id]: [{ name: JOB, status: 'completed', conclusion: 'skipped' }] } }
  assert.equal(failed(await fetchWith(skipped, home()), 'ci_unavailable').reason, 'job_skipped')
  // Finished 11 minutes ago: no_set.
  assert.equal(failed(await fetchWith({ runs: [{ ...recent, updated_at: ago(11 / 60) }] }, home()), 'ci_unavailable').reason, 'no_set')
})

await test('older than 7 days: ci_unavailable, for a run, an expired set, and a (signed) commit with no run', async () => {
  const old = ciRun(repo.merge, { hours: 24 * 7 + 1 })
  const w = { runs: [old], artifacts: { [old.id]: [art(old)] }, sets: { [art(old).name]: { [shotFile('Home-Screen')]: png('a') } } }
  assert.equal(failed(await fetchWith(w, home()), 'ci_unavailable').reason, 'too_old')
  // A failed run that old cannot come back either.
  const oldFail = ciRun(repo.merge, { hours: 24 * 8, conclusion: 'failure' })
  assert.equal(failed(await fetchWith({ runs: [oldFail] }, home()), 'ci_unavailable').reason, 'too_old')
  const fresh = ciRun(repo.merge)
  const w2 = { runs: [fresh], artifacts: { [fresh.id]: [art(fresh, { expired: true })] } }
  assert.equal(failed(await fetchWith(w2, home()), 'ci_unavailable').reason, 'too_old')
  // The old merge commit is signed, and log.showSignature is on: its age is still read.
  const gpg = path.join(mk('fakegpg'), 'gpg')
  fs.writeFileSync(gpg, `#!/bin/sh
for a in "$@"; do [ "$a" = --verify ] && { echo 'gpg: made-up signature check' >&2; exit 0; }; done
echo '[GNUPG:] SIG_CREATED D 1 8 00 0 made-up' >&2
printf -- '-----BEGIN PGP SIGNATURE-----\\nmade-up\\n-----END PGP SIGNATURE-----\\n'
`, { mode: 0o755 })
  const oldRepo = makeRepo({ ageDays: 8, signWith: gpg })
  git(oldRepo.dir, ['config', 'log.showSignature', 'true'])
  const r3 = failed(await fetchWith({ runs: [] }, ['--commit', oldRepo.merge, '--shot', 'Home-Screen', '--out', freshOut()], { r: oldRepo }), 'ci_unavailable')
  assert.equal(r3.reason, 'too_old')
  // The before search stops at 7 days too.
  const after = ciRun(repo.merge)
  const tooOldBefore = ciRun(repo.c[3], { hours: 24 * 7 + 2 })
  const w4 = { runs: [after, tooOldBefore], artifacts: { [after.id]: [art(after)], [tooOldBefore.id]: [art(tooOldBefore)] }, sets: { [art(after).name]: { [shotFile('Home-Screen')]: png('a') }, [art(tooOldBefore).name]: { [shotFile('Home-Screen')]: png('b') } } }
  const res4 = ok(await fetchWith(w4, home()))
  assert.equal(res4.before, null)
  assert.equal(res4.passed_over.before.too_old, 1)
})

// ---------- reading a set as data (AC4) ----------

const unsafeCase = async (afterFiles, code, message) => {
  const out = freshOut()
  const u = usual({ afterFiles })
  const r = await fetchWith(u.world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', out])
  failed(r, code, message)
  assert.ok(!fs.existsSync(out), 'nothing was recorded')
  return r
}

await test('a file name with .. in a set is refused', async () => {
  await unsafeCase({ [shotFile('Home-Screen')]: png('a'), 'evil..png': png('x') }, 'unsafe_set', /\.\./)
})

await test('a file in a folder (a name with a slash) in a set is refused', async () => {
  await unsafeCase({ [shotFile('Home-Screen')]: png('a'), sub: { dir: { [shotFile('Home-Screen')]: png('x') } } }, 'unsafe_set', /folder|slash/)
})

await test('a symlink in a set is refused, even one that points inside it', async () => {
  await unsafeCase({ [shotFile('Home-Screen')]: { link: '/etc/hosts' } }, 'unsafe_set', /symlink/)
  await unsafeCase({ 'real.png': png('r'), [shotFile('Home-Screen')]: { link: 'real.png' } }, 'unsafe_set', /symlink/)
})

await test('too many files is refused; exactly 500 is not', async () => {
  const many = n => ({ [shotFile('Home-Screen')]: png('a'), ...Object.fromEntries(Array.from({ length: n - 1 }, (_, i) => [`f${i}.txt`, 'x'])) })
  await unsafeCase(many(501), 'too_many_files')
  const res = ok(await fetchWith(usual({ afterFiles: many(500) }).world, home()))
  assert.equal(shotIn(res, 'Home-Screen').status, 'pair')
  assert.equal(res.after.ignored_files, 499)
})

await test('a .png over 8 MB makes only that name unreadable; exactly 8 MB is read; other files are ignored at any size', async () => {
  const u = usual({ afterFiles: { [shotFile('Home-Screen')]: { bytes: MAX_BYTES + 1 }, [shotFile('Exact')]: png('exact', MAX_BYTES), 'big.log': { bytes: MAX_BYTES + 10 } } })
  const res = ok(await fetchWith(u.world, ['--commit', repo.merge, ...shotArgs('Home-Screen', 'Exact'), '--out', freshOut()]))
  assert.deepEqual(shotIn(res, 'Home-Screen'), { name: 'Home-Screen', status: 'unreadable', after: { reason: 'unreadable', code: 'file_too_large' }, before: null })
  assert.equal(shotIn(res, 'Exact').status, 'after_only')
  assert.equal(res.after.ignored_files, 1)
  // The walk marks the big one without reading it.
  const dir = mk('walk-big')
  writeSet(dir, { 'Big.png': { bytes: MAX_BYTES + 1 } })
  assert.deepEqual(readSet(dir).byKey.get('big'), [{ file: 'Big.png', name: 'Big', code: 'file_too_large' }])
})

await test('a download that writes beside its folder is refused', async () => {
  await unsafeCase({ [shotFile('Home-Screen')]: png('a'), 'escape.png': { outside: true } }, 'unsafe_set', /outside/)
})

await test('a set the API reports as too large is refused before it is downloaded', async () => {
  const u = usual()
  u.world.artifacts[u.after.id] = [{ ...u.aArt, size: 512 * 1024 * 1024 }]
  const r = await fetchWith(u.world, home())
  failed(r, 'set_too_large')
  assert.equal(downloads(r.calls).length, 0)
})

await test('an artifact name with a space or a flag does not match the pattern, so it is never downloaded', async () => {
  const u = usual()
  u.world.artifacts[u.after.id] = [{ ...u.aArt, name: 'demo-shots-1 --dir /etc' }]
  const r = await fetchWith(u.world, home())
  assert.equal(failed(r, 'ci_unavailable').reason, 'no_set')
  assert.equal(downloads(r.calls).length, 0)
})

await test('files that are not PNGs, or do not reduce to a name, are left alone', async () => {
  const u = usual({ afterFiles: { [shotFile('Home-Screen')]: png('a'), 'notes.txt': 'made-up', 'report.json': '{}', '-_0_0A1B2C3D-0000-4000-8000-00000000000A.png': png('x') } })
  const res = ok(await fetchWith(u.world, home()))
  assert.equal(shotIn(res, 'Home-Screen').status, 'pair')
  assert.equal(res.after.ignored_files, 3)
})

await test('a broken PNG makes only its shot unreadable (after) or before_unreadable (before)', async () => {
  const u = usual({
    afterFiles: { [shotFile('Home-Screen')]: Buffer.from('made-up, not a png'), [shotFile('Card')]: png('c a'), [shotFile('Other')]: png('o a') },
    beforeFiles: { [shotFile('Home-Screen')]: png('h b'), [shotFile('Card')]: Buffer.from('made-up, not a png'), [shotFile('Other')]: png('o b') },
  })
  const res = ok(await fetchWith(u.world, ['--commit', repo.merge, ...shotArgs('Home-Screen', 'Card', 'Other'), '--out', freshOut()]))
  assert.deepEqual(shotIn(res, 'Home-Screen').after, { reason: 'unreadable', code: 'not_png' })
  assert.equal(shotIn(res, 'Home-Screen').status, 'unreadable')
  assert.equal(shotIn(res, 'Card').status, 'after_only')
  assert.deepEqual(shotIn(res, 'Card').before, { reason: 'before_unreadable', code: 'not_png' })
  assert.equal(shotIn(res, 'Other').status, 'pair')
  assert.deepEqual(readRun(res.dir).pictures.map(p => p.name).sort(), ['iphone-Card-after', 'iphone-Other-after', 'iphone-Other-before'])
})

await test('a permanent problem with the before set records the afters with before_unreadable', async () => {
  const cases = [
    ['unsafe_set', u => { u.world.sets[u.bArt.name] = { [shotFile('Home-Screen')]: { link: '/etc/hosts' } } }],
    ['too_many_files', u => { u.world.sets[u.bArt.name] = Object.fromEntries(Array.from({ length: 501 }, (_, i) => [`f${i}.txt`, 'x'])) }],
    ['set_too_large', u => { u.world.artifacts[u.before.id] = [{ ...u.bArt, size: 300 * 1024 * 1024 }] }],
    ['ambiguous_set', u => { u.world.artifacts[u.before.id] = [u.bArt, { ...u.bArt, id: 99 }] }],
  ]
  for (const [code, change] of cases) {
    const u = usual()
    change(u)
    const r = await fetchWith(u.world, home())
    const res = ok(r)
    assert.equal(shotIn(res, 'Home-Screen').status, 'after_only', code)
    assert.deepEqual(shotIn(res, 'Home-Screen').before, { reason: 'before_unreadable', code })
    assert.equal(res.before.unreadable, code)
    assert.equal(res.before.run_id, u.before.id)
    assert.deepEqual(readRun(res.dir).pictures.map(p => p.name), ['iphone-Home-Screen-after'])
    if (code === 'set_too_large' || code === 'ambiguous_set') assert.equal(downloads(r.calls).length, 1, `${code}: the before is not downloaded`)
  }
  // A retryable one fails the whole call, so the next try gets the pair.
  const u = usual()
  u.world.throwOn = { [u.bArt.name]: Object.assign(new Error('gh_failed: made up'), { code: 'gh_failed' }) }
  const out = freshOut()
  failed(await fetchWith(u.world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', out]), 'gh_failed')
  assert.ok(!fs.existsSync(out))
})

await test("the tool's own out-of-space error is disk_full and retryable; other file errors are io_error", async () => {
  const u = usual()
  u.world.throwOn = { [u.aArt.name]: Object.assign(new Error('ENOSPC: no space left on device, write'), { code: 'ENOSPC' }) }
  failed(await fetchWith(u.world, home()), 'disk_full')
  u.world.throwOn = { [u.aArt.name]: Object.assign(new Error('EACCES: permission denied'), { code: 'EACCES' }) }
  failed(await fetchWith(u.world, home()), 'io_error')
})

// ---------- cleanup (AC4) ----------

await test('the work folder and every download folder are gone on pass and on fail', async () => {
  const u = usual()
  let seen = []
  const { layer } = stub(u.world)
  const client = layer.makeClient({ repo: SLUG })
  const spy = { ...layer, makeClient: () => ({ ...client, async downloadArtifact(a) { seen.push(a); return client.downloadArtifact(a) } }) }
  const go = github => run(['--config', CFG, ...home()], { cwd: repo.dir, env: { PATH: process.env.PATH, HOME }, github, stdout: sink(), stderr: sink(), limits: FAST, now: NOW })
  const pass = await go(spy)
  assert.equal(pass.exitCode, 0)
  assert.equal(seen.length, 2)
  for (const a of seen) {
    assert.ok(!fs.existsSync(a.dir), `${a.dir} is gone`)
    assert.equal(path.basename(a.tmpDir), 'ghtmp')
    assert.ok(!a.tmpDir.startsWith(path.dirname(a.dir)), "gh's TMPDIR is outside each set's jail")
    assert.equal(path.dirname(a.tmpDir), path.dirname(path.dirname(a.dir)), "gh's TMPDIR is in the work folder")
  }
  assert.deepEqual(workDirs(), [])
  seen = []
  u.world.sets[u.aArt.name] = { 'bad..png': png('x') }
  assert.equal((await go(spy)).exitCode, 1)
  assert.equal(seen.length, 1)
  assert.ok(!fs.existsSync(seen[0].dir))
  assert.deepEqual(workDirs(), [])
  // A gh layer that throws mid-download leaves nothing either.
  const boom = { ...layer, makeClient: () => ({ ...client, async downloadArtifact(a) { fs.writeFileSync(path.join(a.dir, 'half.png'), 'x'); throw Object.assign(new Error('gh_failed: made up'), { code: 'gh_failed' }) } }) }
  const r = await go(boom)
  assert.equal(r.result.code, 'gh_failed')
  assert.deepEqual(workDirs(), [])
})

// ---------- the real gh layer against a fake gh ----------

const FAKE = mk('fakegh')
const FAKE_STATE = path.join(FAKE, 'state.json')
const FAKE_LOG = path.join(FAKE, 'calls.jsonl')
// state: { mode, runs: [API runs], api: { endpoint suffix: answer }, sets: { artifact: { file: base64 } } }.
// Runs are served from `runs`, filtered and paged by the query as the API does.
fs.writeFileSync(path.join(FAKE, 'gh'), `#!/usr/bin/env node
const fs = require('node:fs')
const path = require('node:path')
const { spawn } = require('node:child_process')
const state = JSON.parse(fs.readFileSync(${JSON.stringify(FAKE_STATE)}, 'utf8'))
const argv = process.argv.slice(2)
const log = o => fs.appendFileSync(${JSON.stringify(FAKE_LOG)}, JSON.stringify(o) + '\\n')
log({ pid: process.pid, argv, env: process.env })
const mode = state.mode || 'ok'
const dl = argv[0] === 'run'
const hang = () => {
  process.on('SIGTERM', () => {})
  const c = spawn(process.execPath, ['-e', "process.on('SIGTERM', () => {}); setInterval(() => {}, 1000)"], { stdio: 'ignore' })
  log({ child: c.pid })
  setInterval(() => {}, 1000)
}
const out = s => process.stdout.write(s)
if (mode === 'hang' || (mode === 'hang-download' && dl)) {
  if (dl && process.env.TMPDIR) { fs.writeFileSync(path.join(process.env.TMPDIR, 'gh-made-up.zip'), 'part'); log({ tmp: process.env.TMPDIR }) }
  hang()
} else if (mode === 'fail') { process.stderr.write('made-up failure: HTTP 404 (token ' + (process.env.GH_TOKEN || '') + ')\\n'); process.exit(1) }
else if (mode === 'fail-download' && dl) { out('{"message":"Not Found"}'); process.stderr.write('HTTP 404: Not Found (made-up)\\n'); process.exit(1) }
else if (mode === 'auth') { process.stderr.write('To get started with GitHub CLI, please run:  gh auth login\\n'); process.exit(4) }
else if (mode === 'disk' && dl) { process.stderr.write('write /made-up/zip: no space left on device\\n'); process.exit(1) }
else if (mode === 'flood' && dl) {
  const dir = argv[argv.indexOf('--dir') + 1]
  let i = 0
  setInterval(() => { for (let k = 0; k < 20; k++) fs.writeFileSync(path.join(dir, 'f' + (i++) + '.bin'), Buffer.alloc(64 * 1024)) }, 10)
} else if (mode === 'garbage') { out('<html>not json</html>') }
else if (mode === 'empty' && !dl) { out('{}') }
else if (mode === 'huge' && !dl) { out('{"artifacts":[],"jobs":[],"pad":"' + 'x'.repeat(33 * 1024 * 1024) + '"}') }
else if (argv[0] === 'api') {
  const [p, q = ''] = argv[argv.length - 1].split('?')
  const qs = new URLSearchParams(q)
  if (/\\/actions\\/workflows\\/[^/]+\\/runs$/.test(p) && state.runs) {
    let runs = state.runs.filter(r => (!qs.get('branch') || r.head_branch === qs.get('branch')) && (!qs.get('head_sha') || r.head_sha === qs.get('head_sha')))
    const st = qs.get('status')
    if (st) runs = runs.filter(r => (['success', 'failure', 'cancelled', 'skipped'].includes(st) ? r.conclusion === st : r.status === st))
    const c = qs.get('created')
    if (c) {
      const m = /^(?:>=)?(.+?)(?:\\.\\.(.+))?$/.exec(c)
      runs = runs.filter(r => r.created_at >= m[1] && (!m[2] || r.created_at <= m[2]))
    }
    runs.sort((x, y) => (x.created_at < y.created_at ? 1 : x.created_at > y.created_at ? -1 : 0))
    const per = Number(qs.get('per_page') || 30)
    const page = Number(qs.get('page') || 1)
    out(JSON.stringify({ total_count: runs.length, workflow_runs: runs.slice((page - 1) * per, page * per) }))
  } else {
    const key = Object.keys(state.api || {}).find(k => p.endsWith(k))
    if (!key) { process.stderr.write('made-up 404 for ' + p + '\\n'); process.exit(1) }
    out(JSON.stringify(state.api[key]))
  }
} else if (dl && argv[1] === 'download') {
  const name = argv[argv.indexOf('--name') + 1]
  const dir = argv[argv.indexOf('--dir') + 1]
  for (const [f, b64] of Object.entries(state.sets[name] || {})) fs.writeFileSync(path.join(dir, f), Buffer.from(b64, 'base64'))
} else process.exit(2)
`, { mode: 0o755 })
const readLog = () => (fs.existsSync(FAKE_LOG) ? fs.readFileSync(FAKE_LOG, 'utf8').trim().split('\n').filter(Boolean).map(l => JSON.parse(l)) : [])
const logArgv = () => readLog().filter(l => l.argv).map(l => l.argv)
const setFake = state => { fs.writeFileSync(FAKE_STATE, JSON.stringify(state)); fs.rmSync(FAKE_LOG, { force: true }) }
const apiRun = (id, sha, extra = {}) => {
  const { hours = 1, ...rest } = extra
  return {
    id, run_attempt: 1, head_sha: sha, head_branch: 'main', event: 'push', status: 'completed', conclusion: 'success',
    path: WORKFLOW, created_at: ago(hours), run_started_at: ago(hours), updated_at: ago(hours), repository: { full_name: SLUG }, ...rest,
  }
}
const apiArt = (runId, name, extra = {}) => ({ id: runId + 1, name, size_in_bytes: 2048, expired: false, created_at: ago(0.5), workflow_run: { id: runId }, ...extra })
const fakeWorld = () => {
  const after = apiRun(9101, repo.merge)
  const before = apiRun(9100, repo.c[3], { hours: 3 })
  return {
    runs: [after, before],
    api: {
      'actions/runs/9101/artifacts': { total_count: 1, artifacts: [apiArt(9101, 'demo-shots-9101-1')] },
      'actions/runs/9100/artifacts': { total_count: 1, artifacts: [apiArt(9100, 'demo-shots-9100-1')] },
      'actions/runs/9101/jobs': { total_count: 1, jobs: [{ name: JOB, status: 'completed', conclusion: 'success' }] },
    },
    sets: {
      'demo-shots-9101-1': { [shotFile('Home-Screen')]: png('fa').toString('base64') },
      'demo-shots-9100-1': { [shotFile('Home-Screen')]: png('fb').toString('base64') },
    },
  }
}
// The parent shell holds keys a deny-list would miss, gh settings that would point it
// elsewhere, and a relative PATH entry. Only the allow-list may reach gh.
const SECRETS = {
  SUPABASE_SERVICE_ROLE_KEY: 'fake-service-role-key-for-tests',
  LINEAR_API_KEY: 'fake-linear-key-for-tests',
  GH_ENTERPRISE_TOKEN: 'fake-enterprise-token-for-tests',
  GITHUB_ENTERPRISE_TOKEN: 'fake-enterprise-token-2-for-tests',
  DATABASE_URL: 'postgres://fake:fake-db-password@db.example.invalid/demo',
  NODE_OPTIONS: '--max-old-space-size=1234',
  GH_HOST: 'ghe.example.invalid',
  GH_REPO: 'evil-owner/evil-repo',
  GH_DEBUG: 'api',
  HTTPS_PROXY: 'http://proxy.example.invalid:3128',
  BROWSER: 'fake-browser',
  GH_PAGER: 'fake-pager',
}
const TOKEN = 'fake-gh-token-value-for-tests-0001'
const PARENT_ENV = {
  PATH: `relbin:.:${FAKE}:${process.env.PATH}`, HOME, ...SECRETS,
  GH_TOKEN: TOKEN, GITHUB_TOKEN: 'fake-github-token-value-for-tests', GH_CONFIG_DIR: mk('ghcfg'), XDG_CONFIG_HOME: mk('xdg'),
}
const envNames = env => Object.keys(env).filter(k => !(process.platform === 'darwin' && k === '__CF_USER_TEXT_ENCODING')).sort()
const realFetch = async (args, { env = PARENT_ENV, limits = FAST, tmp } = {}) => {
  const stdout = sink()
  const stderr = sink()
  const res = await run(['--config', CFG, ...args], { cwd: repo.dir, env, github, stdout, stderr, limits, now: NOW, ...(tmp ? { tmpdir: tmp } : {}) })
  assert.deepEqual(JSON.parse(stdout.text()), res.result, 'one JSON object is printed')
  return { ...res, stdout: stdout.text(), stderr: stderr.text() }
}
const endAll = async () => { for (const l of readLog()) { if (l.pid) started.add(l.pid); if (l.child) started.add(l.child) } }

await test('the real gh layer: exact argument lists, the repo in every call, no shell', async () => {
  const w = fakeWorld()
  setFake(w)
  // A work folder path a shell would act on.
  const odd = mk('tmp odd;$(touch PWNED)')
  const out = freshOut()
  ok(await realFetch(['--commit', repo.merge, '--shot', 'Home-Screen', '--out', out], { tmp: odd }))
  const since = new Date(NOW - 8 * 86400_000).toISOString().slice(0, 10)
  const api = e => ['api', '--hostname', 'github.com', '--method', 'GET', `repos/${SLUG}/${e}`]
  const argvs = logArgv()
  assert.deepEqual(argvs.slice(0, 4), [
    api(`actions/workflows/phone.yml/runs?branch=main&head_sha=${repo.merge}&per_page=100`),
    api('actions/runs/9101/artifacts?per_page=100'),
    api(`actions/workflows/phone.yml/runs?branch=main&status=success&created=${encodeURIComponent(`${since}..${w.runs[0].created_at}`)}&per_page=100&page=1`),
    api('actions/runs/9100/artifacts?per_page=100'),
  ])
  const dl = argvs.filter(a => a[0] === 'run')
  assert.equal(dl.length, 2)
  for (const [a, id, name] of [[dl[0], '9101', 'demo-shots-9101-1'], [dl[1], '9100', 'demo-shots-9100-1']]) {
    assert.deepEqual(a.slice(0, 7), ['run', 'download', id, '--repo', `github.com/${SLUG}`, '--name', name])
    assert.equal(a[7], '--dir')
    assert.ok(a[8].startsWith(fs.realpathSync(odd)), 'the folder is one argument, spaces and all')
    assert.equal(a.length, 9)
  }
  assert.equal(argvs.length, 6)
  assert.ok(!fs.existsSync(path.join(fs.realpathSync(odd), '..', 'PWNED')) && !fs.existsSync('PWNED') && !fs.existsSync(path.join(repo.dir, 'PWNED')), 'no shell ran the folder name')
  assert.deepEqual(workDirs(odd), [])
  removeScratchDir(out)
})

await test('the real gh layer: gh gets only the allow-listed environment (TMPDIR for a download), and no token is printed', async () => {
  setFake(fakeWorld())
  const r = await realFetch(home())
  ok(r)
  const base = ['GH_CONFIG_DIR', 'GH_NO_UPDATE_NOTIFIER', 'GH_PROMPT_DISABLED', 'GH_TOKEN', 'GITHUB_TOKEN', 'HOME', 'NO_COLOR', 'PATH', 'XDG_CONFIG_HOME']
  const log = readLog().filter(l => l.env)
  assert.equal(log.length, 6)
  for (const { argv, env } of log) {
    if (argv[0] === 'run') {
      assert.deepEqual(envNames(env), [...base, 'TMPDIR'].sort())
      assert.match(env.TMPDIR, new RegExp(`^${TMP}/phone-ci-fetch-[A-Za-z0-9]{6}/ghtmp$`))
    } else assert.deepEqual(envNames(env), base)
    assert.equal(env.GH_PROMPT_DISABLED, '1')
    assert.equal(env.GH_NO_UPDATE_NOTIFIER, '1')
    assert.equal(env.NO_COLOR, '1')
    assert.ok(env.PATH.split(':').every(p => p.startsWith('/')), 'PATH holds absolute entries only')
    for (const v of Object.values(SECRETS)) assert.ok(!JSON.stringify(env).includes(v), `gh saw ${v}`)
  }
  for (const text of [r.stdout, r.stderr]) assert.ok(!text.includes(TOKEN) && !text.includes('fake-github-token-value'))
  // Without the optional names in the parent, gh gets only the fixed ones.
  setFake(fakeWorld())
  ok(await realFetch(home(), { env: { PATH: PARENT_ENV.PATH, HOME } }))
  for (const { argv, env } of readLog().filter(l => l.env))
    assert.deepEqual(envNames(env), argv[0] === 'run' ? ['GH_NO_UPDATE_NOTIFIER', 'GH_PROMPT_DISABLED', 'HOME', 'NO_COLOR', 'PATH', 'TMPDIR'] : ['GH_NO_UPDATE_NOTIFIER', 'GH_PROMPT_DISABLED', 'HOME', 'NO_COLOR', 'PATH'])
})

await test('the real gh layer: the API pages; the before found on page 2', async () => {
  const w = fakeWorld()
  const newer = Array.from({ length: 100 }, (_, i) => apiRun(8000 + i, UNKNOWN, { hours: 1.5 + i / 100 }))
  w.runs.push(...newer)
  setFake(w)
  const res = ok(await realFetch(home()))
  assert.equal(res.before.run_id, 9100)
  assert.equal(res.passed_over.before.unknown_commit, 100)
  const paged = logArgv().map(a => a[a.length - 1]).filter(e => e.includes('status=success'))
  assert.deepEqual(paged.map(e => /page=(\d+)$/.exec(e)[1]), ['1', '2'])
})

await test('the real gh layer: a merge with no run of its own reads the successful runs created since it', async () => {
  const later = apiRun(9201, repo.c[4], { event: 'workflow_dispatch', hours: 1 })
  const before = apiRun(9200, repo.c[2], { event: 'schedule', hours: 3 })
  setFake({
    runs: [later, before],
    api: {
      'actions/runs/9201/artifacts': { total_count: 1, artifacts: [apiArt(9201, 'demo-shots-9201-1')] },
      'actions/runs/9200/artifacts': { total_count: 1, artifacts: [apiArt(9200, 'demo-shots-9200-1')] },
    },
    sets: {
      'demo-shots-9201-1': { [shotFile('Home-Screen')]: png('la').toString('base64') },
      'demo-shots-9200-1': { [shotFile('Home-Screen')]: png('lb').toString('base64') },
    },
  })
  const res = ok(await realFetch(atC3()))
  assert.equal(res.after.run_id, 9201)
  assert.equal(res.after.event, 'workflow_dispatch')
  assert.equal(res.after.contains_merge, true)
  assert.equal(res.before.run_id, 9200)
  // Created since the day before the merge commit's date.
  const committed = Number(git(repo.dir, ['show', '-s', '--format=%ct', repo.c[3]])) * 1000
  const since = new Date(committed - 86400_000).toISOString().slice(0, 10)
  const since8 = new Date(NOW - 8 * 86400_000).toISOString().slice(0, 10)
  const api = e => ['api', '--hostname', 'github.com', '--method', 'GET', `repos/${SLUG}/${e}`]
  const argvs = logArgv()
  assert.deepEqual(argvs.slice(0, 5), [
    api(`actions/workflows/phone.yml/runs?branch=main&head_sha=${repo.c[3]}&per_page=100`),
    api(`actions/workflows/phone.yml/runs?branch=main&status=success&created=${encodeURIComponent(`>=${since}`)}&per_page=100&page=1`),
    api('actions/runs/9201/artifacts?per_page=100'),
    api(`actions/workflows/phone.yml/runs?branch=main&status=success&created=${encodeURIComponent(`${since8}..${later.created_at}`)}&per_page=100&page=1`),
    api('actions/runs/9200/artifacts?per_page=100'),
  ])
  assert.equal(argvs.filter(a => a[0] === 'run').length, 2)
})

await test('the real gh layer: 300 runs or more read exactly three pages, then search_capped', async () => {
  const w = fakeWorld()
  w.runs = [w.runs[0], ...Array.from({ length: 305 }, (_, i) => apiRun(5000 + i, UNKNOWN, { hours: 1.5 + i / 100 }))]
  setFake(w)
  const res = ok(await realFetch(home()))
  assert.deepEqual(shotIn(res, 'Home-Screen').before, { reason: 'search_capped' })
  assert.equal(res.passed_over.before.capped_by, 'run_pages')
  assert.equal(logArgv().filter(a => a[a.length - 1].includes('status=success')).length, 3)
})

await test('the real gh layer: a run with no set reads its jobs (latest attempt); a skipped job gives job_skipped', async () => {
  const w = fakeWorld()
  w.api['actions/runs/9101/artifacts'] = { total_count: 0, artifacts: [] }
  w.api['actions/runs/9101/jobs'] = { total_count: 1, jobs: [{ name: JOB, status: 'completed', conclusion: 'skipped' }] }
  setFake(w)
  const res = failed(await realFetch(home()), 'ci_unavailable')
  assert.equal(res.reason, 'job_skipped')
  assert.ok(logArgv().some(a => a[a.length - 1] === `repos/${SLUG}/actions/runs/9101/jobs?filter=latest&per_page=100`))
})

await test('the real gh layer: what the API says is normalized, and a run or artifact missing a field is dropped', async () => {
  const w = fakeWorld()
  const after = apiRun(9101, repo.merge, { run_attempt: 4, hours: 2, run_started_at: ago(1), path: `${WORKFLOW}@refs/heads/main` })
  const broken = apiRun(9102, repo.merge)
  delete broken.created_at
  w.runs = [after, broken, w.runs[1]]
  w.api['actions/runs/9101/artifacts'] = { total_count: 4, artifacts: [
    apiArt(9101, 'demo-shots-9101-3', { expired: true, created_at: ago(0.1) }),
    apiArt(9101, 'demo-shots-9101-2', { size_in_bytes: undefined, created_at: ago(0.2) }),
    apiArt(9101, 'demo-shots-9101-x', { created_at: undefined }),
    apiArt(9101, `demo-shots-${'x'.repeat(190)}`, { created_at: ago(0.05) }),
    apiArt(9101, 'demo-shots-9101-4'),
  ] }
  w.sets['demo-shots-9101-4'] = w.sets['demo-shots-9101-1']
  setFake(w)
  const res = ok(await realFetch(home()))
  assert.equal(res.after.run_id, 9101)
  assert.equal(res.after.run_latest_attempt, 4)
  assert.equal(res.after.started_at, ago(1), 'the clock is the run start, not its creation')
  assert.equal(res.after.artifact, 'demo-shots-9101-4')
  const pic = readRun(res.dir).pictures.find(p => p.details.side === 'after')
  assert.equal(pic.clock, ago(1))
  assert.equal(pic.details.workflow, WORKFLOW)
})

await test('the real gh layer: direct calls refuse what is not plain before gh runs', async () => {
  setFake(fakeWorld())
  const client = github.makeClient({ repo: SLUG, env: PARENT_ENV, limits: FAST })
  for (const [runId, name] of [[9101, '-x'], [9101, 'has space'], [0, 'demo-shots-1'], [9101, '.hidden'], [-1, 'demo-shots-1']])
    await rejectsCode(client.downloadArtifact({ runId, name, dir: mk('never') }), 'gh_bad_output')
  for (const bad of ['/actions/runs', '../other/repo/actions', 'actions/../../x', 'https://example.invalid/x', 'actions/runs/ 1', 'actions\\runs'])
    await rejectsCode(client.getJson(bad), 'bad_endpoint')
  const late = github.makeClient({ repo: SLUG, env: PARENT_ENV, limits: FAST, deadline: Date.now() - 1 })
  await assert.rejects(late.getJson('actions/runs/9101/jobs'), e => e.code === 'timeout' && /not started/.test(e.message))
  assert.deepEqual(readLog(), [], 'gh never ran')
  setFake({ ...fakeWorld(), mode: 'empty' })
  await rejectsCode(client.runArtifacts(9101), 'gh_bad_output')
  setFake({ ...fakeWorld(), mode: 'huge' })
  await rejectsCode(client.runJobs(9101), 'gh_bad_output')
  await endAll()
})

await test('the real gh layer: a gh that never answers times out (retryable) and its whole group is killed', async () => {
  setFake({ ...fakeWorld(), mode: 'hang' })
  const t0 = Date.now()
  const r = await realFetch(home(), { limits: { ...FAST, ghMs: 300, termGraceMs: 150 } })
  failed(r, 'gh_timeout')
  assert.equal(r.result.call, 'api actions/workflows/phone.yml/runs')
  assert.ok(Date.now() - t0 < 4000, 'bounded')
  const log = readLog()
  const ghPid = log.find(l => l.argv).pid
  const childPid = log.find(l => l.child).child
  started.add(ghPid); started.add(childPid)
  assert.ok(await waitDead(ghPid, 1000), 'gh was killed')
  assert.ok(await waitDead(childPid, 1000), "gh's child, in its group, was killed")
})

await test("the real gh layer: the overall limit stops a slow download with timeout; gh's temp file goes with the work folder", async () => {
  setFake({ ...fakeWorld(), mode: 'hang-download' })
  const r = await realFetch(home(), { limits: { ...FAST, totalMs: 600, downloadMs: 5000, termGraceMs: 100 } })
  const res = failed(r, 'timeout')
  assert.equal(res.call, 'run download 9101 demo-shots-9101-1')
  assert.equal(res.run_id, 9101)
  const log = readLog()
  assert.ok(log.some(l => l.argv && l.argv[0] === 'run' && l.argv[1] === 'download'), 'the download had started')
  const tmp = log.find(l => l.tmp).tmp
  assert.match(tmp, /\/phone-ci-fetch-[A-Za-z0-9]{6}\/ghtmp$/)
  assert.ok(!fs.existsSync(tmp) && !fs.existsSync(path.dirname(tmp)), "gh's TMPDIR and the work folder are gone")
  await endAll()
  for (const l of log) if (l.child) assert.ok(await waitDead(l.child, 1000))
})

await test('the real gh layer: each failure gives its code, retryable, with the call it came from', async () => {
  for (const [mode, code, call, words] of [
    ['fail', 'gh_failed', 'api actions/workflows/phone.yml/runs', /made-up failure/],
    ['garbage', 'gh_bad_output', 'api actions/workflows/phone.yml/runs'],
    ['auth', 'gh_auth', 'api actions/workflows/phone.yml/runs', /gh auth login/],
    ['fail-download', 'gh_failed', 'run download 9101 demo-shots-9101-1', /404/],
    ['disk', 'disk_full', 'run download 9101 demo-shots-9101-1', /no space left/],
  ]) {
    setFake({ ...fakeWorld(), mode })
    const r = await realFetch(home())
    const res = failed(r, code, words)
    assert.equal(res.call, call, mode)
    if (call.startsWith('run download')) assert.equal(res.run_id, 9101)
    for (const text of [r.stdout, r.stderr]) assert.ok(!text.includes(TOKEN), 'the token is not printed')
    if (mode === 'fail') assert.match(res.message, /\[redacted\]/)
  }
})

await test('the real gh layer: a download that keeps writing is stopped at the entry and byte limits', async () => {
  for (const [limits, code] of [[{ downloadMaxEntries: 30 }, 'too_many_files'], [{ downloadMaxBytes: 1024 * 1024 }, 'set_too_large']]) {
    setFake({ ...fakeWorld(), mode: 'flood' })
    const t0 = Date.now()
    const res = failed(await realFetch(home(), { limits: { ...FAST, ...limits } }), code)
    assert.equal(res.run_id, 9101)
    assert.ok(Date.now() - t0 < 1900, 'stopped by the watch, not the timeout')
    const pid = readLog().find(l => l.argv && l.argv[0] === 'run').pid
    started.add(pid)
    assert.ok(await waitDead(pid, 1000), 'gh was killed')
  }
})

await test('the real gh layer: no gh on PATH gives no_gh', async () => {
  // git stays reachable (the tool reads the repo first); gh is not there.
  const gitOnly = mk('gitonly')
  const gitPath = spawnSync('sh', ['-c', 'command -v git'], { encoding: 'utf8' }).stdout.trim()
  if (!fs.existsSync(path.join(gitOnly, 'git'))) fs.symlinkSync(gitPath, path.join(gitOnly, 'git'))
  failed(await realFetch(home(), { env: { PATH: gitOnly, HOME } }), 'no_gh')
})

await test('iphoneRunsInProgress: each waiting state counts, another workflow does not, an API error throws', async () => {
  const states = ['in_progress', 'queued', 'pending', 'waiting', 'requested']
  const runs = states.map((status, i) => apiRun(9200 + i, repo.merge, { status, conclusion: null, head_branch: 'feature-x', event: 'pull_request' }))
  const otherFile = apiRun(9300, repo.merge, { status: 'in_progress', conclusion: null, path: '.github/workflows/other.yml' })
  setFake({ runs: [...runs, otherFile, apiRun(9301, repo.merge)], sets: {} })
  const r = await github.iphoneRunsInProgress({ repoDir: repo.dir, workflow: WORKFLOW, env: PARENT_ENV, limits: FAST })
  assert.equal(r.in_progress, true)
  assert.deepEqual(r.runs.map(x => [x.id, x.status]), runs.map(x => [x.id, x.status]))
  assert.deepEqual(logArgv().map(a => a[a.length - 1]), states.map(s => `repos/${SLUG}/actions/workflows/phone.yml/runs?status=${s}&per_page=100`))
  setFake({ runs: [otherFile, apiRun(9301, repo.merge)], sets: {} })
  assert.equal((await github.iphoneRunsInProgress({ repoDir: repo.dir, workflow: WORKFLOW, env: PARENT_ENV, limits: FAST })).in_progress, false)
  setFake({ mode: 'fail', sets: {} })
  await rejectsCode(github.iphoneRunsInProgress({ repoDir: repo.dir, workflow: WORKFLOW, env: PARENT_ENV, limits: FAST }), 'gh_failed')
})

// ---------- sweeping what an earlier fetch left ----------

await test('the sweep: an orphan download into a dead fetch\'s folder is killed with its group; nothing else is', async () => {
  const dead = path.join(TMP, 'phone-ci-fetch-AbC123')
  const oldOwner = path.join(TMP, 'phone-ci-fetch-OlD456')
  const live = path.join(TMP, 'phone-ci-fetch-XyZ789')
  const fresh = path.join(TMP, 'phone-ci-fetch-FrE5h0')
  for (const [d, owner] of [[dead, { pid: deadPid, started: new Date().toISOString() }],
    [oldOwner, { pid: process.pid, started: new Date(Date.now() - 2 * 3600_000).toISOString() }],
    [live, { pid: process.pid, started: new Date().toISOString() }], [fresh, null]]) {
    fs.mkdirSync(path.join(d, 'after', 'set'), { recursive: true })
    if (owner) fs.writeFileSync(path.join(d, 'owner.json'), JSON.stringify(owner))
  }
  setFake({ mode: 'hang-download', sets: {} })
  const orphan = spawn(path.join(FAKE, 'gh'), ['run', 'download', '1', '--repo', `github.com/${SLUG}`, '--name', 'demo-shots-1', '--dir', path.join(dead, 'after', 'set')],
    { detached: true, stdio: 'ignore', env: { PATH: process.env.PATH, TMPDIR: path.join(dead, 'after') } })
  const bystander = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)', '--', 'run', 'download', '--dir', path.join(dead, 'after', 'set')], { detached: true, stdio: 'ignore' })
  started.add(orphan.pid); started.add(bystander.pid)
  for (let t = 0; t < 4000 && !readLog().some(l => l.child); t += 25) await sleep(25)
  const kid = readLog().find(l => l.child).child
  started.add(kid)
  try {
    const removed = sweepWorkDirs(TMP, { env: process.env })
    assert.deepEqual(removed.sort(), [dead, oldOwner].sort())
    assert.ok(await waitDead(orphan.pid, 2000), 'the orphan download was killed')
    assert.ok(await waitDead(kid, 2000), "the orphan's child was killed")
    assert.ok(alive(bystander.pid), 'a process that only names the folder is left alone')
    assert.ok(fs.existsSync(live) && fs.existsSync(fresh))
    // A fetch sweeps at its start.
    fs.mkdirSync(path.join(dead, 'after'), { recursive: true })
    fs.writeFileSync(path.join(dead, 'owner.json'), JSON.stringify({ pid: deadPid, started: new Date().toISOString() }))
    failed(await fetchWith(usual().world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', path.join(T, 'elsewhere')]), 'outside_scratch')
    assert.ok(!fs.existsSync(dead), 'swept at the start of a fetch')
  } finally {
    try { process.kill(-bystander.pid, 'SIGKILL') } catch {}
    for (const d of [dead, oldOwner, live, fresh]) fs.rmSync(d, { recursive: true, force: true })
  }
})

// ---------- the command line ----------

for (const [sig, code] of [['SIGTERM', 143], ['SIGINT', 130], ['SIGHUP', 129]]) {
  await test(`${sig} mid-download ends gh, removes the work folder, prints interrupted and exits ${code}`, async () => {
    setFake({ ...fakeWorld(), mode: 'hang-download' })
    const child = spawn(process.execPath, [path.join(HERE, 'phone-ci-fetch.mjs'), '--config', CFG, ...home()], {
      cwd: repo.dir, env: { ...PARENT_ENV, TMPDIR: TMP }, stdio: ['ignore', 'pipe', 'pipe'],
    })
    started.add(child.pid)
    let out = ''
    child.stdout.on('data', d => { out += d })
    const exited = new Promise(r => child.on('exit', c => r(c)))
    for (let t = 0; t < 8000 && !readLog().some(l => l.child); t += 25) await sleep(25)
    const log = readLog()
    const dl = log.find(l => l.argv && l.argv[0] === 'run')
    assert.ok(dl, 'the download started')
    const kid = log.find(l => l.child).child
    started.add(dl.pid); started.add(kid)
    assert.equal(workDirs().length, 1, 'the fetch has its work folder')
    child.kill(sig)
    assert.equal(await exited, code)
    const res = JSON.parse(out)
    assert.equal(res.code, 'interrupted')
    assert.equal(res.retryable, true)
    assert.equal(typeof res.seconds, 'number')
    assert.ok(await waitDead(dl.pid, 2000), 'gh was killed')
    assert.ok(await waitDead(kid, 2000), "gh's child was killed")
    assert.deepEqual(workDirs(), [])
  })
}

await test('the command prints one JSON object: exit 0 on a pass, 1 on a refusal', async () => {
  setFake(fakeWorld())
  const out = freshOut()
  const cli = args => spawnSync(process.execPath, [path.join(HERE, 'phone-ci-fetch.mjs'), '--config', CFG, ...args], {
    cwd: repo.dir, env: { ...PARENT_ENV, TMPDIR: TMP }, encoding: 'utf8', timeout: 15000,
  })
  const r = cli(['--commit', repo.merge, '--shot', 'Home-Screen', '--out', out])
  assert.equal(r.status, 0, r.stdout + r.stderr)
  const res = JSON.parse(r.stdout)
  assert.equal(res.ok, true)
  assert.equal(shotIn(res, 'Home-Screen').status, 'pair')
  assert.ok(!r.stdout.includes(TOKEN) && !r.stderr.includes(TOKEN))
  removeScratchDir(out)
  const bad = cli(['--commit', repo.merge, '--shot', 'bad.png', '--out', freshOut()])
  assert.equal(bad.status, 1)
  const one = JSON.parse(bad.stdout)
  assert.equal(one.code, 'bad_name')
  assert.equal(one.retryable, false)
  assert.equal(logArgv().length, 6, 'the refusal asked nothing of gh')
})

console.log(`\n${passed} passed, ${skipped} skipped, ${failures} failed`)
if (failures) process.exit(1)
NODE
