// Picture files: the scratch folder, the only place a picture sits on the Mac (Picture taking
// plan, D11). The fixed path is $TMPDIR/pictures/<repo>/<issue>/, so the session that merges
// finds what the builder took. Every level is readable by its owner only, and the root holds
// a marker file, so nothing here touches a `pictures` folder this library did not make.
//
// A folder is refused when its real path (every symlink followed) is inside a git work tree,
// under Drive, cloud storage, iCloud Drive or ~/Documents/Work, or is anything but the fixed
// path; and when the way to it passes through a symlink below $TMPDIR. A folder untouched for
// over 24 hours is swept the next time a capture opens one.
//
// Each issue folder has a lock, so one capture writes it at a time and the sweep never takes
// a folder from under a capture.
//
// Error codes: bad_name, outside_scratch, in_git, in_synced_folder, symlink, not_a_folder,
// not_owned, not_private, not_scratch, busy.

import crypto from 'node:crypto'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

export const MAX_AGE_MS = 24 * 60 * 60 * 1000
const NAME = /^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$/
const ROOT_MARKER = '.pictures-scratch'
// Under each home folder. The match ignores case: a Mac's disk usually does too.
const SYNCED = [
  ['McRayDrive', 'Drive'],
  [path.join('Library', 'CloudStorage'), 'cloud storage'],
  [path.join('Library', 'Mobile Documents'), 'iCloud Drive'],
  [path.join('Documents', 'Work'), 'the Work folder'],
]
// macOS reaches /Users and the rest of the data volume under this prefix too, and realpath
// does not fold it away.
const DATA_VOLUME = /^\/system\/volumes\/data(?=\/)/

const refuse = (code, message) => Object.assign(new Error(message), { code })
const missing = e => e.code === 'ENOENT' || e.code === 'ENOTDIR'

function lstatOrNull(p) {
  try {
    return fs.lstatSync(p)
  } catch (e) {
    if (missing(e)) return null
    throw e
  }
}

function list(dir) {
  try {
    return fs.readdirSync(dir)
  } catch (e) {
    if (missing(e)) return []
    throw e
  }
}

function realOrNull(p) {
  try {
    return fs.realpathSync.native(p)
  } catch (e) {
    if (missing(e)) return null
    if (e.code === 'ELOOP') throw refuse('symlink', `${p} is a symlink loop`)
    throw e
  }
}

// The real path of `p`, even when its last parts do not exist yet: the deepest part that
// exists is resolved, a dangling symlink is followed to where it points, and the rest is
// joined on.
function resolveReal(p) {
  let cur = path.resolve(p)
  const rest = []
  for (let hops = 0; ;) {
    const real = realOrNull(cur)
    if (real) return path.join(real, ...rest)
    if (lstatOrNull(cur)?.isSymbolicLink()) {
      if (++hops > 40) throw refuse('symlink', `${p} goes through too many symlinks`)
      cur = path.resolve(path.dirname(cur), fs.readlinkSync(cur))
      continue
    }
    rest.unshift(path.basename(cur))
    cur = path.dirname(cur)
  }
}

const inside = (child, parent) => child === parent || child.startsWith(parent.endsWith(path.sep) ? parent : parent + path.sep)
// A path in the form the synced-folder check compares: lower case, data-volume prefix dropped.
const plain = p => p.toLowerCase().replace(DATA_VOLUME, '')

function syncedRoots() {
  const homes = new Set([os.homedir()])
  try {
    homes.add(os.userInfo().homedir)
  } catch {
    // No account entry (some containers): $HOME alone.
  }
  const roots = []
  for (const home of homes) {
    for (const [rel, label] of SYNCED) {
      for (const base of [home, realOrNull(home)]) {
        if (!base) continue
        const literal = path.join(base, rel)
        roots.push({ root: plain(literal), label })
        const real = realOrNull(literal)
        if (real) roots.push({ root: plain(real), label })
      }
    }
  }
  return roots
}

// Refuses a real path inside a git work tree or a synced folder.
function checkPlace(real, shown) {
  for (let dir = real; ; dir = path.dirname(dir)) {
    if (lstatOrNull(path.join(dir, '.git')))
      throw refuse('in_git', `${shown} is inside a git work tree (${dir}): pictures never go in git`)
    if (path.dirname(dir) === dir) break
  }
  const low = plain(real)
  for (const { root, label } of syncedRoots())
    if (inside(low, root)) throw refuse('in_synced_folder', `${shown} is under ${label} (${root}): pictures never go there`)
}

// One level of the scratch folder: a real folder, the user's own, and (when asked) private.
function checkLevel(level, st, { modes }) {
  if (st.isSymbolicLink()) throw refuse('symlink', `${level} is a symlink`)
  if (!st.isDirectory()) throw refuse('not_a_folder', `${level} is not a folder`)
  if (process.getuid && st.uid !== process.getuid()) throw refuse('not_owned', `${level} belongs to another user`)
  if (modes && st.mode & 0o077)
    throw refuse('not_private', `${level} can be read by other users (mode ${(st.mode & 0o777).toString(8)}); open it with openScratchDir`)
}

function checkRootMarked(root) {
  if (!lstatOrNull(path.join(root, ROOT_MARKER))?.isFile())
    throw refuse('not_scratch', `${root} exists but this library did not make it; move it aside`)
}

const realTmp = () => fs.realpathSync.native(os.tmpdir())

export function scratchRoot() {
  return path.join(realTmp(), 'pictures')
}

// The fixed scratch path for one repo and issue. Checks the names; makes nothing.
export function scratchDir({ repo, issue } = {}) {
  for (const [what, name] of [['repo', repo], ['issue', issue]])
    if (typeof name !== 'string' || !NAME.test(name))
      throw refuse('bad_name', `${what} "${name}" is not a plain name (letters, digits, dot, dash, underscore)`)
  return path.join(scratchRoot(), repo, issue)
}

function inspect(dir, { modes }) {
  if (typeof dir !== 'string' || !dir) throw refuse('outside_scratch', 'no output folder given')
  const real = resolveReal(dir)
  checkPlace(real, dir)
  const root = scratchRoot()
  const parts = path.relative(root, real).split(path.sep)
  if (parts.length !== 2 || !parts.every(part => NAME.test(part)))
    throw refuse('outside_scratch', `${dir} resolves to ${real}, which is not a <repo>/<issue> folder under the scratch folder ${root}`)
  // The way there may not pass through a symlink below $TMPDIR.
  const tmp = realTmp()
  for (let at = path.resolve(dir); realOrNull(at) !== tmp; at = path.dirname(at)) {
    if (lstatOrNull(at)?.isSymbolicLink()) throw refuse('symlink', `${dir} goes through a symlink (${at})`)
    if (path.dirname(at) === at) throw refuse('outside_scratch', `${dir} is not under ${os.tmpdir()}`)
  }
  for (const level of [root, path.join(root, parts[0]), real]) {
    const st = lstatOrNull(level)
    if (!st) break
    // A root this library did not make is refused as such before its mode is judged.
    checkLevel(level, st, { modes: false })
    if (level === root) checkRootMarked(root)
    if (modes) checkLevel(level, st, { modes })
  }
  return real
}

// Refuses an output folder that is not a private repo and issue folder under the scratch
// root, and returns its real path. It may not exist yet.
export function checkOutputDir(dir) {
  return inspect(dir, { modes: true })
}

// ---------- the folder lock ----------

// The lock file holds its holder's pid and a random token. The second file makes taking over
// a dead capture's lock a one-at-a-time step.
export const LOCK_FILES = Object.freeze(['.lock', '.lock-takeover'])
const [LOCK, TAKEOVER] = LOCK_FILES
const LOCK_WAIT_MS = 10_000
// A lock is left by a capture that died when its pid is gone, or when it is over a minute old
// (a pid can be reused). A holder that is paused that long finds its lock gone and records
// nothing.
const LOCK_STALE_MS = 60_000
const TAKEOVER_STALE_MS = 5_000
const SLEEP = new Int32Array(new SharedArrayBuffer(4))
const nap = ms => Atomics.wait(SLEEP, 0, 0, ms)

function readLock(file) {
  try {
    const st = fs.lstatSync(file)
    const text = fs.readFileSync(file, 'utf8')
    return { text, mtimeMs: st.mtimeMs, pid: Number.parseInt(text, 10) }
  } catch (e) {
    if (missing(e)) return null
    throw e
  }
}

function isStale(held) {
  if (!held) return false
  if (Date.now() - held.mtimeMs > LOCK_STALE_MS) return true
  if (!Number.isInteger(held.pid) || held.pid <= 0) return false
  try {
    process.kill(held.pid, 0)
    return false
  } catch (e) {
    return e.code === 'ESRCH'
  }
}

// Removes a stale lock, one taker at a time, looking again once it holds the guard: a lock a
// live capture took meanwhile is not stale and stays. Returns true when it removed one.
function takeOver(dir) {
  const guard = path.join(dir, TAKEOVER)
  try {
    fs.writeFileSync(guard, `${process.pid}\n`, { flag: 'wx', mode: 0o600 })
  } catch (e) {
    if (e.code !== 'EEXIST') throw e
    // A taker cut off inside these few steps leaves its guard behind.
    const st = lstatOrNull(guard)
    if (st && Date.now() - st.mtimeMs > TAKEOVER_STALE_MS) fs.rmSync(guard, { force: true })
    return false
  }
  try {
    if (!isStale(readLock(path.join(dir, LOCK)))) return false
    fs.rmSync(path.join(dir, LOCK), { force: true })
    return true
  } finally {
    fs.rmSync(guard, { force: true })
  }
}

// Takes a folder's lock, waiting up to `wait` ms. Returns { held, release }, or null when a
// live capture still holds it. Throws ENOENT when the folder is gone.
function takeLock(dir, wait) {
  const file = path.join(dir, LOCK)
  const text = `${process.pid} ${crypto.randomBytes(8).toString('hex')}\n`
  const deadline = Date.now() + wait
  for (;;) {
    try {
      fs.writeFileSync(file, text, { flag: 'wx', mode: 0o600 })
      break
    } catch (e) {
      if (e.code !== 'EEXIST') throw e
    }
    if (isStale(readLock(file)) && takeOver(dir)) continue
    if (Date.now() >= deadline) return null
    nap(20)
  }
  const held = () => readLock(file)?.text === text
  return {
    held,
    release: () => {
      if (held()) fs.rmSync(file, { force: true })
    },
  }
}

// Runs fn(lock) while holding the folder's lock. fn checks lock.held() before it commits.
// Refuses with busy when another capture keeps the folder for over 10 seconds.
export function withFolderLock(dir, fn) {
  const lock = takeLock(dir, LOCK_WAIT_MS)
  if (!lock) throw refuse('busy', `${dir}: another capture is writing this folder`)
  try {
    return fn(lock)
  } finally {
    lock.release()
  }
}

// ---------- opening, removing and sweeping ----------

// Makes the scratch root in one step, marker included, so no capture ever sees a root without
// its marker. If another capture made it first, theirs stands.
function makeRoot(root) {
  if (lstatOrNull(root)) return
  const fresh = fs.mkdtempSync(path.join(path.dirname(root), '.pictures-new-'))
  try {
    fs.writeFileSync(path.join(fresh, ROOT_MARKER), 'Made by scripts/pictures/lib. Folders here are deleted after 24 hours.\n', { mode: 0o600, flag: 'wx' })
    fs.renameSync(fresh, root)
  } catch (e) {
    fs.rmSync(fresh, { recursive: true, force: true })
    if (!['EEXIST', 'ENOTEMPTY'].includes(e.code)) throw e
  }
}

// Makes (or finds) the issue's scratch folder, owner-only at every level, after sweeping
// folders older than 24 hours. Opening a folder counts as touching it. Returns its real path.
export function openScratchDir({ repo, issue } = {}) {
  const dir = scratchDir({ repo, issue })
  inspect(dir, { modes: false })
  sweepScratch()
  const root = scratchRoot()
  // Another capture's sweep can move a folder away mid-way: make it again, twice at most.
  for (let attempt = 1; ; attempt++) {
    try {
      makeRoot(root)
      let level = root
      for (const part of [null, repo, issue]) {
        if (part) {
          level = path.join(level, part)
          try {
            fs.mkdirSync(level, { mode: 0o700 })
          } catch (e) {
            if (e.code !== 'EEXIST') throw e
          }
        }
        checkLevel(level, fs.lstatSync(level), { modes: false })
        fs.chmodSync(level, 0o700)
      }
      const now = new Date()
      fs.utimesSync(dir, now, now)
      break
    } catch (e) {
      if (attempt >= 3 || !missing(e)) throw e
    }
  }
  return inspect(dir, { modes: true })
}

// Opens the scratch folder a tool was handed by path (its --out), the same way as
// openScratchDir. Refuses a path that is not one.
export function openOutputDir(dir) {
  const [repo, issue] = path.relative(scratchRoot(), inspect(dir, { modes: false })).split(path.sep)
  return openScratchDir({ repo, issue })
}

const GRAVE = /^\.swept-(\d+)-[0-9a-f]+$/
const GRAVE_STALE_MS = 60 * 60 * 1000

// Moves a folder aside in one step, then deletes it: a capture sees the whole folder or none
// of it. Call it holding the folder's lock.
function bury(root, dir) {
  const grave = path.join(root, `.swept-${Date.now()}-${crypto.randomBytes(6).toString('hex')}`)
  fs.renameSync(dir, grave)
  return grave
}

// Deletes one issue's scratch folder: after its pictures are attached, or to start a run over.
export function removeScratchDir(dir) {
  const real = checkOutputDir(dir)
  if (!lstatOrNull(real)) return real
  const grave = withFolderLock(real, () => bury(scratchRoot(), real))
  fs.rmSync(grave, { recursive: true, force: true })
  return real
}

// The newest change in a folder: its own time (pass 0 to leave it out) and its entries'.
function newestIn(dir, own, skip = []) {
  let newest = own
  for (const entry of list(dir))
    if (!skip.includes(entry)) newest = Math.max(newest, lstatOrNull(path.join(dir, entry))?.mtimeMs ?? 0)
  return newest
}

// Deletes every issue folder (and any stray entry with a plain name) under the scratch root
// whose newest change is over 24 hours away from now, a clock set ahead included. An issue
// folder goes only while the sweep holds its lock, and only if no capture changed it since
// the first look. Never follows a symlink. Returns the paths it deleted.
export function sweepScratch({ now = Date.now() } = {}) {
  const root = scratchRoot()
  const st = lstatOrNull(root)
  if (!st) return []
  checkPlace(resolveReal(root), root)
  checkLevel(root, st, { modes: false })
  checkRootMarked(root)
  const old = t => Math.abs(now - t) > MAX_AGE_MS
  const removed = []
  // Another capture may be sweeping at the same moment, so an entry can vanish mid-walk.
  for (const name of list(root)) {
    const grave = GRAVE.exec(name)
    if (grave && Math.abs(now - Number(grave[1])) > GRAVE_STALE_MS) fs.rmSync(path.join(root, name), { recursive: true, force: true })
  }
  for (const repo of list(root).filter(n => NAME.test(n))) {
    const repoDir = path.join(root, repo)
    const rs = lstatOrNull(repoDir)
    if (!rs) continue
    if (!rs.isDirectory()) {
      if (old(rs.mtimeMs)) {
        fs.rmSync(repoDir, { force: true })
        removed.push(repoDir)
      }
      continue
    }
    for (const issue of list(repoDir).filter(n => NAME.test(n))) {
      const issueDir = path.join(repoDir, issue)
      const is = lstatOrNull(issueDir)
      if (!is) continue
      if (!is.isDirectory()) {
        if (old(is.mtimeMs)) {
          fs.rmSync(issueDir, { force: true })
          removed.push(issueDir)
        }
        continue
      }
      if (!old(newestIn(issueDir, is.mtimeMs))) continue
      let lock = null
      try {
        lock = takeLock(issueDir, 0)
      } catch (e) {
        if (!missing(e)) throw e
      }
      if (!lock) continue
      let grave = null
      try {
        // Look again under the lock: no entry changed since. The folder's own time now counts
        // the lock, so only its entries are read. (A folder made again in between holds no
        // entry yet; moving it aside sends its capture to open it again.)
        if (old(newestIn(issueDir, 0, LOCK_FILES))) grave = bury(root, issueDir)
      } finally {
        lock.release()
      }
      if (grave) {
        fs.rmSync(grave, { recursive: true, force: true })
        removed.push(issueDir)
      }
    }
  }
  return removed
}
