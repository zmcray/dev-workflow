#!/usr/bin/env bash
# Tests for the iPhone picture fetch from CI screenshot sets (scripts/pictures/phone-ci-fetch.mjs)
# and its gh layer (scripts/pictures/lib/github.mjs).
#
# Hermetic: no gh, no network, no token. Each case builds a throwaway git repo of a made-up
# product whose origin points at a made-up github.com repo. Most cases replace the gh calls
# of lib/github.mjs with a stub that serves made-up runs, artifacts, jobs and screenshot sets.
# A few run the real lib/github.mjs against a fake `gh` executable (a small Node script, first
# on PATH) to check its argument lists, the environment it gets, a timeout, a failure and
# output that is not JSON. This repo is public: every name, id and value here is made up.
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
const { run, screenshotName, sweepWorkDirs } = tool
const github = await load('lib/github.mjs')
const { readRun } = await load('lib/manifest.mjs')
const { scratchDir, removeScratchDir } = await load('lib/scratch.mjs')

const WORK = /^phone-ci-fetch-/
const workDirs = (tmp = TMP) => fs.readdirSync(tmp).filter(n => WORK.test(n))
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
    assert.deepEqual(left, [], 'the case left a work folder behind')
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
const BLOCK = {
  iphone: {
    workflow: WORKFLOW,
    artifact_pattern: PATTERN,
    job: JOB,
    scheme: 'Demo',
    project: 'app/Demo.xcodeproj',
    device_type: 'iPhone 99',
    runtime: 'iOS 99.1',
    launch: { arguments: ['--demo-stub'], environment: {} },
  },
}
const CFG = path.join(mk('cfg'), 'pictures.json')
fs.writeFileSync(CFG, JSON.stringify({ pictures: BLOCK }))

const git = (cwd, args, env = {}) => {
  const r = spawnSync('git', ['-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', '-c', 'commit.gpgsign=false', ...args], { cwd, encoding: 'utf8', env: { ...process.env, ...env } })
  if (r.status !== 0) throw new Error(`git ${args.join(' ')}: ${r.stderr}`)
  return r.stdout.trim()
}

let repoCount = 0
// A repo with main c0..c4 (c4 is the merge commit, at origin/main) and a side commit s1 off
// c2 that is not an ancestor of c4. `age` sets every commit's date that many days back.
function makeRepo({ origin = ORIGIN, ageDays = 0 } = {}) {
  const dir = mk(`repo-${++repoCount}`)
  git(dir, ['init', '-q', '-b', 'main'])
  if (origin) git(dir, ['remote', 'add', 'origin', origin])
  const when = new Date(Date.now() - ageDays * 86400_000).toISOString()
  const commit = n => {
    fs.writeFileSync(path.join(dir, 'file.txt'), `${n}\n`)
    git(dir, ['add', '-A'])
    git(dir, ['commit', '-q', '-m', n], { GIT_COMMITTER_DATE: when, GIT_AUTHOR_DATE: when })
    return git(dir, ['rev-parse', 'HEAD'])
  }
  const c = ['c0', 'c1', 'c2'].map(commit)
  git(dir, ['checkout', '-q', '-b', 'side'])
  const s1 = commit('s1')
  git(dir, ['checkout', '-q', 'main'])
  c.push(commit('c3'), commit('c4'))
  git(dir, ['update-ref', 'refs/remotes/origin/main', c[4]])
  git(dir, ['symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/main'])
  return { dir, c, s1, merge: c[4] }
}
const repo = makeRepo()
const UNKNOWN = 'abcdef0123456789abcdef0123456789abcdef01'

// A made-up PNG whose one pixel's colour comes from `seed`, with a text chunk the cleaner drops.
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

// world: { runs, artifacts: { runId: [...] }, jobs: { runId: [...] }, sets: { artifactName: { file: Buffer | { dir } | { link } | { outside } } } }
function stub(world) {
  const calls = []
  const client = {
    async listRuns(q) { calls.push({ fn: 'listRuns', q }); return structuredClone(world.runs) },
    async runArtifacts(id) { calls.push({ fn: 'runArtifacts', id }); return structuredClone(world.artifacts?.[id] ?? []) },
    async runJobs(id) { calls.push({ fn: 'runJobs', id }); return structuredClone(world.jobs?.[id] ?? [{ name: JOB, status: 'completed', conclusion: 'success' }]) },
    async downloadArtifact({ runId, name, dir }) {
      calls.push({ fn: 'downloadArtifact', runId, name, dir })
      assert.deepEqual(fs.readdirSync(dir), [], 'each set goes into a new empty folder')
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
const ok = r => { assert.equal(r.exitCode, 0, `wanted ok, got ${JSON.stringify(r.result)}`); assert.equal(r.result.ok, true); return r.result }
const failed = (r, code, message) => {
  assert.equal(r.exitCode, 1)
  assert.equal(r.result.ok, false)
  assert.equal(r.result.code, code, `wanted ${code}, got ${r.result.code}: ${r.result.message}`)
  if (message) assert.match(r.result.message, message)
  return r.result
}
const downloads = calls => calls.filter(c => c.fn === 'downloadArtifact')
const shotIn = (res, name) => res.screenshots.find(s => s.name === name)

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

// ---------- names ----------

await test('a screenshot name drops the per-run suffix and every .png', async () => {
  assert.equal(screenshotName('Home-Screen_0_3CA93063-E17E-43E0-B5DA-DB8F10C511C9.png.png'), 'Home-Screen')
  assert.equal(screenshotName('Home-Screen_12_3ca93063-e17e-43e0-b5da-db8f10c511c9.png'), 'Home-Screen')
  assert.equal(screenshotName('Home-Screen.png'), 'Home-Screen')
  assert.equal(screenshotName('Home-Screen.PNG_0_3CA93063-E17E-43E0-B5DA-DB8F10C511C9.png'), 'Home-Screen')
  assert.equal(screenshotName('notes.txt'), null)
  assert.equal(screenshotName('.png'), null)
})

// ---------- arguments ----------

await test('arguments: required flags, three shots at most, before keys for named shots only', async () => {
  const out = freshOut()
  const world = usual().world
  failed(await fetchWith(world, ['--shot', 'Home-Screen', '--out', out]), 'bad_arg', /--commit/)
  failed(await fetchWith(world, ['--commit', repo.merge, '--out', out]), 'bad_arg', /--shot/)
  failed(await fetchWith(world, ['--commit', repo.merge, '--shot', 'A']), 'bad_arg', /--out/)
  failed(await fetchWith(world, ['--commit', repo.merge, '--shot', 'A', '--shot', 'B', '--shot', 'C', '--shot', 'D', '--out', out]), 'bad_arg', /three/)
  failed(await fetchWith(world, ['--commit', repo.merge, '--shot', 'A', '--shot', 'A', '--out', out]), 'bad_arg', /twice/)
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

await test('a shot named with the per-run suffix, a .png, or odd characters is refused', async () => {
  const out = freshOut()
  for (const bad of ['Home-Screen.png', 'Home-Screen_0_3CA93063-E17E-43E0-B5DA-DB8F10C511C9', '../etc', 'a/b', '-flag', 'has space', ''])
    failed(await fetchWith(usual().world, ['--commit', repo.merge, '--shot', bad, '--out', out]), 'bad_name')
  failed(await fetchWith(usual().world, ['--commit', repo.merge, '--shot', 'A', '--before-of', 'A=x/y', '--out', out]), 'bad_name')
})

await test('an output folder outside the scratch folder is refused before any gh call', async () => {
  const r = await fetchWith(usual().world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', path.join(T, 'elsewhere')])
  failed(r, 'outside_scratch')
  assert.equal(r.calls.filter(c => c.fn !== 'makeClient').length, 0)
})

// ---------- the repo gh talks to ----------

await test('the repo comes from origin and must be on github.com', async () => {
  const at = url => { const r = makeRepo({ origin: url }); return github.repoFromOrigin(r.dir) }
  assert.equal(at('https://github.com/example-owner/demo-app.git'), 'example-owner/demo-app')
  assert.equal(at('https://github.com/example-owner/demo-app'), 'example-owner/demo-app')
  assert.equal(at('git@github.com:example-owner/demo-app.git'), 'example-owner/demo-app')
  assert.equal(at('ssh://git@github.com/example-owner/demo-app.git'), 'example-owner/demo-app')
  assert.equal(at('https://someone@GitHub.com/example-owner/demo.app'), 'example-owner/demo.app')
  for (const bad of ['https://gitlab.example.test/example-owner/demo-app.git', 'https://github.com.evil.test/example-owner/demo-app',
    'https://ghe.example.test/example-owner/demo-app', 'git://github.com/example-owner/demo-app', 'https://github.com/example-owner',
    'https://github.com/example-owner/demo-app/extra', 'https://github.com/example-owner/..', 'file:///tmp/demo', '/tmp/demo-app',
    'git@gitlab.example.test:example-owner/demo-app.git', 'git@github.com.evil.test:example-owner/demo-app.git', 'https://github.com:8443/example-owner/demo-app'])
    throwsCode(() => at(bad), 'not_github')
  const none = makeRepo({ origin: null })
  throwsCode(() => github.repoFromOrigin(none.dir), 'not_github')
})

await test("a repo whose origin has a token in its URL is used, and the token is never printed", async () => {
  const r = makeRepo({ origin: 'https://x-access:fake-url-token-123@github.com/example-owner/demo-app.git' })
  assert.equal(github.repoFromOrigin(r.dir), 'example-owner/demo-app')
  const bad = makeRepo({ origin: 'https://x-access:fake-url-token-123@gitlab.example.test/example-owner/demo-app.git' })
  throwsCode(() => github.repoFromOrigin(bad.dir), 'not_github')
  assert.throws(() => github.repoFromOrigin(bad.dir), e => !e.message.includes('fake-url-token-123'))
})

// ---------- choosing the two sets (AC1) ----------

await test('a pair: the set of the merge commit and the newest earlier set, two downloads only', async () => {
  const u = usual()
  const out = freshOut()
  const r = await fetchWith(u.world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', out])
  const res = ok(r)
  assert.equal(r.calls.find(c => c.fn === 'makeClient').repo, SLUG)
  assert.deepEqual(downloads(r.calls).map(c => c.name).sort(), [u.aArt.name, u.bArt.name].sort())
  assert.equal(res.repo, SLUG)
  assert.equal(res.merge_commit, repo.merge)
  assert.deepEqual(res.after, { run_id: u.after.id, attempt: 1, commit: repo.merge, artifact: u.aArt.name, started_at: u.after.started_at })
  assert.deepEqual(res.before, { run_id: u.before.id, attempt: 1, commit: repo.c[3], artifact: u.bArt.name, started_at: u.before.started_at })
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
  const emptyRun = ciRun(repo.c[2], { hours: 2 })
  u.world.runs.push(skippedRun, emptyRun)
  u.world.jobs = { [skippedRun.id]: [{ name: JOB, status: 'completed', conclusion: 'skipped' }] }
  const res = ok(await fetchWith(u.world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()]))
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
  const r = await fetchWith(u.world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()])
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
  const p = failed(await fetchWith(w2, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()]), 'ci_pending')
  assert.equal(p.reason, 'no_run')
  assert.deepEqual(p.passed_over, { other_branch: 1, other_workflow: 1, other_event: 1 })
})

await test('schedule and workflow_dispatch runs count; the before is the newest by start time, not list order', async () => {
  const after = ciRun(repo.merge, { event: 'workflow_dispatch', hours: 1 })
  const older = ciRun(repo.c[2], { event: 'schedule', hours: 9 })
  const newer = ciRun(repo.c[3], { event: 'schedule', hours: 4 })
  const world = {
    runs: [older, after, newer],
    artifacts: { [after.id]: [art(after)], [older.id]: [art(older)], [newer.id]: [art(newer)] },
    sets: { [art(after).name]: { [shotFile('Home-Screen')]: png('a') }, [art(older).name]: { [shotFile('Home-Screen')]: png('o') }, [art(newer).name]: { [shotFile('Home-Screen')]: png('n') } },
  }
  const res = ok(await fetchWith(world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()]))
  assert.equal(res.after.run_id, after.id)
  assert.equal(res.before.run_id, newer.id)
})

await test('a merge commit that is not on the default branch is refused', async () => {
  failed(await fetchWith(usual().world, ['--commit', repo.s1, '--shot', 'Home-Screen', '--out', freshOut()]), 'not_on_default_branch')
  failed(await fetchWith(usual().world, ['--commit', 'no-such-ref', '--shot', 'Home-Screen', '--out', freshOut()]), 'bad_commit')
})

// ---------- names in the two sets (AC2) ----------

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

  const res2 = ok(await fetchWith(u.world, ['--commit', repo.merge, '--shot', 'Nobody-Said', '--shot', 'Gone-Before', '--before-of', 'Gone-Before=Not-There', '--out', freshOut()]))
  assert.deepEqual(shotIn(res2, 'Nobody-Said').before, { reason: 'not_named' })
  assert.equal(shotIn(res2, 'Nobody-Said').status, 'after_only')
  assert.deepEqual(shotIn(res2, 'Gone-Before').before, { reason: 'screenshot_missing', from: 'Not-There' })
})

await test('a name in neither set reads screenshot_missing; one only in the before set too', async () => {
  const u = usual()
  const res = ok(await fetchWith(u.world, ['--commit', repo.merge, '--shot', 'Not-Anywhere', '--shot', 'Old-Card', '--shot', 'Home-Screen', '--out', freshOut()]))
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
  const res = ok(await fetchWith(u.world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()]))
  assert.equal(shotIn(res, 'Home-Screen').status, 'pair')
  const recorded = readRun(res.dir).pictures
  assert.equal(recorded.find(p => p.details.side === 'before').details.file, 'home-screen_0_0A1B2C3D-0000-4000-8000-00000000000B.png')
})

await test('two files in one set that reduce to the same name read ambiguous, and are not recorded', async () => {
  const u = usual({ afterFiles: { [shotFile('Home-Screen', 0)]: png('one'), [shotFile('Home-Screen', 1)]: png('two'), [shotFile('Other')]: png('o') } })
  const res = ok(await fetchWith(u.world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--shot', 'Other', '--out', freshOut()]))
  assert.equal(shotIn(res, 'Home-Screen').status, 'ambiguous')
  assert.deepEqual(shotIn(res, 'Home-Screen').after, { reason: 'ambiguous', files: 2 })
  assert.ok(!readRun(res.dir).pictures.some(p => p.details.screenshot === 'Home-Screen'))
})

await test('no earlier set within 7 days: the after alone, before no_earlier_set (none still reads new_screen)', async () => {
  const after = ciRun(repo.merge)
  const world = { runs: [after], artifacts: { [after.id]: [art(after)] }, sets: { [art(after).name]: { [shotFile('Home-Screen')]: png('a'), [shotFile('Fresh')]: png('f') } } }
  const r = await fetchWith(world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--shot', 'Fresh', '--before-of', 'Fresh=none', '--out', freshOut()])
  const res = ok(r)
  assert.equal(res.before, null)
  assert.deepEqual(shotIn(res, 'Home-Screen').before, { reason: 'no_earlier_set' })
  assert.deepEqual(shotIn(res, 'Fresh').before, { reason: 'new_screen' })
  assert.equal(downloads(r.calls).length, 1)
})

// ---------- pending and unavailable (AC3) ----------

for (const [label, extra, reason] of [
  ['in progress', { status: 'in_progress', conclusion: null }, 'in_progress'],
  ['queued', { status: 'queued', conclusion: null }, 'in_progress'],
  ['failed', { conclusion: 'failure' }, 'failure'],
  ['cancelled', { conclusion: 'cancelled' }, 'cancelled'],
]) {
  await test(`the merge commit's run ${label}: ci_pending, nothing downloaded`, async () => {
    const after = ciRun(repo.merge, extra)
    // A failed attempt may have uploaded a set; it is not used.
    const world = { runs: [after, ciRun(repo.c[3])], artifacts: { [after.id]: [art(after)] }, sets: { [art(after).name]: { [shotFile('Home-Screen')]: png('a') } } }
    const r = await fetchWith(world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()])
    const res = failed(r, 'ci_pending')
    assert.equal(res.reason, reason)
    assert.equal(res.run_id, after.id)
    assert.equal(downloads(r.calls).length, 0)
  })
}

await test('no run for a recent merge commit yet: ci_pending (no_run)', async () => {
  const res = failed(await fetchWith({ runs: [ciRun(repo.c[3])] }, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()]), 'ci_pending')
  assert.equal(res.reason, 'no_run')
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
  const r = await fetchWith(world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()])
  const res = ok(r)
  assert.equal(res.after.attempt, 4)
  assert.equal(res.after.artifact, a4.name)
  assert.ok(downloads(r.calls).some(c => c.name === a4.name))
  assert.ok(!downloads(r.calls).some(c => c.name === a3.name || c.name === other.name))
})

await test('the iPhone job skipped for the merge commit: ci_unavailable (job_skipped)', async () => {
  const after = ciRun(repo.merge)
  const world = { runs: [after, ciRun(repo.c[3])], jobs: { [after.id]: [{ name: 'other job', status: 'completed', conclusion: 'success' }, { name: JOB, status: 'completed', conclusion: 'skipped' }] } }
  const res = failed(await fetchWith(world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()]), 'ci_unavailable')
  assert.equal(res.reason, 'job_skipped')
  // The job ran but no set: no_set; no such job: job_not_found.
  const w2 = { runs: [after] }
  assert.equal(failed(await fetchWith(w2, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()]), 'ci_unavailable').reason, 'no_set')
  const w3 = { runs: [after], jobs: { [after.id]: [{ name: 'other job', status: 'completed', conclusion: 'success' }] } }
  assert.equal(failed(await fetchWith(w3, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()]), 'ci_unavailable').reason, 'job_not_found')
})

await test('older than 7 days: ci_unavailable, for a run, an expired set, and a commit with no run', async () => {
  const old = ciRun(repo.merge, { hours: 24 * 7 + 1 })
  const w = { runs: [old], artifacts: { [old.id]: [art(old)] }, sets: { [art(old).name]: { [shotFile('Home-Screen')]: png('a') } } }
  const r1 = failed(await fetchWith(w, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()]), 'ci_unavailable')
  assert.equal(r1.reason, 'too_old')
  // A failed run that old cannot come back either.
  const oldFail = ciRun(repo.merge, { hours: 24 * 8, conclusion: 'failure' })
  assert.equal(failed(await fetchWith({ runs: [oldFail] }, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()]), 'ci_unavailable').reason, 'too_old')
  const fresh = ciRun(repo.merge)
  const w2 = { runs: [fresh], artifacts: { [fresh.id]: [art(fresh, { expired: true })] } }
  assert.equal(failed(await fetchWith(w2, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()]), 'ci_unavailable').reason, 'too_old')
  const oldRepo = makeRepo({ ageDays: 8 })
  const r3 = failed(await fetchWith({ runs: [] }, ['--commit', oldRepo.merge, '--shot', 'Home-Screen', '--out', freshOut()], { r: oldRepo }), 'ci_unavailable')
  assert.equal(r3.reason, 'too_old')
  // The before search stops at 7 days too.
  const after = ciRun(repo.merge)
  const tooOldBefore = ciRun(repo.c[3], { hours: 24 * 7 + 2 })
  const w4 = { runs: [after, tooOldBefore], artifacts: { [after.id]: [art(after)], [tooOldBefore.id]: [art(tooOldBefore)] }, sets: { [art(after).name]: { [shotFile('Home-Screen')]: png('a') }, [art(tooOldBefore).name]: { [shotFile('Home-Screen')]: png('b') } } }
  const res4 = ok(await fetchWith(w4, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()]))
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

await test('a file over the size limit, and too many files, are refused', async () => {
  await unsafeCase({ [shotFile('Home-Screen')]: { bytes: 8 * 1024 * 1024 + 1 } }, 'unsafe_set', /size|large/)
  const many = Object.fromEntries(Array.from({ length: 501 }, (_, i) => [`f${i}.txt`, 'x']))
  await unsafeCase(many, 'too_many_files')
})

await test('a download that writes beside its folder is refused', async () => {
  await unsafeCase({ [shotFile('Home-Screen')]: png('a'), 'escape.png': { outside: true } }, 'unsafe_set', /outside/)
})

await test('a set the API reports as too large is refused before it is downloaded', async () => {
  const u = usual()
  u.world.artifacts[u.after.id] = [{ ...u.aArt, size: 512 * 1024 * 1024 }]
  const r = await fetchWith(u.world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()])
  failed(r, 'set_too_large')
  assert.equal(downloads(r.calls).length, 0)
})

await test('an artifact or run id from the API that is not plain is refused before it reaches gh', async () => {
  const u = usual()
  u.world.artifacts[u.after.id] = [{ ...u.aArt, name: 'demo-shots-1 --dir /etc' }]
  // Not plain, so it does not match the pattern either: no set.
  const r = await fetchWith(u.world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()])
  assert.equal(failed(r, 'ci_unavailable').reason, 'no_set')
  assert.equal(downloads(r.calls).length, 0)
})

await test('files that are not PNGs, or do not reduce to a name, are left alone', async () => {
  const u = usual({ afterFiles: { [shotFile('Home-Screen')]: png('a'), 'notes.txt': 'made-up', 'report.json': '{}', '-_0_0A1B2C3D-0000-4000-8000-00000000000A.png': png('x') } })
  const res = ok(await fetchWith(u.world, ['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()]))
  assert.equal(shotIn(res, 'Home-Screen').status, 'pair')
  assert.equal(res.after.ignored_files, 3)
})

await test('a PNG in a set that is broken fails the fetch with the library\'s code', async () => {
  await unsafeCase({ [shotFile('Home-Screen')]: Buffer.from('not a png at all, made up') }, 'not_png')
})

// ---------- cleanup (AC4) ----------

await test('the work folder and every download folder are gone on pass and on fail', async () => {
  const u = usual()
  let seenDirs = []
  const { layer } = stub(u.world)
  const client = layer.makeClient({ repo: SLUG })
  const spy = { ...layer, makeClient: () => ({ ...client, async downloadArtifact(a) { seenDirs.push(a.dir); return client.downloadArtifact(a) } }) }
  const pass = await run(['--config', CFG, '--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()], { cwd: repo.dir, env: { PATH: process.env.PATH, HOME }, github: spy, stdout: sink(), stderr: sink(), limits: FAST, now: NOW })
  assert.equal(pass.exitCode, 0)
  assert.equal(seenDirs.length, 2)
  for (const d of seenDirs) assert.ok(!fs.existsSync(d), `${d} is gone`)
  assert.deepEqual(workDirs(), [])
  seenDirs = []
  u.world.sets[u.bArt.name] = { 'bad..png': png('x') }
  const fail = await run(['--config', CFG, '--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()], { cwd: repo.dir, env: { PATH: process.env.PATH, HOME }, github: spy, stdout: sink(), stderr: sink(), limits: FAST, now: NOW })
  assert.equal(fail.exitCode, 1)
  assert.equal(seenDirs.length, 2)
  for (const d of seenDirs) assert.ok(!fs.existsSync(d), `${d} is gone`)
  assert.deepEqual(workDirs(), [])
  // A gh layer that throws mid-download leaves nothing either.
  const boom = { ...layer, makeClient: () => ({ ...client, async downloadArtifact(a) { fs.writeFileSync(path.join(a.dir, 'half.png'), 'x'); throw Object.assign(new Error('gh_failed: made up'), { code: 'gh_failed' }) } }) }
  failed({ ...(await run(['--config', CFG, '--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()], { cwd: repo.dir, env: { PATH: process.env.PATH, HOME }, github: boom, stdout: sink(), stderr: sink(), limits: FAST, now: NOW })) }, 'gh_failed')
  assert.deepEqual(workDirs(), [])
})

await test('a stale work folder of a dead fetch is swept at start; a live one stays', async () => {
  const dead = path.join(TMP, 'phone-ci-fetch-AbC123')
  const live = path.join(TMP, 'phone-ci-fetch-XyZ789')
  for (const [d, pid] of [[dead, deadPid], [live, process.pid]]) {
    fs.mkdirSync(path.join(d, 'after', 'set'), { recursive: true })
    fs.writeFileSync(path.join(d, 'owner.json'), JSON.stringify({ pid }))
  }
  try {
    const removed = sweepWorkDirs(TMP)
    assert.deepEqual(removed, [dead])
    assert.ok(fs.existsSync(live))
  } finally {
    fs.rmSync(live, { recursive: true, force: true })
    fs.rmSync(dead, { recursive: true, force: true })
  }
})

// ---------- the real gh layer against a fake gh ----------

const FAKE = mk('fakegh')
const FAKE_STATE = path.join(FAKE, 'state.json')
const FAKE_LOG = path.join(FAKE, 'calls.jsonl')
fs.writeFileSync(path.join(FAKE, 'gh'), `#!/usr/bin/env node
const fs = require('node:fs')
const path = require('node:path')
const { spawn } = require('node:child_process')
const state = JSON.parse(fs.readFileSync(${JSON.stringify(FAKE_STATE)}, 'utf8'))
const argv = process.argv.slice(2)
fs.appendFileSync(${JSON.stringify(FAKE_LOG)}, JSON.stringify({ pid: process.pid, argv, env: process.env, cwd: process.cwd() }) + '\\n')
const hang = () => {
  process.on('SIGTERM', () => {})
  const c = spawn(process.execPath, ['-e', "process.on('SIGTERM', () => {}); setInterval(() => {}, 1000)"], { stdio: 'ignore' })
  fs.appendFileSync(${JSON.stringify(FAKE_LOG)}, JSON.stringify({ child: c.pid }) + '\\n')
  setInterval(() => {}, 1000)
}
const mode = state.mode || 'ok'
if (mode === 'hang' || (mode === 'hang-download' && argv[0] === 'run')) hang()
else if (mode === 'fail') { process.stderr.write('made-up failure: HTTP 404 (token ' + (process.env.GH_TOKEN || '') + ')\\n'); process.exit(1) }
else if (mode === 'garbage') { process.stdout.write('<html>not json</html>'); process.exit(0) }
else if (argv[0] === 'api') {
  const endpoint = argv[argv.length - 1].split('?')[0]
  const key = Object.keys(state.api).find(k => endpoint.endsWith(k))
  if (!key) { process.stderr.write('made-up 404 for ' + endpoint + '\\n'); process.exit(1) }
  process.stdout.write(JSON.stringify(state.api[key]))
} else if (argv[0] === 'run' && argv[1] === 'download') {
  const name = argv[argv.indexOf('--name') + 1]
  const dir = argv[argv.indexOf('--dir') + 1]
  for (const [f, b64] of Object.entries(state.sets[name] || {})) fs.writeFileSync(path.join(dir, f), Buffer.from(b64, 'base64'))
} else process.exit(2)
`, { mode: 0o755 })
const readLog = () => (fs.existsSync(FAKE_LOG) ? fs.readFileSync(FAKE_LOG, 'utf8').trim().split('\n').filter(Boolean).map(l => JSON.parse(l)) : [])
const setFake = state => { fs.writeFileSync(FAKE_STATE, JSON.stringify(state)); fs.rmSync(FAKE_LOG, { force: true }) }
const apiRun = (id, sha, extra = {}) => ({
  id, run_attempt: 1, head_sha: sha, head_branch: 'main', event: 'push', status: 'completed', conclusion: 'success',
  path: WORKFLOW, created_at: ago(extra.hours ?? 1), run_started_at: ago(extra.hours ?? 1), repository: { full_name: SLUG }, ...extra,
})
const apiArt = (runId, name) => ({ id: runId + 1, name, size_in_bytes: 2048, expired: false, created_at: ago(0.5), workflow_run: { id: runId } })
const fakeWorld = () => {
  const after = apiRun(9101, repo.merge)
  const before = apiRun(9100, repo.c[3], { hours: 3 })
  return {
    api: {
      'actions/workflows/phone.yml/runs': { total_count: 2, workflow_runs: [after, before] },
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
  return { ...res, stdout: stdout.text(), stderr: stderr.text() }
}

await test('the real gh layer: exact argument lists, --repo or the repo in the endpoint on every call, no shell', async () => {
  setFake(fakeWorld())
  // A work folder path a shell would act on.
  const odd = mk('tmp odd;$(touch PWNED)')
  const out = freshOut()
  const r = await realFetch(['--commit', repo.merge, '--shot', 'Home-Screen', '--out', out], { tmp: odd })
  ok(r)
  const log = readLog().filter(l => l.argv)
  const since = new Date(NOW - 8 * 86400_000).toISOString().slice(0, 10)
  const api = e => ['api', '--hostname', 'github.com', '--method', 'GET', `repos/${SLUG}/${e}`]
  const argvs = log.map(l => l.argv)
  assert.deepEqual(argvs.slice(0, 4), [
    api(`actions/workflows/phone.yml/runs?branch=main&head_sha=${repo.merge}&per_page=100`),
    api('actions/runs/9101/artifacts?per_page=100'),
    api(`actions/workflows/phone.yml/runs?branch=main&status=success&created=%3E%3D${since}&per_page=100&page=1`),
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
  for (const a of argvs) assert.ok(a.includes('--repo') || a.some(x => x.startsWith(`repos/${SLUG}/`)), `every call names the repo: ${a.join(' ')}`)
  assert.ok(!fs.existsSync(path.join(fs.realpathSync(odd), '..', 'PWNED')) && !fs.existsSync('PWNED') && !fs.existsSync(path.join(repo.dir, 'PWNED')), 'no shell ran the folder name')
  assert.deepEqual(workDirs(odd), [])
  removeScratchDir(out)
})

await test('the real gh layer: gh gets only the allow-listed environment, and no token is printed', async () => {
  setFake(fakeWorld())
  const r = await realFetch(['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()])
  ok(r)
  const log = readLog().filter(l => l.env)
  assert.ok(log.length >= 4)
  for (const { env } of log) {
    assert.deepEqual(envNames(env), ['GH_CONFIG_DIR', 'GH_NO_UPDATE_NOTIFIER', 'GH_PROMPT_DISABLED', 'GH_TOKEN', 'GITHUB_TOKEN', 'HOME', 'NO_COLOR', 'PATH', 'XDG_CONFIG_HOME'])
    assert.equal(env.GH_PROMPT_DISABLED, '1')
    assert.equal(env.GH_NO_UPDATE_NOTIFIER, '1')
    assert.equal(env.NO_COLOR, '1')
    assert.ok(env.PATH.split(':').every(p => p.startsWith('/')), 'PATH holds absolute entries only')
    for (const v of Object.values(SECRETS)) assert.ok(!JSON.stringify(env).includes(v), `gh saw ${v}`)
  }
  for (const text of [r.stdout, r.stderr]) assert.ok(!text.includes(TOKEN) && !text.includes('fake-github-token-value'))
  // Without the optional names in the parent, gh gets only the fixed ones.
  setFake(fakeWorld())
  ok(await realFetch(['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()], { env: { PATH: PARENT_ENV.PATH, HOME } }))
  for (const { env } of readLog().filter(l => l.env))
    assert.deepEqual(envNames(env), ['GH_NO_UPDATE_NOTIFIER', 'GH_PROMPT_DISABLED', 'HOME', 'NO_COLOR', 'PATH'])
})

await test('the real gh layer: a gh that never answers times out and its whole group is killed', async () => {
  setFake({ ...fakeWorld(), mode: 'hang' })
  const t0 = Date.now()
  const r = await realFetch(['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()], { limits: { ...FAST, ghMs: 300, termGraceMs: 150 } })
  failed(r, 'gh_timeout')
  assert.ok(Date.now() - t0 < 4000, 'bounded')
  const log = readLog()
  const ghPid = log.find(l => l.argv).pid
  const childPid = log.find(l => l.child).child
  started.add(ghPid); started.add(childPid)
  assert.ok(await waitDead(ghPid, 1000), 'gh was killed')
  assert.ok(await waitDead(childPid, 1000), "gh's child, in its group, was killed")
})

await test('the real gh layer: the overall limit stops a slow fetch with timeout', async () => {
  setFake({ ...fakeWorld(), mode: 'hang-download' })
  const r = await realFetch(['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()], { limits: { ...FAST, totalMs: 600, downloadMs: 5000, termGraceMs: 100 } })
  failed(r, 'timeout')
  for (const l of readLog()) { if (l.pid) started.add(l.pid); if (l.child) started.add(l.child) }
  for (const l of readLog()) if (l.child) assert.ok(await waitDead(l.child, 1000))
})

await test('the real gh layer: a non-zero exit gives gh_failed with its words, and the token redacted', async () => {
  setFake({ ...fakeWorld(), mode: 'fail' })
  const r = await realFetch(['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()])
  failed(r, 'gh_failed', /made-up failure/)
  for (const text of [r.stdout, r.stderr]) assert.ok(!text.includes(TOKEN), 'the token is not printed')
  assert.match(r.result.message, /\[redacted\]/)
})

await test('the real gh layer: output that is not JSON gives gh_bad_output', async () => {
  setFake({ ...fakeWorld(), mode: 'garbage' })
  failed(await realFetch(['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()]), 'gh_bad_output')
})

await test('the real gh layer: no gh on PATH gives no_gh', async () => {
  // git stays reachable (the tool reads the repo first); gh is not there.
  const gitOnly = mk('gitonly')
  const gitPath = spawnSync('sh', ['-c', 'command -v git'], { encoding: 'utf8' }).stdout.trim()
  if (!fs.existsSync(path.join(gitOnly, 'git'))) fs.symlinkSync(gitPath, path.join(gitOnly, 'git'))
  failed(await realFetch(['--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()], { env: { PATH: gitOnly, HOME } }), 'no_gh')
})

await test('iphoneRunsInProgress: says whether a run of the workflow is queued or in progress', async () => {
  const busy = apiRun(9200, repo.merge, { status: 'in_progress', conclusion: null, head_branch: 'feature-x', event: 'pull_request' })
  setFake({ api: { 'actions/workflows/phone.yml/runs': { total_count: 1, workflow_runs: [busy] } }, sets: {} })
  const r = await github.iphoneRunsInProgress({ repoDir: repo.dir, workflow: WORKFLOW, env: PARENT_ENV, limits: FAST })
  assert.equal(r.in_progress, true)
  assert.deepEqual(r.runs.map(x => x.id), [9200])
  const argvs = readLog().filter(l => l.argv).map(l => l.argv)
  assert.deepEqual(argvs.map(a => a[a.length - 1]), [
    `repos/${SLUG}/actions/workflows/phone.yml/runs?status=in_progress&per_page=100`,
    `repos/${SLUG}/actions/workflows/phone.yml/runs?status=queued&per_page=100`,
  ])
  setFake({ api: { 'actions/workflows/phone.yml/runs': { total_count: 1, workflow_runs: [apiRun(9201, repo.merge)] } }, sets: {} })
  const idle = await github.iphoneRunsInProgress({ repoDir: repo.dir, workflow: WORKFLOW, env: PARENT_ENV, limits: FAST })
  assert.equal(idle.in_progress, false)
})

// ---------- the command line ----------

await test('SIGTERM mid-download ends gh, removes the work folder, prints interrupted and exits 143', async () => {
  setFake({ ...fakeWorld(), mode: 'hang-download' })
  const child = spawn(process.execPath, [path.join(HERE, 'phone-ci-fetch.mjs'), '--config', CFG, '--commit', repo.merge, '--shot', 'Home-Screen', '--out', freshOut()], {
    cwd: repo.dir, env: { ...PARENT_ENV, TMPDIR: TMP }, stdio: ['ignore', 'pipe', 'pipe'],
  })
  started.add(child.pid)
  let out = ''
  child.stdout.on('data', d => { out += d })
  const exited = new Promise(r => child.on('exit', code => r(code)))
  for (let t = 0; t < 8000 && !readLog().some(l => l.child); t += 25) await sleep(25)
  const log = readLog()
  const dl = log.find(l => l.argv && l.argv[0] === 'run')
  assert.ok(dl, 'the download started')
  const kid = log.find(l => l.child).child
  started.add(dl.pid); started.add(kid)
  assert.equal(workDirs().length, 1, 'the fetch has its work folder')
  child.kill('SIGTERM')
  assert.equal(await exited, 143)
  assert.equal(JSON.parse(out).code, 'interrupted')
  assert.ok(await waitDead(dl.pid, 2000), 'gh was killed')
  assert.ok(await waitDead(kid, 2000), "gh's child was killed")
  assert.deepEqual(workDirs(), [])
})

await test('the command prints one JSON object and exits 0 on a pass', async () => {
  setFake(fakeWorld())
  const out = freshOut()
  const r = spawnSync(process.execPath, [path.join(HERE, 'phone-ci-fetch.mjs'), '--config', CFG, '--commit', repo.merge, '--shot', 'Home-Screen', '--out', out], {
    cwd: repo.dir, env: { ...PARENT_ENV, TMPDIR: TMP }, encoding: 'utf8', timeout: 15000,
  })
  assert.equal(r.status, 0, r.stdout + r.stderr)
  const res = JSON.parse(r.stdout)
  assert.equal(res.ok, true)
  assert.equal(shotIn(res, 'Home-Screen').status, 'pair')
  assert.ok(!r.stdout.includes(TOKEN) && !r.stderr.includes(TOKEN))
  removeScratchDir(out)
})

console.log(`\n${passed} passed, ${skipped} skipped, ${failures} failed`)
if (failures) process.exit(1)
NODE
