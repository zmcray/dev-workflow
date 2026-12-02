// Picture files: the record of where each picture came from (Picture taking plan, D10).
// A capture tool hands its pictures to recordPictures. It cleans each one (png.mjs), saves it
// in the issue's scratch folder (scratch.mjs), and writes the folder's manifest and run marker
// together. The attach reads them back with readRun, which refuses a folder with no marker, a
// file whose hash is not the one the manifest holds, and a file the cleaner did not write.
//
// One write commits a run: the marker, renamed into place last, names the manifest by its
// hash, and pictures and manifests are named by their content. A capture cut off at any point
// leaves the folder as it was before or as it is after, never half of each. A lock keeps two
// captures from writing one folder at once.
//
// A library, not a command: nothing here cleans or labels a file on its own.
//
// Error codes: bad_field, bad_name, source_refused, name_taken, busy, no_marker,
// manifest_mismatch, hash_mismatch, not_clean; and those of png.mjs and scratch.mjs.

import crypto from 'node:crypto'
import fs from 'node:fs'
import path from 'node:path'
import { cleanPng, isCleanPng, sha256 } from './png.mjs'
import { checkOutputDir, openOutputDir } from './scratch.mjs'

// Practice data only: the repo's contract fixtures (web), CI's screenshot sets and the
// tool's own simulator (iPhone).
export const SOURCES = Object.freeze(['fixtures', 'ci_screenshots', 'simulator'])
const WEB_SOURCES = new Set(['fixtures'])
export const MARKER = 'run-marker.json'
const MARKER_KIND = 'pictures-run'
const LOCK = '.lock'
const LOCK_WAIT_MS = 10_000
const LOCK_STALE_MS = 60_000

const FIELDS = new Set(['name', 'png', 'source', 'commit', 'clock', 'width', 'device', 'details'])
const PICTURE_NAME = /^[A-Za-z0-9][A-Za-z0-9._-]{0,199}$/
const TOOL = /^[a-z][a-z0-9-]{0,39}$/
const COMMIT = /^(?:[0-9a-f]{40}|[0-9a-f]{64})$/
const CLOCK = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.\d{1,3})?)?(?:Z|[+-](\d{2}):(\d{2}))$/
const DEVICE = /^[A-Za-z0-9][A-Za-z0-9 ._,()-]{0,79}$/
const SHA256 = /^[0-9a-f]{64}$/
const MANIFEST_FILE = /^manifest\.[0-9a-f]{16}\.json$/
const MAX_WIDTH = 4000
const MAX_DETAILS = 4096

const refuse = (code, message) => Object.assign(new Error(message), { code })
const pictureFile = (name, hash) => `${name}.${hash.slice(0, 16)}.png`
const key = name => name.toLowerCase()

// A real moment: month 1 to 12, a day that month has, hours to 23, an offset to 14 hours.
function validClock(clock) {
  const m = typeof clock === 'string' && CLOCK.exec(clock)
  if (!m) return false
  // Seconds and the offset may be left out (Z): a part left out counts as 0.
  const [y, mo, d, h, mi, s, oh, om] = m.slice(1).map(v => (v === undefined ? 0 : Number(v)))
  const days = new Date(Date.UTC(y, mo, 0)).getUTCDate()
  return mo >= 1 && mo <= 12 && d >= 1 && d <= days && h <= 23 && mi <= 59 && s <= 59 && oh <= 14 && om <= 59
}

// The facts every manifest entry carries, checked the same way going in and coming out.
function checkFacts(p, at) {
  if (typeof p.name !== 'string' || !PICTURE_NAME.test(p.name))
    throw refuse('bad_name', `${at}: name "${p.name}" is not a plain file name (letters, digits, dot, dash, underscore; 200 at most)`)
  if (!SOURCES.includes(p.source))
    throw refuse('source_refused', `${at}: source "${p.source}" is not practice data; allowed: ${SOURCES.join(', ')}`)
  if (typeof p.commit !== 'string' || !COMMIT.test(p.commit)) throw refuse('bad_field', `${at}: commit must be a full lower-case commit hash`)
  if (!validClock(p.clock))
    throw refuse('bad_field', `${at}: clock must be the pinned time as ISO 8601 with its offset, e.g. 2026-07-22T10:18:00-04:00`)
  if (WEB_SOURCES.has(p.source)) {
    if (p.device !== undefined) throw refuse('bad_field', `${at}: a web picture records its width, not a device`)
    if (!Number.isInteger(p.width) || p.width < 1 || p.width > MAX_WIDTH)
      throw refuse('bad_field', `${at}: width must be a whole number of CSS pixels, 1 to ${MAX_WIDTH}`)
  } else {
    if (p.width !== undefined) throw refuse('bad_field', `${at}: an iPhone picture records its device, not a width`)
    if (typeof p.device !== 'string' || !DEVICE.test(p.device))
      throw refuse('bad_field', `${at}: device must be a plain name such as "iPhone 17 Pro, iOS 26.5"`)
  }
}

// Checks one picture as a capture tool hands it over and returns its manifest facts.
function checkPicture(p, n) {
  const at = `picture ${n}`
  if (!p || typeof p !== 'object' || Array.isArray(p)) throw refuse('bad_field', `${at}: not an object`)
  for (const field of Object.keys(p))
    if (!FIELDS.has(field))
      throw refuse('bad_field', `${at}: unknown field "${field}" (practice_data, the hashes and the sizes are set here, never by a caller)`)
  checkFacts(p, at)
  let details
  if (p.details !== undefined) {
    let json
    try {
      json = Object.getPrototypeOf(p.details) === Object.prototype ? JSON.stringify(p.details) : undefined
    } catch {
      json = undefined
    }
    if (json === undefined || json.length > MAX_DETAILS)
      throw refuse('bad_field', `${at}: details must be a plain object of at most ${MAX_DETAILS} characters as JSON`)
    details = JSON.parse(json)
  }
  const where = WEB_SOURCES.has(p.source) ? { width: p.width } : { device: p.device }
  return { name: p.name, source: p.source, commit: p.commit, clock: p.clock, ...where, details }
}

const SLEEP = new Int32Array(new SharedArrayBuffer(4))

function lockIsStale(lock) {
  let st
  let pid
  try {
    st = fs.lstatSync(lock)
    pid = Number.parseInt(fs.readFileSync(lock, 'utf8'), 10)
  } catch {
    return false
  }
  if (Date.now() - st.mtimeMs > LOCK_STALE_MS) return true
  if (!Number.isInteger(pid) || pid <= 0) return false
  try {
    process.kill(pid, 0)
    return false
  } catch (e) {
    return e.code === 'ESRCH'
  }
}

// Runs fn while holding the folder's lock. A lock left by a capture that died is taken over.
function withLock(dir, fn) {
  const lock = path.join(dir, LOCK)
  const deadline = Date.now() + LOCK_WAIT_MS
  for (;;) {
    try {
      fs.writeFileSync(lock, `${process.pid}\n`, { flag: 'wx', mode: 0o600 })
      break
    } catch (e) {
      if (e.code !== 'EEXIST') throw e
    }
    if (lockIsStale(lock)) {
      fs.rmSync(lock, { force: true })
      continue
    }
    if (Date.now() > deadline) throw refuse('busy', `${dir}: another capture is writing this folder`)
    Atomics.wait(SLEEP, 0, 0, 20)
  }
  try {
    return fn()
  } finally {
    fs.rmSync(lock, { force: true })
  }
}

// Writes beside the target, then renames over it: a reader sees the old file or the new one.
function writeAtomic(file, data) {
  const tmp = path.join(path.dirname(file), `.${path.basename(file)}.${process.pid}.${crypto.randomBytes(6).toString('hex')}.tmp`)
  fs.writeFileSync(tmp, data, { mode: 0o600, flag: 'wx' })
  try {
    fs.renameSync(tmp, file)
  } catch (e) {
    fs.rmSync(tmp, { force: true })
    throw e
  }
}

// A regular file's bytes, or null when it is missing or is anything else (a symlink, a folder).
function readRegular(file) {
  let st
  try {
    st = fs.lstatSync(file)
  } catch (e) {
    if (e.code === 'ENOENT') return null
    throw e
  }
  return st.isFile() ? fs.readFileSync(file) : null
}

const jsonBytes = value => Buffer.from(`${JSON.stringify(value, null, 2)}\n`)

function readCommitted(real) {
  const noMarker = why => refuse('no_marker', `${real}: ${why}; only pictures a capture tool took can be attached`)
  const markerBytes = readRegular(path.join(real, MARKER))
  if (!markerBytes) throw noMarker('no run marker')
  let marker
  try {
    marker = JSON.parse(markerBytes)
  } catch {
    throw noMarker('the run marker is not readable')
  }
  if (marker?.kind !== MARKER_KIND || marker.version !== 1 || !MANIFEST_FILE.test(marker.manifest) || !SHA256.test(marker.manifest_sha256))
    throw noMarker('the run marker is not one this library wrote')

  const mismatch = why => refuse('manifest_mismatch', `${real}: ${why}`)
  const manifestBytes = readRegular(path.join(real, marker.manifest))
  if (!manifestBytes || sha256(manifestBytes) !== marker.manifest_sha256)
    throw mismatch('the manifest is not the one the run marker was written with')
  let manifest
  try {
    manifest = JSON.parse(manifestBytes)
  } catch {
    throw mismatch('the manifest is not readable')
  }
  if (manifest?.version !== 1 || manifest.practice_data !== true || !Array.isArray(manifest.pictures))
    throw mismatch('the manifest does not record practice data')
  const names = new Set()
  for (const e of manifest.pictures) {
    try {
      if (!e || typeof e !== 'object') throw refuse('bad_field', 'not an object')
      checkFacts(e, `entry "${e.name}"`)
    } catch (err) {
      throw mismatch(`the manifest breaks the rules: ${err.message}`)
    }
    if (e.practice_data !== true || !TOOL.test(e.tool) || !SHA256.test(e.sha256) || !SHA256.test(e.pixels_sha256) ||
        e.file !== pictureFile(e.name, e.sha256) || names.has(key(e.name)))
      throw mismatch(`the manifest breaks the rules: entry "${e.name}"`)
    names.add(key(e.name))
  }

  for (const e of manifest.pictures) {
    const bytes = readRegular(path.join(real, e.file))
    if (!bytes) throw refuse('hash_mismatch', `${real}: ${e.file} is missing`)
    if (sha256(bytes) !== e.sha256) throw refuse('hash_mismatch', `${real}: ${e.file} is not the file the manifest recorded`)
    if (!isCleanPng(bytes)) throw refuse('not_clean', `${real}: ${e.file} did not come out of the cleaner`)
  }
  return { marker, manifestFile: marker.manifest, pictures: manifest.pictures }
}

// Cleans and saves a capture tool's pictures in its scratch folder, then writes the folder's
// manifest and run marker together. Every picture is checked and cleaned before anything is
// written, so a refusal writes nothing. A picture whose name (in any letter case) the same tool
// already recorded from the same source replaces it (a retake); another tool's name is refused.
// A folder with no run marker starts a new run. Returns the folder's real path and its pictures.
//
//   recordPictures({ dir, tool, pictures: [{ name, png, source, commit, clock, width | device, details? }] })
export function recordPictures({ dir, tool, pictures } = {}) {
  if (typeof tool !== 'string' || !TOOL.test(tool)) throw refuse('bad_field', `tool "${tool}" is not a capture tool's name`)
  if (!Array.isArray(pictures) || !pictures.length) throw refuse('bad_field', 'pictures: give at least one')
  const seen = new Set()
  const ready = pictures.map((p, i) => {
    const { details, ...facts } = checkPicture(p, i + 1)
    if (seen.has(key(facts.name))) throw refuse('bad_field', `picture ${i + 1}: name "${facts.name}" is given twice`)
    seen.add(key(facts.name))
    const clean = cleanPng(p.png)
    const entry = {
      name: facts.name,
      file: pictureFile(facts.name, clean.sha256),
      ...facts,
      tool,
      sha256: clean.sha256,
      pixels_sha256: clean.pixelsSha256,
      bytes: clean.png.length,
      image_width: clean.width,
      image_height: clean.height,
      practice_data: true,
      ...(details ? { details } : {}),
    }
    return { entry, png: clean.png }
  })

  const real = openOutputDir(dir)
  return withLock(real, () => {
    const before = readRegular(path.join(real, MARKER)) ? readCommitted(real).pictures : []
    for (const old of before) {
      if (!seen.has(key(old.name)) || (old.tool === tool && old.source === ready.find(r => key(r.entry.name) === key(old.name)).entry.source))
        continue
      throw refuse('name_taken', `${real}: "${old.name}" was recorded by ${old.tool} from ${old.source}; give this picture another name`)
    }
    for (const { entry, png } of ready) writeAtomic(path.join(real, entry.file), png)
    const all = [...before.filter(e => !seen.has(key(e.name))), ...ready.map(r => r.entry)]
    const manifest = jsonBytes({ version: 1, practice_data: true, pictures: all })
    const manifestFile = `manifest.${sha256(manifest).slice(0, 16)}.json`
    writeAtomic(path.join(real, manifestFile), manifest)
    // The commit: until this rename lands, the folder's run is the one before.
    writeAtomic(path.join(real, MARKER), jsonBytes({
      version: 1,
      kind: MARKER_KIND,
      tool,
      written_at: new Date().toISOString(),
      manifest: manifestFile,
      manifest_sha256: sha256(manifest),
    }))
    // Then clear what the run no longer names: replaced pictures, the old manifest, leftovers.
    const keep = new Set([MARKER, LOCK, manifestFile, ...all.map(e => e.file)])
    for (const name of fs.readdirSync(real)) {
      const file = path.join(real, name)
      if (!keep.has(name) && !fs.lstatSync(file).isDirectory()) fs.rmSync(file, { force: true })
    }
    return { dir: real, pictures: all.map(e => ({ ...e, path: path.join(real, e.file) })) }
  })
}

// Reads a scratch folder's run back for the attach. Refuses a folder with no run marker
// (no_marker), a manifest that is not the one the marker was written with or that breaks
// the rules (manifest_mismatch), a listed file that is missing or whose hash differs
// (hash_mismatch), and a file the cleaner did not write (not_clean). Files the manifest does
// not list are not part of the run.
export function readRun(dir) {
  const real = checkOutputDir(dir)
  if (!fs.existsSync(real)) throw refuse('no_marker', `${real}: no such folder; only pictures a capture tool took can be attached`)
  return withLock(real, () => {
    const { marker, pictures } = readCommitted(real)
    return {
      dir: real,
      tool: marker.tool,
      written_at: marker.written_at,
      pictures: pictures.map(e => ({ ...e, path: path.join(real, e.file) })),
    }
  })
}
