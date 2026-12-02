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
// Error codes: bad_name, outside_scratch, in_git, in_synced_folder, symlink, not_a_folder,
// not_owned, not_private, not_scratch.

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
        roots.push({ root: literal.toLowerCase(), label })
        const real = realOrNull(literal)
        if (real) roots.push({ root: real.toLowerCase(), label })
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
  const low = real.toLowerCase()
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
  return inspect(dir, { modes: true })
}

// Opens the scratch folder a tool was handed by path (its --out), the same way as
// openScratchDir. Refuses a path that is not one.
export function openOutputDir(dir) {
  const [repo, issue] = path.relative(scratchRoot(), inspect(dir, { modes: false })).split(path.sep)
  return openScratchDir({ repo, issue })
}

// Deletes one issue's scratch folder: after its pictures are attached, or to start a run over.
export function removeScratchDir(dir) {
  const real = checkOutputDir(dir)
  fs.rmSync(real, { recursive: true, force: true })
  return real
}

// Deletes every issue folder (and any stray entry with a plain name) under the scratch root
// whose newest change is over 24 hours away from now, a clock set ahead included. Never
// follows a symlink. Returns the paths it deleted.
export function sweepScratch({ now = Date.now() } = {}) {
  const root = scratchRoot()
  const st = lstatOrNull(root)
  if (!st) return []
  checkPlace(resolveReal(root), root)
  checkLevel(root, st, { modes: false })
  checkRootMarked(root)
  const removed = []
  const sweep = (p, newest) => {
    if (Math.abs(now - newest) > MAX_AGE_MS) {
      fs.rmSync(p, { recursive: true, force: true })
      removed.push(p)
    }
  }
  // Another capture may be sweeping at the same moment, so an entry can vanish mid-walk.
  for (const repo of list(root).filter(n => NAME.test(n))) {
    const repoDir = path.join(root, repo)
    const rs = lstatOrNull(repoDir)
    if (!rs) continue
    if (!rs.isDirectory()) {
      sweep(repoDir, rs.mtimeMs)
      continue
    }
    for (const issue of list(repoDir).filter(n => NAME.test(n))) {
      const issueDir = path.join(repoDir, issue)
      const is = lstatOrNull(issueDir)
      if (!is) continue
      let newest = is.mtimeMs
      if (is.isDirectory())
        for (const entry of list(issueDir)) newest = Math.max(newest, lstatOrNull(path.join(issueDir, entry))?.mtimeMs ?? 0)
      sweep(issueDir, newest)
    }
  }
  return removed
}
