// Picture tools: the repo's `pictures` block (Picture taking plan, D9, U5). Every picture
// tool reads its settings here, so a change cannot widen its own rules: the block comes from
// the default branch's .linear-project.json (`git show refs/remotes/origin/<branch>:...`), never
// from the working tree or an exported commit. `--config <file>` is the one override, for
// the tools' own checks before a repo's block has merged.
//
// The whole block is checked here, both parts, and anything not named below is refused:
//
//   "pictures": {
//     "web": {
//       "route": "fixtures" | "check_app",
//       "fixtures_dir": "test/fixtures/api",                relative, no ..
//       "install": ["npm", "ci"],                            argv, no shell; the tool appends
//                                                            --ignore-scripts --prefer-offline
//       "serve": ["node_modules/.bin/vite", "--host", "{host}", "--port", "{port}"],
//       "api_prefix": "/api",
//       "clock": "2030-01-15T09:00:00-05:00",                ISO 8601 with its offset
//       "timezone": "America/Chicago",
//       "allow_hosts": ["fonts.example-cdn.test"],           plain host names, https only
//       "ignore_query": ["nocache"],
//       "width": 1280,                                       1280 or 390; 1280 when left out
//       "browser": "/absolute/path/to/chrome"                optional
//     },
//     "iphone": {
//       "workflow": ".github/workflows/ios.yml",
//       "artifact_pattern": "app-screens-*",
//       "job": "Build / phone tests",                        the CI job's name, as CI shows it
//       "scheme": "App", "project": "ios/App.xcodeproj",
//       "device_type": "iPhone 17 Pro", "runtime": "iOS 26.5",
//       "fixtures_dir": "test/fixtures/api",                 needed when a setting is a fixture body
//       "launch": {
//         "arguments": ["--use-stub-data", "-app.skipWelcome", "YES"],
//         "environment": {
//           "APP_STUB_CLOCK": "1900000000",                  a literal
//           "APP_STUB_AGENDA": { "fixture_body": "agenda.get.json", "encoding": "base64" | "json" }
//         }
//       }
//     }
//   }
//
// A setting whose name ends in _SCRIPT may only come from a fixture file: the block cannot
// give it as a literal value.
//
// Under the check_app route only route, width and browser are kept: that route is not built.
//
// --config refuses a file inside any git work tree, so a change cannot widen its own rules
// through a file it carries; a scratch file under $TMPDIR is the way.
//
// Error codes: bad_config, cannot_open, no_default_branch, config_in_repo.

import fs from 'node:fs'
import path from 'node:path'
import { git as gitRun, inWorkTree } from './export.mjs'

export const WEB_WIDTHS = Object.freeze([1280, 390])
export const WEB_ROUTES = Object.freeze(['fixtures', 'check_app'])
const PROJECT_FILE = '.linear-project.json'

const refuse = (code, message) => Object.assign(new Error(message), { code })
const bad = (where, why) => refuse('bad_config', `pictures block: ${where} ${why}`)
const isObject = v => v !== null && typeof v === 'object' && !Array.isArray(v)
const deepFreeze = v => {
  if (v && typeof v === 'object') {
    for (const x of Object.values(v)) deepFreeze(x)
    Object.freeze(v)
  }
  return v
}

const HOST = /^(?=.{1,253}$)[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$/
const CLOCK = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2}(?:\.\d{1,3})?)?(?:Z|[+-]\d{2}:\d{2})$/
const API_PREFIX = /^(?:\/[A-Za-z0-9._~-]+)+$/
const QUERY_NAME = /^[A-Za-z0-9._~-]{1,100}$/
const ARG = /^[^\0\n\r]{1,300}$/
const WORKFLOW = /^\.github\/workflows\/[A-Za-z0-9_-][A-Za-z0-9._-]*\.ya?ml$/
const ARTIFACT = /^[A-Za-z0-9._*-]{1,200}$/
const PLAIN = /^[A-Za-z0-9][A-Za-z0-9 ._()-]{0,99}$/
const JOB = /^[A-Za-z0-9][A-Za-z0-9 ._()\/-]{0,199}$/
const RUNTIME = /^(?:[A-Za-z]+OS \d+(?:\.\d+){0,2}|com\.apple\.CoreSimulator\.SimRuntime\.[A-Za-z]+OS-\d+(?:-\d+){0,2})$/
const LAUNCH_ARG = /^[A-Za-z0-9._:=+-]{1,200}$/
const ENV_NAME = /^[A-Z][A-Z0-9_]{0,99}$/
const ENV_VALUE = /^[A-Za-z0-9 ._:=+,\/-]{0,500}$/
const FIXTURE_FILE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,199}\.json$/
const ENCODINGS = new Set(['base64', 'json'])

function keysOnly(obj, allowed, where) {
  if (!isObject(obj)) throw bad(where, 'must be an object')
  for (const k of Object.keys(obj)) if (!allowed.includes(k)) throw bad(where, `has an unknown key "${k}" (allowed: ${allowed.join(', ')})`)
}

function relativePath(value, where) {
  if (typeof value !== 'string' || !value || value.length > 300 || value.startsWith('/') || value.includes('\\') || /[\0\n\r]/.test(value))
    throw bad(where, 'must be a path relative to the repo root')
  const parts = value.split('/')
  if (parts.some(p => p === '..' || p === '.' || p === '')) throw bad(where, 'must be a plain relative path (no .., no ., no empty part)')
  return value
}

function command(value, where, { serve = false, install = false } = {}) {
  if (!Array.isArray(value) || !value.length || value.length > 40) throw bad(where, 'must be a list of arguments, the command first (no shell string)')
  for (const a of value) if (typeof a !== 'string' || !ARG.test(a)) throw bad(where, 'holds an argument that is not a plain one-line string')
  if (value[0].startsWith('-')) throw bad(where, 'must start with the command, not a flag')
  if (install && value.some(a => /ignore.?scripts/i.test(a)))
    throw bad(where, 'may not mention ignore-scripts in any form: the tool always appends --ignore-scripts')
  if (serve) {
    if (!value.some(a => a.includes('{host}'))) throw bad(where, 'must place the host with {host}: the tool sets it to 127.0.0.1')
    if (!value.some(a => a.includes('{port}'))) throw bad(where, 'must place the port with {port}: the tool picks a free one')
  }
  return [...value]
}

function checkWeb(web) {
  const where = 'web'
  keysOnly(web, ['route', 'fixtures_dir', 'install', 'serve', 'api_prefix', 'clock', 'timezone', 'allow_hosts', 'ignore_query', 'width', 'browser'], where)
  if (!WEB_ROUTES.includes(web.route)) throw bad('web.route', `must be one of ${WEB_ROUTES.join(', ')}`)
  const out = { route: web.route }
  if (web.width !== undefined && !WEB_WIDTHS.includes(web.width)) throw bad('web.width', `must be ${WEB_WIDTHS.join(' or ')}`)
  out.width = web.width ?? 1280
  if (web.browser !== undefined) {
    if (typeof web.browser !== 'string' || !path.isAbsolute(web.browser) || /[\0\n\r]/.test(web.browser)) throw bad('web.browser', 'must be an absolute path')
    out.browser = web.browser
  } else out.browser = null
  // The check app route is allowed in the block but not built: its other keys are left out,
  // unchecked, so nothing can use them.
  if (web.route === 'check_app') return out
  for (const k of ['fixtures_dir', 'install', 'serve', 'api_prefix', 'clock', 'timezone'])
    if (web[k] === undefined) throw bad(`web.${k}`, 'is required for the fixtures route')
  out.fixtures_dir = relativePath(web.fixtures_dir, 'web.fixtures_dir')
  out.install = command(web.install, 'web.install', { install: true })
  out.serve = command(web.serve, 'web.serve', { serve: true })
  if (typeof web.api_prefix !== 'string' || !API_PREFIX.test(web.api_prefix) || web.api_prefix.split('/').some(p => p === '..' || p === '.'))
    throw bad('web.api_prefix', 'must be a plain path such as /api (a leading slash, no trailing one)')
  out.api_prefix = web.api_prefix
  if (typeof web.clock !== 'string' || !CLOCK.test(web.clock) || Number.isNaN(Date.parse(web.clock)))
    throw bad('web.clock', 'must be ISO 8601 with its offset, e.g. 2030-01-15T09:00:00-05:00')
  out.clock = web.clock
  out.clock_ms = Date.parse(web.clock)
  try {
    if (typeof web.timezone !== 'string' || !web.timezone) throw new Error()
    new Intl.DateTimeFormat('en-US', { timeZone: web.timezone })
  } catch {
    throw bad('web.timezone', 'must be an IANA time zone such as America/New_York')
  }
  out.timezone = web.timezone
  const hosts = web.allow_hosts ?? []
  if (!Array.isArray(hosts) || hosts.length > 20) throw bad('web.allow_hosts', 'must be a list of host names')
  for (const h of hosts) {
    if (typeof h !== 'string' || !HOST.test(h) || /^\d+(\.\d+)*$/.test(h) || h === 'localhost' || h.endsWith('.localhost'))
      throw bad('web.allow_hosts', `"${h}" is not a plain outside host name (no scheme, port, wildcard, address or loopback)`)
  }
  out.allow_hosts = [...hosts]
  const ignore = web.ignore_query ?? []
  if (!Array.isArray(ignore) || ignore.some(q => typeof q !== 'string' || !QUERY_NAME.test(q))) throw bad('web.ignore_query', 'must be a list of query parameter names')
  out.ignore_query = [...ignore]
  return out
}

function checkLaunch(launch, where) {
  keysOnly(launch, ['arguments', 'environment'], where)
  const args = launch.arguments ?? []
  if (!Array.isArray(args) || args.length > 40 || args.some(a => typeof a !== 'string' || !LAUNCH_ARG.test(a)))
    throw bad(`${where}.arguments`, 'must be a list of plain arguments (letters, digits, . _ : = + -)')
  const envIn = launch.environment ?? {}
  if (!isObject(envIn)) throw bad(`${where}.environment`, 'must be an object')
  const environment = {}
  for (const [name, value] of Object.entries(envIn)) {
    const at = `${where}.environment.${name}`
    if (!ENV_NAME.test(name)) throw bad(at, 'is not an upper-case setting name')
    if (typeof value === 'string') {
      if (name.endsWith('_SCRIPT')) throw bad(at, 'is a _SCRIPT setting: it may only come from a fixture file, not a value')
      if (!ENV_VALUE.test(value)) throw bad(at, 'holds characters a plain value may not')
      environment[name] = value
    } else if (isObject(value)) {
      keysOnly(value, ['fixture_body', 'encoding'], at)
      if (typeof value.fixture_body !== 'string' || !FIXTURE_FILE.test(value.fixture_body) || value.fixture_body.includes('..'))
        throw bad(`${at}.fixture_body`, 'must be a .json file name inside the fixtures folder (no folder, no ..)')
      if (!ENCODINGS.has(value.encoding)) throw bad(`${at}.encoding`, 'must be base64 or json')
      environment[name] = { fixture_body: value.fixture_body, encoding: value.encoding }
    } else throw bad(at, 'must be a plain value or { fixture_body, encoding }')
  }
  return { arguments: [...args], environment }
}

function checkIphone(ip) {
  const where = 'iphone'
  keysOnly(ip, ['workflow', 'artifact_pattern', 'job', 'scheme', 'project', 'device_type', 'runtime', 'fixtures_dir', 'launch'], where)
  for (const k of ['workflow', 'artifact_pattern', 'job', 'scheme', 'project', 'device_type', 'runtime', 'launch'])
    if (ip[k] === undefined) throw bad(`iphone.${k}`, 'is required')
  if (typeof ip.workflow !== 'string' || !WORKFLOW.test(ip.workflow) || ip.workflow.includes('..'))
    throw bad('iphone.workflow', 'must be a workflow file such as .github/workflows/ios.yml')
  if (typeof ip.artifact_pattern !== 'string' || !ARTIFACT.test(ip.artifact_pattern)) throw bad('iphone.artifact_pattern', 'must be a plain name pattern (letters, digits, . _ - *)')
  if (typeof ip.job !== 'string' || !JOB.test(ip.job)) throw bad('iphone.job', 'must be the CI job\'s name (letters, digits, spaces, . _ ( ) / -)')
  if (typeof ip.scheme !== 'string' || !PLAIN.test(ip.scheme)) throw bad('iphone.scheme', 'must be a plain name')
  relativePath(ip.project, 'iphone.project')
  if (!/\.(?:xcodeproj|xcworkspace)$/.test(ip.project)) throw bad('iphone.project', 'must name an .xcodeproj or .xcworkspace')
  if (typeof ip.device_type !== 'string' || !PLAIN.test(ip.device_type)) throw bad('iphone.device_type', 'must be a plain name such as iPhone 17 Pro')
  if (typeof ip.runtime !== 'string' || !RUNTIME.test(ip.runtime)) throw bad('iphone.runtime', 'must be a runtime such as iOS 26.5')
  const out = {
    workflow: ip.workflow,
    artifact_pattern: ip.artifact_pattern,
    job: ip.job,
    scheme: ip.scheme,
    project: ip.project,
    device_type: ip.device_type,
    runtime: ip.runtime,
    fixtures_dir: ip.fixtures_dir === undefined ? null : relativePath(ip.fixtures_dir, 'iphone.fixtures_dir'),
    launch: checkLaunch(ip.launch, 'iphone.launch'),
  }
  if (fixtureBodySettings(out).length && !out.fixtures_dir) throw bad('iphone.fixtures_dir', 'is required when a launch setting is a fixture body')
  return out
}

// Checks a raw pictures block and returns it normalized and frozen: { web?, iphone? }.
export function checkPicturesBlock(raw) {
  keysOnly(raw, ['web', 'iphone'], 'the block')
  const out = {}
  if (raw.web !== undefined) out.web = checkWeb(raw.web)
  if (raw.iphone !== undefined) out.iphone = checkIphone(raw.iphone)
  return deepFreeze(out)
}

// The names of the iPhone launch settings the tool builds from fixture bodies, sorted.
export function fixtureBodySettings(iphone) {
  return Object.entries(iphone?.launch?.environment ?? {}).filter(([, v]) => isObject(v)).map(([k]) => k).sort()
}

const git = (repoDir, args) => gitRun(repoDir, args)

// The default branch as origin knows it locally: origin/HEAD, else origin/main, else
// origin/master. Nothing is fetched. Returns { name, ref, fullRef }: name is the branch's
// name for GitHub's API, ref (origin/<name>) is for messages only, and fullRef
// (refs/remotes/<ref>) is the one to hand git, since git resolves a short name as a tag, then
// a local branch, before the remote branch.
export function defaultBranch(repoDir) {
  const head = git(repoDir, ['symbolic-ref', '--quiet', 'refs/remotes/origin/HEAD'])
  const candidates = []
  if (head.status === 0) candidates.push(head.stdout.trim().replace(/^refs\/remotes\//, ''))
  candidates.push('origin/main', 'origin/master')
  for (const ref of candidates) {
    if (!/^origin\/[A-Za-z0-9._/-]+$/.test(ref)) continue
    const fullRef = `refs/remotes/${ref}`
    // show-ref --verify takes the exact ref only. When that ref is missing, rev-parse falls
    // back to git's search order, and a tag or local branch NAMED refs/remotes/origin/main
    // would stand in for the branch.
    if (git(repoDir, ['show-ref', '--verify', '--quiet', fullRef]).status !== 0) continue
    if (git(repoDir, ['rev-parse', '--verify', '--quiet', `${fullRef}^{commit}`]).status === 0)
      return { name: ref.slice('origin/'.length), ref, fullRef }
  }
  throw refuse('no_default_branch', `${repoDir}: no origin default branch found (origin/HEAD, origin/main, origin/master); fetch origin first`)
}

function parseJson(text, where) {
  try {
    return JSON.parse(text)
  } catch {
    throw refuse('bad_config', `${where} is not valid JSON`)
  }
}

// Reads and checks the repo's pictures block. From the default branch's .linear-project.json,
// or from `configFile` when given (a .linear-project.json shape, or a bare block). Returns
// { pictures, source }, where source is { from: 'default_branch', ref } or { from: 'file', path }.
export function readPicturesConfig({ repoDir, configFile } = {}) {
  if (configFile) {
    const file = path.resolve(repoDir ?? process.cwd(), configFile)
    const tree = inWorkTree(file)
    if (tree)
      throw refuse('config_in_repo', `--config ${file} is inside the git work tree ${tree}; a change may not widen its own rules: write the block to a scratch file under $TMPDIR`)
    let text
    try {
      text = fs.readFileSync(file, 'utf8')
    } catch {
      throw refuse('cannot_open', `--config ${file}: cannot read the file`)
    }
    const json = parseJson(text, `--config ${file}`)
    const raw = isObject(json) && 'pictures' in json ? json.pictures : json
    if (!isObject(raw)) throw refuse('cannot_open', `--config ${file}: no pictures block`)
    return { pictures: checkPicturesBlock(raw), source: { from: 'file', path: file } }
  }
  const { ref, fullRef } = defaultBranch(repoDir)
  const shown = git(repoDir, ['show', `${fullRef}:${PROJECT_FILE}`])
  if (shown.status !== 0) throw refuse('cannot_open', `${ref} has no ${PROJECT_FILE}, so this repo has no pictures block`)
  const json = parseJson(shown.stdout, `${ref}:${PROJECT_FILE}`)
  if (!isObject(json) || json.pictures === undefined) throw refuse('cannot_open', `${ref}:${PROJECT_FILE} has no pictures block`)
  return { pictures: checkPicturesBlock(json.pictures), source: { from: 'default_branch', ref } }
}

// The web part of a read config, or cannot_open.
export function webSettings(config) {
  const web = config?.pictures?.web
  if (!web) throw refuse('cannot_open', 'the pictures block has no web part: this repo cannot be opened for web pictures')
  return web
}

// The iphone part of a read config, or cannot_open.
export function iphoneSettings(config) {
  const iphone = config?.pictures?.iphone
  if (!iphone) throw refuse('cannot_open', 'the pictures block has no iphone part: this repo cannot be opened for iPhone pictures')
  return iphone
}
