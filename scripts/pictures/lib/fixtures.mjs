// Picture tools: answering a page's API requests from a repo's contract fixtures (Picture
// taking plan, "Web capture" step 6). A fixture is a JSON file
// { request: "METHOD /path?query [request body]", status, body }. The request line may carry
// the body a write sends after the path; picking ignores it. Files that are not fixtures (no
// request line, not JSON, not a regular file) are passed over.
//
// Picking, for one request:
//   1. Drop the query parameters the block lists in ignore_query, from the request and from
//      each fixture.
//   2. The method and the path must match.
//   3. A fixture whose query is exactly the request's (in any order) wins. Otherwise only a
//      fixture with the same set of parameter names is used: never one of another shape.
//   4. A 2xx fixture comes before an error one; the plainest file name (shortest, then A to Z)
//      breaks a tie.
// makeAnswerer tries each commit's fixtures in turn, so a request the before commit has no
// fixture for is answered from the after commit's, and says which commit answered it, keyed
// by the whole request (query included, ignore_query dropped).
//
//   readFixtures(dir) -> [{ file, request, method, pathname, params, status, body }]
//   pickFixture(fixtures, { method, url }, { ignoreQuery }) -> fixture | null
//   requestKey(method, url, ignoreQuery?) -> "GET /path?query"
//   routeOf(key) -> "GET /path"
//   makeAnswerer({ sides: [{ commit, fixtures }], ignoreQuery })(method, url) -> { fixture, commit, key }
//   readFixtureBody(dir, file) -> the body of one fixture file, by plain file name
//
// Error codes: fixture_missing, fixture_case_clash, bad_fixture.

import fs from 'node:fs'
import path from 'node:path'

const refuse = (code, message) => Object.assign(new Error(message), { code })
const FILE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,199}\.json$/
const BASE = 'http://fixture.invalid'

function parseRequest(line) {
  if (typeof line !== 'string') return null
  const m = /^([A-Z]{3,10}) (\/\S*)(?:\s+[\s\S]*)?$/.exec(line.trim())
  if (!m) return null
  const url = new URL(m[2], BASE)
  return { method: m[1], pathname: url.pathname, params: [...url.searchParams] }
}

function readJsonFile(full) {
  let st
  try {
    st = fs.lstatSync(full)
  } catch {
    return undefined
  }
  if (!st.isFile()) return null
  try {
    return JSON.parse(fs.readFileSync(full, 'utf8'))
  } catch {
    return null
  }
}

// Reads every fixture in a folder (not its subfolders), sorted by file name. A missing
// folder has none. Two file names that differ only by letter case are refused: a Mac's disk
// holds only one of them.
export function readFixtures(dir) {
  let names
  try {
    names = fs.readdirSync(dir)
  } catch (e) {
    if (e.code === 'ENOENT' || e.code === 'ENOTDIR') return []
    throw e
  }
  const seen = new Map()
  for (const n of names) {
    const low = n.toLowerCase()
    if (seen.has(low)) throw refuse('fixture_case_clash', `fixture_case_clash: ${seen.get(low)} and ${n} differ only by letter case`)
    seen.set(low, n)
  }
  const out = []
  for (const file of names.filter(n => n.endsWith('.json')).sort()) {
    const json = readJsonFile(path.join(dir, file))
    const req = json && typeof json === 'object' ? parseRequest(json.request) : null
    if (!req) continue
    const status = Number.isInteger(json.status) && json.status >= 100 && json.status <= 599 ? json.status : 200
    out.push({ file, request: json.request, ...req, status, body: json.body })
  }
  return out
}

// The body of one fixture file, read by plain file name from the folder. For the tools that
// build a stub setting from a fixture's body.
export function readFixtureBody(dir, file) {
  if (typeof file !== 'string' || !FILE.test(file) || file.includes('..'))
    throw refuse('bad_fixture', `bad_fixture: "${file}" is not a plain .json file name`)
  const full = path.join(dir, file)
  const json = readJsonFile(full)
  if (json === undefined) throw refuse('fixture_missing', `fixture_missing: ${file} is not in the fixtures folder`)
  if (!json || typeof json !== 'object' || !parseRequest(json.request) || !('body' in json))
    throw refuse('bad_fixture', `bad_fixture: ${file} is not a fixture (a regular JSON file with request and body)`)
  return json.body
}

const drop = (params, ignore) => params.filter(([k]) => !ignore.includes(k))
const sortedPairs = params => params.map(([k, v]) => `${k}=${v}`).sort()
const sortedNames = params => params.map(([k]) => k).sort()
const same = (a, b) => a.length === b.length && a.every((x, i) => x === b[i])
const ok2xx = f => f.status >= 200 && f.status < 300
const plainest = (a, b) => (ok2xx(b) - ok2xx(a)) || a.file.length - b.file.length || (a.file < b.file ? -1 : a.file > b.file ? 1 : 0)

// "METHOD /path?query" for a request, with the ignore_query parameters dropped.
export function requestKey(method, url, ignoreQuery = []) {
  const u = new URL(url, BASE)
  const kept = new URLSearchParams(drop([...u.searchParams], ignoreQuery))
  const q = kept.toString()
  return `${method} ${u.pathname}${q ? `?${q}` : ''}`
}

// "METHOD /path" of a request key.
export const routeOf = key => key.replace(/\?.*$/, '')

export function pickFixture(fixtures, { method, url }, { ignoreQuery = [] } = {}) {
  const u = new URL(url, BASE)
  const params = drop([...u.searchParams], ignoreQuery)
  const route = fixtures.filter(f => f.method === method && f.pathname === u.pathname)
  const pairs = sortedPairs(params)
  const names = sortedNames(params)
  const exact = route.filter(f => same(sortedPairs(drop(f.params, ignoreQuery)), pairs))
  const pool = exact.length ? exact : route.filter(f => same(sortedNames(drop(f.params, ignoreQuery)), names))
  return pool.length ? [...pool].sort(plainest)[0] : null
}

export function makeAnswerer({ sides, ignoreQuery = [] }) {
  return (method, url) => {
    for (const side of sides) {
      const fixture = pickFixture(side.fixtures, { method, url }, { ignoreQuery })
      if (fixture) return { fixture, commit: side.commit, key: requestKey(method, url, ignoreQuery) }
    }
    throw refuse('fixture_missing', `fixture_missing: ${requestKey(method, url)}`)
  }
}
