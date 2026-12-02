// Picture tools: answering a page's API requests from a repo's contract fixtures (Picture
// taking plan, "Web capture" step 6). A fixture is a JSON file { request: "METHOD /path?query",
// status, body }. Files that are not one (no request line, not JSON) are passed over.
//
// Picking, for one request:
//   1. Drop the query parameters the block lists in ignore_query, from the request and from
//      each fixture.
//   2. The method and the path must match.
//   3. A fixture whose query is exactly the request's (in any order) wins. Otherwise only a
//      fixture with the same set of parameter names is used: never one of another shape.
//   4. A 2xx fixture comes before an error one; the plainest file name (shortest, then A to Z)
//      breaks a tie.
// makeAnswerer tries each commit's fixtures in turn, so a route the before commit has no
// fixture for is answered from the after commit's, and says which commit answered.
//
// Error codes: fixture_missing.

import fs from 'node:fs'
import path from 'node:path'

const refuse = (code, message) => Object.assign(new Error(message), { code })
const METHOD = /^[A-Z]{3,10}$/

function parseRequest(line) {
  if (typeof line !== 'string') return null
  const m = /^([A-Z]+) (\/\S*)$/.exec(line.trim())
  if (!m || !METHOD.test(m[1])) return null
  const url = new URL(m[2], 'http://fixture.invalid')
  return { method: m[1], pathname: url.pathname, params: [...url.searchParams] }
}

// Reads every fixture in a folder (not its subfolders), sorted by file name. A missing
// folder has none. Each: { file, request, method, pathname, params, status, body }.
export function readFixtures(dir) {
  let names
  try {
    names = fs.readdirSync(dir)
  } catch (e) {
    if (e.code === 'ENOENT' || e.code === 'ENOTDIR') return []
    throw e
  }
  const out = []
  for (const file of names.filter(n => n.endsWith('.json')).sort()) {
    const full = path.join(dir, file)
    if (!fs.lstatSync(full).isFile()) continue
    let json
    try {
      json = JSON.parse(fs.readFileSync(full, 'utf8'))
    } catch {
      continue
    }
    const req = json && typeof json === 'object' ? parseRequest(json.request) : null
    if (!req) continue
    const status = Number.isInteger(json.status) && json.status >= 100 && json.status <= 599 ? json.status : 200
    out.push({ file, request: json.request, ...req, status, body: json.body })
  }
  return out
}

const drop = (params, ignore) => params.filter(([k]) => !ignore.includes(k))
const sortedPairs = params => params.map(([k, v]) => `${k}=${v}`).sort()
const sortedNames = params => params.map(([k]) => k).sort()
const same = (a, b) => a.length === b.length && a.every((x, i) => x === b[i])
const ok2xx = f => f.status >= 200 && f.status < 300
const plainest = (a, b) => (ok2xx(b) - ok2xx(a)) || a.file.length - b.file.length || (a.file < b.file ? -1 : a.file > b.file ? 1 : 0)

// "METHOD /path?query" for a request, as messages and the manifest name it.
export function requestKey(method, url) {
  const u = new URL(url, 'http://fixture.invalid')
  return `${method} ${u.pathname}${u.search}`
}

// The fixture that answers one request, or null.
export function pickFixture(fixtures, { method, url }, { ignoreQuery = [] } = {}) {
  const u = new URL(url, 'http://fixture.invalid')
  const params = drop([...u.searchParams], ignoreQuery)
  const route = fixtures.filter(f => f.method === method && f.pathname === u.pathname)
  const pairs = sortedPairs(params)
  const names = sortedNames(params)
  const exact = route.filter(f => same(sortedPairs(drop(f.params, ignoreQuery)), pairs))
  const pool = exact.length ? exact : route.filter(f => same(sortedNames(drop(f.params, ignoreQuery)), names))
  return pool.length ? [...pool].sort(plainest)[0] : null
}

// Answers requests from several commits' fixtures, tried in order.
//   makeAnswerer({ sides: [{ commit, fixtures }, ...], ignoreQuery })(method, url)
//     -> { fixture, commit, key }, or throws fixture_missing naming the request.
export function makeAnswerer({ sides, ignoreQuery = [] }) {
  return (method, url) => {
    for (const side of sides) {
      const fixture = pickFixture(side.fixtures, { method, url }, { ignoreQuery })
      if (fixture) return { fixture, commit: side.commit, key: `${method} ${new URL(url, 'http://fixture.invalid').pathname}` }
    }
    throw refuse('fixture_missing', `fixture_missing: ${requestKey(method, url)}`)
  }
}
