// Picture tools: reading a product repo's git objects and exporting one commit's tracked
// files the same safe way in every tool (Picture taking plan, "Web capture" step 2, and the
// iPhone simulator tool). Nothing here runs the exported code.
//
// An export is `git archive <commit>` unpacked into a fresh folder, then:
//   - every file or folder whose name starts with .env, in any letter case, is deleted (a
//     Mac's disk reads .ENV as .env);
//   - every symlink whose target resolves outside the export is deleted, so neither a dev
//     server nor a fixture read can reach a file outside it through a tracked link.
// A path the tools read inside an export (the fixtures folder) is checked part by part with
// lstat and refused when any part is a symlink (insideExport).
//
//   git(repoDir, args, { env })            one wrapper for every git call the tools make
//   repoRoot(dir) / requireRepoRoot(dir)   the work tree's top folder; refuse anything else
//   resolveCommit(repoDir, ref)            full commit id
//   lockfileIds(repoDir, commit)           every lockfile in the tree, path -> blob id
//   exportCommit({ repoDir, commit, dest, only }) -> { removedEnv, removedLinks }
//   stripEnvFiles(dir) / removeOutsideSymlinks(dir)
//   insideExport(root, rel)                checked absolute path of rel inside root
//   inWorkTree(file)                       the work tree a path sits in, or null
//
// Error codes: bad_commit, export_failed, not_repo_root, symlink_refused.

import { spawnSync } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'

export const LOCKFILES = Object.freeze(['package-lock.json', 'npm-shrinkwrap.json', 'pnpm-lock.yaml', 'yarn.lock', 'bun.lockb', 'bun.lock'])
const COMMIT_ARG = /^[A-Za-z0-9][A-Za-z0-9._/~^-]{0,200}$/

const refuse = (code, message) => Object.assign(new Error(message), { code })

export function git(repoDir, args, { env = process.env, ...opts } = {}) {
  return spawnSync('git', ['-C', repoDir, ...args], { encoding: 'utf8', env, maxBuffer: 64 * 1024 * 1024, ...opts })
}

const real = p => {
  try {
    return fs.realpathSync.native(p)
  } catch {
    return path.resolve(p)
  }
}

// The work tree's top folder, or null when dir is not in one.
export function repoRoot(dir, opts) {
  const r = git(dir, ['rev-parse', '--show-toplevel'], opts)
  return r.status === 0 ? real(r.stdout.trim()) : null
}

// Refuses a folder that is not the top of a git work tree.
export function requireRepoRoot(dir, opts) {
  const top = repoRoot(dir, opts)
  if (!top) throw refuse('not_repo_root', `not_repo_root: ${dir} is not in a git work tree`)
  if (top !== real(dir)) throw refuse('not_repo_root', `not_repo_root: run from the repo's root (${top}), not ${dir}`)
  return top
}

export function resolveCommit(repoDir, ref, opts) {
  if (typeof ref !== 'string' || !COMMIT_ARG.test(ref)) throw refuse('bad_commit', `bad_commit: "${ref}" is not a commit`)
  const r = git(repoDir, ['rev-parse', '--verify', '--quiet', `${ref}^{commit}`], opts)
  if (r.status !== 0) throw refuse('bad_commit', `bad_commit: "${ref}" is not a commit in this repo`)
  return r.stdout.trim()
}

// Every lockfile in the commit's tree, at any depth: "path=blob" lines, sorted, joined.
// Null when the tree has none.
export function lockfileIds(repoDir, commit, opts) {
  const r = git(repoDir, ['ls-tree', '-r', '-z', commit], opts)
  if (r.status !== 0) throw refuse('export_failed', `export_failed: git ls-tree ${commit.slice(0, 12)}: ${r.stderr.trim()}`)
  const ids = []
  for (const line of r.stdout.split('\0')) {
    const m = /^\d+ blob ([0-9a-f]+)\t(.+)$/.exec(line)
    if (m && LOCKFILES.includes(path.posix.basename(m[2])) && !m[2].split('/').includes('node_modules')) ids.push(`${m[2]}=${m[1]}`)
  }
  return ids.length ? ids.sort().join('\n') : null
}

// Deletes every .env* entry (any letter case), anywhere but inside node_modules.
export function stripEnvFiles(dir, removed = []) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, entry.name)
    if (entry.name.toLowerCase().startsWith('.env')) {
      fs.rmSync(p, { recursive: true, force: true })
      removed.push(p)
    } else if (entry.isDirectory() && entry.name !== 'node_modules') stripEnvFiles(p, removed)
  }
  return removed
}

const within = (child, root) => child === root || child.startsWith(root + path.sep)

// Where a symlink chain ends, without needing the end to exist. Null for a loop.
function linkEnd(p) {
  let cur = p
  for (let hops = 0; hops < 40; hops++) {
    let st
    try {
      st = fs.lstatSync(cur)
    } catch {
      return path.resolve(cur)
    }
    if (!st.isSymbolicLink()) return real(cur)
    cur = path.resolve(real(path.dirname(cur)), fs.readlinkSync(cur))
  }
  return null
}

// Deletes every symlink under dir whose target resolves outside root (dir by default).
export function removeOutsideSymlinks(dir, root = real(dir), removed = []) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, entry.name)
    if (entry.isSymbolicLink()) {
      const end = linkEnd(p)
      if (!end || !within(end, root)) {
        fs.rmSync(p, { force: true })
        removed.push(p)
      }
    } else if (entry.isDirectory() && entry.name !== 'node_modules') removeOutsideSymlinks(p, root, removed)
  }
  return removed
}

// The absolute path of rel inside root, refused when rel climbs out or any part of it is a
// symlink. The path need not exist.
export function insideExport(root, rel) {
  const parts = rel.split('/')
  if (!rel || path.isAbsolute(rel) || parts.some(p => !p || p === '.' || p === '..'))
    throw refuse('symlink_refused', `symlink_refused: "${rel}" is not a plain relative path`)
  let at = root
  for (const part of parts) {
    at = path.join(at, part)
    let st
    try {
      st = fs.lstatSync(at)
    } catch {
      return path.join(root, ...parts)
    }
    if (st.isSymbolicLink()) throw refuse('symlink_refused', `symlink_refused: ${rel} goes through a symlink (${path.relative(root, at)})`)
  }
  return at
}

// Exports the commit's tracked files (or only the path `only`) into dest, then strips .env*
// files and symlinks that lead outside. dest is made if missing.
export function exportCommit({ repoDir, commit, dest, only, env } = {}) {
  fs.mkdirSync(dest, { recursive: true, mode: 0o700 })
  const tar = path.join(path.dirname(dest), `.export-${path.basename(dest)}-${process.pid}.tar`)
  try {
    const a = git(repoDir, ['archive', '--format=tar', '-o', tar, commit, ...(only ? ['--', only] : [])], { env })
    if (a.status !== 0) throw refuse('export_failed', `export_failed: git archive ${commit.slice(0, 12)}: ${a.stderr.trim()}`)
    const x = spawnSync('tar', ['-xf', tar, '-C', dest], { encoding: 'utf8' })
    if (x.status !== 0) throw refuse('export_failed', `export_failed: tar: ${x.stderr.trim()}`)
  } finally {
    fs.rmSync(tar, { force: true })
  }
  return { removedEnv: stripEnvFiles(dest), removedLinks: removeOutsideSymlinks(dest) }
}

// True when the commit's tree holds the path (a file or a folder).
export function treeHas(repoDir, commit, rel, opts) {
  const r = git(repoDir, ['ls-tree', commit, '--', rel], opts)
  return r.status === 0 && r.stdout.trim() !== ''
}

// The top of the git work tree a path sits in (the path need not exist), or null.
export function inWorkTree(file) {
  let dir = real(path.dirname(path.resolve(file)))
  for (;;) {
    try {
      fs.lstatSync(path.join(dir, '.git'))
      return dir
    } catch {}
    const up = path.dirname(dir)
    if (up === dir) return null
    dir = up
  }
}
