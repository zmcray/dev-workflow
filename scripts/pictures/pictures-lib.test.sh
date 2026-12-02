#!/usr/bin/env bash
# Tests for the picture library (scripts/pictures/lib): clean a PNG, record where it came
# from, and keep it in the scratch folder, never in git, Drive or the Work folder.
# Every PNG here is made up byte by byte in this file. This repo is public: no real
# screenshot, fixture or name from a product is used.
set -euo pipefail
export LIB="$(cd "$(dirname "$0")" && pwd)/lib"
node --input-type=module <<'NODE'
import assert from 'node:assert/strict'
import crypto from 'node:crypto'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import zlib from 'node:zlib'
import { spawn, spawnSync } from 'node:child_process'
import { pathToFileURL } from 'node:url'

const LIB = process.env.LIB
const load = name => import(pathToFileURL(path.join(LIB, name)).href)
const { cleanPng, isCleanPng, sha256, MAX_BYTES, MAX_SIDE } = await load('png.mjs')
const { scratchDir, scratchRoot, openScratchDir, openOutputDir, checkOutputDir, removeScratchDir, sweepScratch } = await load('scratch.mjs')
const { recordPictures, readRun, SOURCES, MARKER } = await load('manifest.mjs')

const T = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'pictures-lib-')))
process.on('exit', () => fs.rmSync(T, { recursive: true, force: true }))
const mk = (...p) => { const d = path.join(T, ...p); fs.mkdirSync(d, { recursive: true }); return d }
const useEnv = ({ tmp, home = mk('home-default') }) => { process.env.TMPDIR = tmp; process.env.HOME = home }
const refused = (fn, code, message) => assert.throws(fn, e => {
  assert.equal(e.code, code, `wanted ${code}, got ${e.code}: ${e.message}`)
  if (message) assert.match(e.message, message)
  return true
})
const hex = buf => crypto.createHash('sha256').update(buf).digest('hex')
const mode = p => fs.statSync(p).mode & 0o777
// Swaps in fs functions for one call, to stage what another capture does at a chosen moment.
// The library reads the same fs object, so it sees the swap.
const realWrite = fs.writeFileSync
const realRename = fs.renameSync
const intercept = (patch, run) => {
  const saved = Object.fromEntries(Object.keys(patch).map(k => [k, fs[k]]))
  Object.assign(fs, patch)
  try {
    return run()
  } finally {
    Object.assign(fs, saved)
  }
}
// A lock another, live capture holds.
const theirLock = `${process.pid} feedfacefeedface\n`
// The pid of a process that has ended: a lock holding it was left by a capture that died.
const deadPid = spawnSync(process.execPath, ['-e', 'process.stdout.write(String(process.pid))'], { encoding: 'utf8' }).stdout

// ---------- made-up PNGs, byte by byte ----------

const SIG = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10])
const chunk = (type, data = Buffer.alloc(0)) => {
  const body = Buffer.concat([Buffer.from(type, 'latin1'), data])
  const out = Buffer.alloc(12 + data.length)
  out.writeUInt32BE(data.length, 0)
  body.copy(out, 4)
  out.writeUInt32BE(zlib.crc32(body), 8 + data.length)
  return out
}
const header = (w, h, depth = 8, colour = 6, interlace = 0, compression = 0, filter = 0) => {
  const d = Buffer.alloc(13)
  d.writeUInt32BE(w, 0)
  d.writeUInt32BE(h, 4)
  d.set([depth, colour, compression, filter, interlace], 8)
  return chunk('IHDR', d)
}
const text = (key, value) => chunk('tEXt', Buffer.from(`${key}\0${value}`, 'latin1'))
const file = (...parts) => Buffer.concat([SIG, ...parts])
const IEND = chunk('IEND')
const walk = buf => {
  const out = []
  for (let at = 8; at < buf.length;) {
    const len = buf.readUInt32BE(at)
    out.push({ type: buf.toString('latin1', at + 4, at + 8), data: buf.subarray(at + 8, at + 8 + len) })
    at += 12 + len
  }
  return out
}
const types = buf => walk(buf).map(c => c.type)
const dataOf = (buf, type) => Buffer.concat(walk(buf).filter(c => c.type === type).map(c => c.data))
// Test-only decoder for 8-bit images whose rows use filter 0 (None) or 1 (Sub).
const decode = (buf, w, channels) => {
  const raw = zlib.inflateSync(dataOf(buf, 'IDAT'))
  const stride = w * channels
  const rows = []
  for (let at = 0; at < raw.length; at += 1 + stride) {
    const row = Buffer.from(raw.subarray(at + 1, at + 1 + stride))
    if (raw[at] === 1) for (let i = channels; i < stride; i++) row[i] = (row[i] + row[i - channels]) & 255
    else assert.equal(raw[at], 0, 'the test decoder knows filters 0 and 1 only')
    rows.push(row)
  }
  return Buffer.concat(rows)
}

// A 3x2 RGBA picture. Row 0 is stored unfiltered, row 1 with the Sub filter.
const W = 3
const H = 2
const PIXELS = Buffer.from([200, 10, 10, 255, 10, 200, 10, 255, 10, 10, 200, 128, 0, 0, 0, 0, 255, 255, 255, 255, 90, 60, 30, 255])
const ROWS = (() => {
  const stride = W * 4
  const r1 = PIXELS.subarray(stride)
  const sub = Buffer.from(r1.map((v, i) => (i < 4 ? v : (v - r1[i - 4]) & 255)))
  return Buffer.concat([Buffer.from([0]), PIXELS.subarray(0, stride), Buffer.from([1]), sub])
})()
const STREAM = zlib.deflateSync(ROWS)
const good = file(header(W, H), chunk('IDAT', STREAM), IEND)

// ---------- png.mjs: clean ----------

const dirty = file(
  header(W, H),
  text('Author', 'Someone Private'),
  chunk('tIME', Buffer.from([7, 234, 7, 22, 10, 18, 0])),
  chunk('iCCP', Buffer.concat([Buffer.from('Display P3\0\0', 'latin1'), zlib.deflateSync(Buffer.from('PROFILE-BYTES'))])),
  chunk('sRGB', Buffer.from([0])),
  chunk('gAMA', Buffer.from([0, 0, 177, 143])),
  chunk('cHRM', Buffer.alloc(32, 1)),
  chunk('pHYs', Buffer.from([0, 0, 11, 19, 0, 0, 11, 19, 1])),
  chunk('eXIf', Buffer.from('MM\0*EXIF-CAMERA-SERIAL', 'latin1')),
  chunk('PLTE', Buffer.from('SUGGESTED-PALETTE', 'latin1').subarray(0, 15)),
  chunk('IDAT', STREAM.subarray(0, 5)),
  chunk('IDAT', Buffer.concat([STREAM.subarray(5), Buffer.from('HIDDEN-AFTER-ZLIB')])),
  chunk('zTXt', Buffer.concat([Buffer.from('Comment\0\0', 'latin1'), zlib.deflateSync(Buffer.from('zipped note'))])),
  chunk('iTXt', Buffer.from('Description\0\0\0\0\0HIDDEN-ITXT', 'latin1')),
  IEND,
  Buffer.from('TRAILING-AFTER-IEND'),
)
assert.deepEqual(decode(dirty, W, 4), PIXELS, 'sanity: the dirty test picture decodes')
const c = cleanPng(dirty)
assert.deepEqual(types(c.png), ['IHDR', 'IDAT', 'IEND'], 'only header and pixel chunks are kept')
assert.ok(c.png.subarray(-12).equals(IEND), 'the cleaned file ends at IEND')
for (const s of ['Someone Private', 'Display P3', 'EXIF-CAMERA-SERIAL', 'SUGGESTED-PALE', 'HIDDEN-AFTER-ZLIB', 'HIDDEN-ITXT', 'TRAILING-AFTER-IEND'])
  assert.ok(!c.png.includes(s), `"${s}" is gone`)
assert.deepEqual(decode(c.png, W, 4), PIXELS, 'the cleaned file decodes to the same pixels')
assert.ok(zlib.inflateSync(dataOf(c.png, 'IDAT')).equals(ROWS), 'row filters are kept as they were')
assert.ok(dataOf(c.png, 'IHDR').equals(dataOf(dirty, 'IHDR')), 'the header is kept as it was')
assert.equal(c.width, W)
assert.equal(c.height, H)
assert.equal(c.sha256, hex(c.png), 'the hash is the sha256 of the cleaned bytes')
assert.equal(sha256(c.png), c.sha256)
assert.match(c.pixelsSha256, /^[0-9a-f]{64}$/)
assert.ok(cleanPng(c.png).png.equals(c.png), 'cleaning a clean picture changes nothing')
assert.equal(cleanPng(new Uint8Array(dirty)).sha256, c.sha256, 'plain bytes are taken as well as a Buffer')
const recompressed = file(header(W, H), chunk('IDAT', zlib.deflateSync(ROWS, { level: 1, strategy: zlib.constants.Z_HUFFMAN_ONLY })), IEND)
assert.notEqual(hex(recompressed), hex(good), 'sanity: the same rows compressed another way')
assert.equal(cleanPng(recompressed).pixelsSha256, c.pixelsSha256, 'the pixel hash does not depend on how the file was compressed')
assert.notEqual(cleanPng(file(header(W, H), chunk('IDAT', zlib.deflateSync(Buffer.from(ROWS).fill(9, 1, 2))), IEND)).pixelsSha256, c.pixelsSha256, 'other pixels, another pixel hash')

// Only the cleaner's own shape counts as clean.
assert.ok(isCleanPng(c.png))
assert.ok(isCleanPng(good), 'a plain file already in the cleaned shape is clean')
for (const [why, bytes] of [
  ['the original', dirty],
  ['text kept', file(header(W, H), text('a', 'b'), chunk('IDAT', STREAM), IEND)],
  ['bytes after IEND', Buffer.concat([good, Buffer.from('x')])],
  ['bytes after the zlib stream', file(header(W, H), chunk('IDAT', Buffer.concat([STREAM, Buffer.from('x')])), IEND)],
  ['two IDAT chunks', file(header(W, H), chunk('IDAT', STREAM.subarray(0, 5)), chunk('IDAT', STREAM.subarray(5)), IEND)],
  ['a suggested palette', file(header(W, H), chunk('PLTE', Buffer.alloc(3)), chunk('IDAT', STREAM), IEND)],
  ['not a PNG', Buffer.from('nope')],
]) assert.equal(isCleanPng(bytes), false, `${why} is not clean`)

// A palette picture keeps its palette and transparency chunks, byte for byte.
const PLTE = Buffer.from([255, 0, 0, 0, 255, 0, 0, 0, 255])
const TRNS = Buffer.from([255, 128, 0])
const INDICES = Buffer.from([0, 0, 1, 2, 1])
const paletted = file(header(4, 1, 8, 3), text('Software', 'made up'), chunk('PLTE', PLTE), chunk('bKGD', Buffer.from([1])),
  chunk('tRNS', TRNS), chunk('sBIT', Buffer.from([8, 8, 8])), chunk('IDAT', zlib.deflateSync(INDICES)), text('Title', 'x'), IEND)
const p = cleanPng(paletted)
assert.deepEqual(types(p.png), ['IHDR', 'PLTE', 'tRNS', 'IDAT', 'IEND'])
assert.ok(dataOf(p.png, 'PLTE').equals(PLTE), 'palette kept')
assert.ok(dataOf(p.png, 'tRNS').equals(TRNS), 'transparency kept')
assert.ok(zlib.inflateSync(dataOf(p.png, 'IDAT')).equals(INDICES), 'palette indices kept')
assert.ok(isCleanPng(p.png))

// Every colour type and bit depth the PNG standard allows, and none it does not.
const CHANNELS = { 0: 1, 2: 3, 3: 1, 4: 2, 6: 4 }
const blank = (colour, depth, w = 3, h = 2) => {
  const rows = Buffer.alloc((1 + Math.ceil((w * CHANNELS[colour] * depth) / 8)) * h)
  return { rows, png: file(header(w, h, depth, colour), ...(colour === 3 ? [chunk('PLTE', Buffer.alloc(3))] : []), chunk('IDAT', zlib.deflateSync(rows)), IEND) }
}
for (const [colour, depths] of [[0, [1, 2, 4, 8, 16]], [2, [8, 16]], [3, [1, 2, 4, 8]], [4, [8, 16]], [6, [8, 16]]]) {
  for (const depth of depths) {
    const { rows, png } = blank(colour, depth)
    assert.ok(zlib.inflateSync(dataOf(cleanPng(png).png, 'IDAT')).equals(rows), `colour type ${colour} at ${depth} bits is taken`)
  }
}
for (const [colour, depth] of [[0, 3], [2, 4], [3, 16], [4, 1], [6, 2], [5, 8], [1, 8]])
  refused(() => cleanPng(file(header(3, 2, depth, colour), chunk('IDAT', STREAM), IEND)), 'broken_png', /bit depth/)

// A 2-bit grey picture (rows shorter than a byte per pixel) and a 2x2 interlaced one.
const grey = Buffer.from([0, 0b00011011, 0b11000000, 0, 0xff, 0xc0])
assert.ok(zlib.inflateSync(dataOf(cleanPng(file(header(5, 2, 2, 0), chunk('IDAT', zlib.deflateSync(grey)), IEND)).png, 'IDAT')).equals(grey))
// Adam7 on 2x2: pass 1 holds (0,0), pass 6 holds (1,0), pass 7 holds row 1. 1+4, 1+4, 1+8 bytes.
const laced = Buffer.from([0, 1, 2, 3, 4, 0, 5, 6, 7, 8, 0, 9, 10, 11, 12, 13, 14, 15, 16])
assert.ok(zlib.inflateSync(dataOf(cleanPng(file(header(2, 2, 8, 6, 1), chunk('IDAT', zlib.deflateSync(laced)), IEND)).png, 'IDAT')).equals(laced))
refused(() => cleanPng(file(header(2, 2, 8, 6, 1), chunk('IDAT', zlib.deflateSync(laced.subarray(1))), IEND)), 'broken_png')

// ---------- png.mjs: refuse ----------

refused(() => cleanPng(Buffer.from('GIF89a made up, not a PNG')), 'not_png')
refused(() => cleanPng(Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0, 16, 74, 70, 73, 70])), 'not_png')
refused(() => cleanPng(Buffer.alloc(0)), 'not_png')
refused(() => cleanPng('a path, not bytes'), 'not_png')

const badCrc = Buffer.from(good)
badCrc[8 + 8 + 13] ^= 1
refused(() => cleanPng(badCrc), 'broken_png', /checksum/)
const badText = Buffer.from(text('a', 'b'))
badText[badText.length - 1] ^= 1
refused(() => cleanPng(file(header(W, H), badText, chunk('IDAT', STREAM), IEND)), 'broken_png', /checksum/)
refused(() => cleanPng(good.subarray(0, good.length - 20)), 'broken_png')
refused(() => cleanPng(file(header(W, H), chunk('IDAT', STREAM))), 'broken_png', /IEND/)
refused(() => cleanPng(file(header(W, H), chunk('IDAT', STREAM), chunk('IEND', Buffer.from([1])))), 'broken_png', /IEND/)
refused(() => cleanPng(file(text('a', 'b'), header(W, H), chunk('IDAT', STREAM), IEND)), 'broken_png', /IHDR/)
refused(() => cleanPng(file(header(W, H), header(W, H), chunk('IDAT', STREAM), IEND)), 'broken_png', /IHDR/)
refused(() => cleanPng(file(header(W, H), IEND)), 'broken_png', /image data/)
refused(() => cleanPng(file(header(W, H), chunk('IDAT', STREAM.subarray(0, 5)), text('a', 'b'), chunk('IDAT', STREAM.subarray(5)), IEND)), 'broken_png', /consecutive/)
refused(() => cleanPng(file(header(W, H), chunk('IDAT', Buffer.from('not a zlib stream')), IEND)), 'broken_png')
refused(() => cleanPng(file(header(W, H), chunk('IDAT', zlib.deflateSync(ROWS.subarray(0, -1))), IEND)), 'broken_png', /size/)
refused(() => cleanPng(file(header(W, H), chunk('IDAT', zlib.deflateSync(Buffer.concat([ROWS, Buffer.from([0])]))), IEND)), 'broken_png', /size/)
refused(() => cleanPng(file(header(2, 2), chunk('IDAT', zlib.deflateSync(Buffer.alloc(10 * 1024 * 1024))), IEND)), 'broken_png', /size/)
const badFilter = Buffer.from(ROWS)
badFilter[0] = 5
refused(() => cleanPng(file(header(W, H), chunk('IDAT', zlib.deflateSync(badFilter)), IEND)), 'broken_png', /filter type/)
refused(() => cleanPng(file(header(4, 1, 8, 3), chunk('IDAT', zlib.deflateSync(INDICES)), IEND)), 'broken_png', /PLTE/)
refused(() => cleanPng(file(header(1, 1, 8, 0), chunk('PLTE', PLTE), chunk('IDAT', zlib.deflateSync(Buffer.from([0, 0]))), IEND)), 'broken_png', /PLTE/)
refused(() => cleanPng(file(header(4, 1, 1, 3), chunk('PLTE', PLTE), chunk('IDAT', zlib.deflateSync(Buffer.from([0, 0]))), IEND)), 'broken_png', /PLTE/)
refused(() => cleanPng(file(header(W, H), chunk('tRNS', Buffer.from([0, 1])), chunk('IDAT', STREAM), IEND)), 'broken_png', /tRNS/)
refused(() => cleanPng(file(header(1, 1, 8, 0), chunk('tRNS', Buffer.from([0, 1, 2])), chunk('IDAT', zlib.deflateSync(Buffer.from([0, 0]))), IEND)), 'broken_png', /tRNS/)
refused(() => cleanPng(file(header(1, 1, 8, 2), chunk('tRNS', Buffer.from([0, 1])), chunk('IDAT', zlib.deflateSync(Buffer.alloc(4))), IEND)), 'broken_png', /tRNS/)
refused(() => cleanPng(file(header(4, 1, 8, 3), chunk('PLTE', PLTE), chunk('tRNS', Buffer.from([1, 2, 3, 4])), chunk('IDAT', zlib.deflateSync(INDICES)), IEND)), 'broken_png', /tRNS/)
refused(() => cleanPng(file(header(4, 1, 8, 3), chunk('tRNS', TRNS), chunk('PLTE', PLTE), chunk('IDAT', zlib.deflateSync(INDICES)), IEND)), 'broken_png', /PLTE/)
refused(() => cleanPng(file(header(W, H, 8, 6, 2), chunk('IDAT', STREAM), IEND)), 'broken_png', /interlace/)
refused(() => cleanPng(file(header(W, H, 8, 6, 0, 1), chunk('IDAT', STREAM), IEND)), 'broken_png', /compression/)
refused(() => cleanPng(file(header(W, H, 8, 6, 0, 0, 1), chunk('IDAT', STREAM), IEND)), 'broken_png', /filter method/)
refused(() => cleanPng(file(header(0, H), chunk('IDAT', STREAM), IEND)), 'broken_png', /zero/)
refused(() => cleanPng(file(header(W, H), chunk('ABCD', Buffer.from([1])), chunk('IDAT', STREAM), IEND)), 'broken_png', /critical/)
refused(() => cleanPng(file(header(W, H), chunk('a1b2'), chunk('IDAT', STREAM), IEND)), 'broken_png', /type/)

// Size limits: 8 MB on the file, 4000 pixels on a side.
assert.equal(MAX_BYTES, 8 * 1024 * 1024)
assert.equal(MAX_SIDE, 4000)
const padTo = (buf, size) => Buffer.concat([buf, Buffer.alloc(size - buf.length, 0x41)])
refused(() => cleanPng(padTo(good, MAX_BYTES + 1)), 'file_too_large')
assert.ok(cleanPng(padTo(good, MAX_BYTES)).png.equals(cleanPng(good).png), 'a file at the limit is taken, its tail dropped')
const plain = (w, h) => file(header(w, h, 8, 0), chunk('IDAT', zlib.deflateSync(Buffer.alloc((w + 1) * h))), IEND)
assert.equal(cleanPng(plain(4000, 1)).width, 4000)
assert.equal(cleanPng(plain(1, 4000)).height, 4000)
refused(() => cleanPng(plain(4001, 1)), 'image_too_large')
refused(() => cleanPng(plain(1, 4001)), 'image_too_large')

// ---------- scratch.mjs: the fixed path, owner only ----------

const tmpA = mk('tmpA')
useEnv({ tmp: tmpA })
const dirA = openScratchDir({ repo: 'demo-app', issue: 'DEMO-1' })
assert.equal(dirA, path.join(tmpA, 'pictures', 'demo-app', 'DEMO-1'), 'the fixed path is $TMPDIR/pictures/<repo>/<issue>')
assert.equal(scratchDir({ repo: 'demo-app', issue: 'DEMO-1' }), dirA)
assert.equal(scratchRoot(), path.join(tmpA, 'pictures'))
for (const d of [path.join(tmpA, 'pictures'), path.join(tmpA, 'pictures', 'demo-app'), dirA])
  assert.equal(mode(d), 0o700, `${d} is readable by its owner only`)
assert.deepEqual(fs.readdirSync(path.join(tmpA, 'pictures')).sort(), ['.pictures-scratch', 'demo-app'], 'the root carries its marker')
fs.chmodSync(dirA, 0o755)
refused(() => checkOutputDir(dirA), 'not_private')
assert.equal(openScratchDir({ repo: 'demo-app', issue: 'DEMO-1' }), dirA, 'opening again finds the same folder')
assert.equal(mode(dirA), 0o700, 'a folder opened again is made owner-only again')
assert.equal(checkOutputDir(dirA), dirA)
assert.equal(openOutputDir(dirA), dirA, 'a tool handed the path opens the same folder')
for (const bad of [{ repo: '../up', issue: 'DEMO-1' }, { repo: 'demo-app', issue: 'a/b' }, { repo: '', issue: 'DEMO-1' },
  { repo: '.', issue: 'DEMO-1' }, { repo: 'demo-app', issue: '..' }, { repo: 'demo-app' }])
  refused(() => openScratchDir(bad), 'bad_name')
refused(() => checkOutputDir(mk('elsewhere', 'demo-app', 'DEMO-1')), 'outside_scratch')
refused(() => openOutputDir(path.join(T, 'elsewhere', 'demo-app', 'DEMO-1')), 'outside_scratch')
refused(() => checkOutputDir(path.join(tmpA, 'pictures', 'demo-app')), 'outside_scratch')
refused(() => checkOutputDir(path.join(dirA, 'deeper')), 'outside_scratch')
refused(() => checkOutputDir(path.join(tmpA, 'pictures', 'demo-app', 'DEMO-1', '..', '..', '..', 'pictures-x', 'a', 'b')), 'outside_scratch')
fs.writeFileSync(path.join(tmpA, 'pictures', 'demo-app', 'A-FILE'), 'x')
refused(() => checkOutputDir(path.join(tmpA, 'pictures', 'demo-app', 'A-FILE')), 'not_a_folder')
refused(() => openScratchDir({ repo: 'demo-app', issue: 'A-FILE' }), 'not_a_folder')
assert.equal(removeScratchDir(dirA), dirA)
assert.ok(!fs.existsSync(dirA), 'a folder can be removed once its pictures are attached')
refused(() => removeScratchDir(mk('keep-me', 'demo-app', 'DEMO-1')), 'outside_scratch')
assert.ok(fs.existsSync(path.join(T, 'keep-me', 'demo-app', 'DEMO-1')))

// $TMPDIR reached through a symlink, as on a Mac where /var leads to /private/var.
const realTmpDir = mk('real-tmp')
const linkTmp = path.join(T, 'link-tmp')
fs.symlinkSync(realTmpDir, linkTmp)
useEnv({ tmp: linkTmp })
const viaLinkTmp = openScratchDir({ repo: 'demo-app', issue: 'DEMO-L' })
assert.equal(viaLinkTmp, path.join(realTmpDir, 'pictures', 'demo-app', 'DEMO-L'), 'the folder is named by its real path')
assert.equal(checkOutputDir(path.join(linkTmp, 'pictures', 'demo-app', 'DEMO-L')), viaLinkTmp, 'the link form of the path is the same folder')

// A `pictures` folder this library did not make is never used or swept.
const theirs = mk('theirs-tmp', 'pictures', 'holiday', 'album')
fs.writeFileSync(path.join(theirs, 'photo.jpg'), 'made up')
fs.utimesSync(theirs, new Date(0), new Date(0))
useEnv({ tmp: path.join(T, 'theirs-tmp') })
refused(() => openScratchDir({ repo: 'demo-app', issue: 'DEMO-1' }), 'not_scratch')
refused(() => sweepScratch(), 'not_scratch')
refused(() => checkOutputDir(theirs), 'not_scratch')
refused(() => readRun(theirs), 'not_scratch')
refused(() => recordPictures({ dir: theirs, tool: 'web-capture', pictures: [{ name: 'x', png: good, source: 'fixtures', commit: 'a'.repeat(40), clock: '2026-07-22T10:18:00Z', width: 1280 }] }), 'not_scratch')
assert.deepEqual(fs.readdirSync(theirs), ['photo.jpg'], 'their folder is untouched')

// ---------- scratch.mjs: never in git, Drive, cloud storage or the Work folder ----------

const home = mk('home')
const nothingMade = dir => assert.ok(!fs.existsSync(path.join(dir, 'pictures')), `nothing was made under ${dir}`)
const gitTree = mk('repo-tree')
mk('repo-tree', '.git')
useEnv({ tmp: mk('repo-tree', 'tmp'), home })
refused(() => openScratchDir({ repo: 'demo-app', issue: 'DEMO-1' }), 'in_git')
nothingMade(path.join(gitTree, 'tmp'))
const worktree = mk('worktree-tree')
fs.writeFileSync(path.join(worktree, '.git'), 'gitdir: /made/up\n')
useEnv({ tmp: mk('worktree-tree', 'deep', 'tmp'), home })
refused(() => openScratchDir({ repo: 'demo-app', issue: 'DEMO-1' }), 'in_git', /git/)
for (const place of [['McRayDrive'], ['Library', 'CloudStorage', 'GoogleDrive-made-up'], ['Library', 'Mobile Documents', 'iCloud'], ['Documents', 'Work'], ['documents', 'WORK']]) {
  const tmp = mk('home', ...place, 'tmp')
  useEnv({ tmp, home })
  refused(() => openScratchDir({ repo: 'demo-app', issue: 'DEMO-1' }), 'in_synced_folder')
  nothingMade(tmp)
}
// A synced folder that is itself a symlink to somewhere else.
const home2 = mk('home2')
const driveReal = mk('drive-real')
fs.symlinkSync(driveReal, path.join(home2, 'McRayDrive'))
useEnv({ tmp: mk('drive-real', 'tmp'), home: home2 })
refused(() => openScratchDir({ repo: 'demo-app', issue: 'DEMO-1' }), 'in_synced_folder')
// $TMPDIR written in the /System/Volumes/Data form of a Mac path is the same place.
const FIRM = '/System/Volumes/Data'
if (process.platform === 'darwin' && fs.existsSync(FIRM + T)) {
  const tmp = mk('home', 'McRayDrive', 'firm-tmp')
  useEnv({ tmp: FIRM + tmp, home })
  refused(() => openScratchDir({ repo: 'demo-app', issue: 'DEMO-1' }), 'in_synced_folder')
  nothingMade(tmp)
}
// Reached through a symlink into one of them.
const work = mk('home', 'Documents', 'Work', 'pics')
const viaLink = mk('via-link')
fs.symlinkSync(work, path.join(viaLink, 'pictures'))
useEnv({ tmp: viaLink, home })
refused(() => openScratchDir({ repo: 'demo-app', issue: 'DEMO-1' }), 'in_synced_folder')
assert.deepEqual(fs.readdirSync(work), [], 'nothing was written into the Work folder')
const viaRepoLink = mk('via-repo-link')
mk('via-repo-link', 'pictures')
fs.symlinkSync(mk('repo-tree', 'sub'), path.join(viaRepoLink, 'pictures', 'demo-app'))
useEnv({ tmp: viaRepoLink, home })
refused(() => openScratchDir({ repo: 'demo-app', issue: 'DEMO-1' }), 'in_git')
const viaLinkDangling = mk('via-dangling')
fs.symlinkSync(path.join(home, 'McRayDrive', 'not-made-yet'), path.join(viaLinkDangling, 'pictures'))
useEnv({ tmp: viaLinkDangling, home })
refused(() => checkOutputDir(path.join(viaLinkDangling, 'pictures', 'demo-app', 'DEMO-1')), 'in_synced_folder')
// A symlink that leads somewhere harmless is still not the scratch folder.
const viaHarmless = mk('via-harmless')
fs.symlinkSync(mk('harmless'), path.join(viaHarmless, 'pictures'))
useEnv({ tmp: viaHarmless, home })
refused(() => openScratchDir({ repo: 'demo-app', issue: 'DEMO-1' }), 'outside_scratch')
const viaInner = mk('via-inner')
useEnv({ tmp: viaInner, home })
const inner = openScratchDir({ repo: 'demo-app', issue: 'DEMO-2' })
fs.symlinkSync(inner, path.join(viaInner, 'pictures', 'demo-app', 'DEMO-3'))
refused(() => checkOutputDir(path.join(viaInner, 'pictures', 'demo-app', 'DEMO-3')), 'symlink')

// ---------- scratch.mjs: the 24-hour sweep ----------

const tmpS = mk('tmpS')
useEnv({ tmp: tmpS, home })
const hours = h => (Date.now() - h * 3600 * 1000) / 1000
const age = (p, h) => fs.utimesSync(p, hours(h), hours(h))
// Every folder is opened before any is aged: opening a folder sweeps old ones first.
const oldDir = openScratchDir({ repo: 'demo-app', issue: 'OLD-1' })
const old2 = openScratchDir({ repo: 'other-app', issue: 'OLD-2' })
const busy = openScratchDir({ repo: 'demo-app', issue: 'BUSY-1' })
const recent = openScratchDir({ repo: 'demo-app', issue: 'NEW-1' })
const ahead = openScratchDir({ repo: 'demo-app', issue: 'AHEAD-1' })
const rootS = path.join(tmpS, 'pictures')
fs.writeFileSync(path.join(oldDir, 'a.png'), 'x')
const precious = mk('precious')
fs.writeFileSync(path.join(precious, 'keep.txt'), 'keep')
fs.symlinkSync(precious, path.join(oldDir, 'link'))
fs.lutimesSync(path.join(oldDir, 'link'), hours(25), hours(25))
age(path.join(oldDir, 'a.png'), 25)
age(oldDir, 25)
age(old2, 25)
fs.writeFileSync(path.join(busy, 'b.png'), 'x')
age(path.join(busy, 'b.png'), 1)
age(busy, 25)
age(recent, 23)
age(ahead, -48)
fs.writeFileSync(path.join(rootS, 'stray.txt'), 'x')
age(path.join(rootS, 'stray.txt'), 25)
fs.writeFileSync(path.join(rootS, '.not-plain'), 'x')
age(path.join(rootS, '.not-plain'), 25)
age(path.join(rootS, '.pictures-scratch'), 25)
// A lock left in an old folder by a capture that died does not keep it from the sweep.
fs.writeFileSync(path.join(old2, '.lock'), `${deadPid}\n`)
age(path.join(old2, '.lock'), 25)
age(old2, 25)
// A folder the sweep moved aside and did not get to delete (it was cut off) goes after an hour.
const graveOld = path.join(rootS, `.swept-${Date.now() - 2 * 3600 * 1000}-0a0a0a`)
const graveNew = path.join(rootS, `.swept-${Date.now()}-0b0b0b`)
fs.mkdirSync(graveOld)
fs.writeFileSync(path.join(graveOld, 'a.png'), 'x')
fs.mkdirSync(graveNew)
const removed = sweepScratch()
assert.deepEqual(removed.sort(), [oldDir, old2, ahead, path.join(rootS, 'stray.txt')].sort(), 'only entries over 24 hours from now are swept')
assert.ok(!fs.existsSync(graveOld) && fs.existsSync(graveNew), 'a folder left half swept is cleared after an hour')
fs.rmSync(graveNew, { recursive: true })
// Once it holds an old folder's lock the sweep looks again, and keeps a folder a capture
// committed to since its first look.
const recheck = openScratchDir({ repo: 'demo-app', issue: 'RECHECK-1' })
realWrite(path.join(recheck, 'old.png'), 'x')
age(path.join(recheck, 'old.png'), 25)
age(recheck, 25)
let lockedOld = false
intercept({ writeFileSync: (f, ...rest) => {
  if (!lockedOld && String(f) === path.join(recheck, '.lock')) {
    lockedOld = true
    realWrite(path.join(recheck, 'new.png'), 'x')
  }
  return realWrite(f, ...rest)
} }, () => sweepScratch())
assert.ok(lockedOld, 'sanity: the sweep took the old folder\'s lock')
assert.ok(fs.existsSync(path.join(recheck, 'new.png')), 'a folder written to since the first look is kept')
assert.ok(!fs.readdirSync(rootS).some(n => n.startsWith('.swept-')), 'the sweep leaves nothing of what it deleted')
assert.ok(fs.existsSync(recent), 'a folder 23 hours old is kept')
assert.ok(fs.existsSync(busy), 'a folder with a file from the last hour is kept')
assert.ok(fs.existsSync(path.join(rootS, '.pictures-scratch')) && fs.existsSync(path.join(rootS, '.not-plain')), 'names that are not plain are left alone')
assert.equal(fs.readFileSync(path.join(precious, 'keep.txt'), 'utf8'), 'keep', 'the sweep never follows a symlink')
age(recent, 23)
openScratchDir({ repo: 'demo-app', issue: 'NEW-1' })
assert.ok(Date.now() - fs.statSync(recent).mtimeMs < 60_000, 'opening a folder makes it fresh for the sweep')
age(recent, 25)
openScratchDir({ repo: 'demo-app', issue: 'NEW-2' })
assert.ok(!fs.existsSync(recent), 'opening a scratch folder sweeps old ones first')
useEnv({ tmp: mk('tmp-none'), home })
assert.deepEqual(sweepScratch(), [], 'no scratch folder yet: nothing to sweep')
// The sweep refuses a root that breaks the rules, and deletes nothing through it.
const drivePics = mk('home', 'McRayDrive', 'pics', 'demo-app', 'OLD-9')
age(drivePics, 48)
const sweepLink = mk('sweep-link')
fs.symlinkSync(path.join(home, 'McRayDrive', 'pics'), path.join(sweepLink, 'pictures'))
useEnv({ tmp: sweepLink, home })
refused(() => sweepScratch(), 'in_synced_folder')
assert.ok(fs.existsSync(drivePics), 'nothing in Drive was swept')
const sweepHarmless = mk('sweep-harmless')
const harmlessOld = mk('harmless-root', 'demo-app', 'OLD-8')
age(harmlessOld, 48)
fs.symlinkSync(mk('harmless-root'), path.join(sweepHarmless, 'pictures'))
useEnv({ tmp: sweepHarmless, home })
refused(() => sweepScratch(), 'symlink')
assert.ok(fs.existsSync(harmlessOld), 'nothing was swept through a symlinked root')

// ---------- manifest.mjs: record pictures with their manifest and run marker ----------

const tmpM = mk('tmpM')
useEnv({ tmp: tmpM, home })
const runDir = openScratchDir({ repo: 'demo-app', issue: 'DEMO-7' })
const BEFORE = 'a'.repeat(40)
const AFTER = 'b'.repeat(40)
const CLOCK = '2026-07-22T10:18:00-04:00'
const web = (name, commit, extra = {}) => ({ name, png: dirty, source: 'fixtures', commit, clock: CLOCK, width: 1280, ...extra })
const phone = (name, source, extra = {}) => ({ name, png: paletted, source, commit: AFTER, clock: CLOCK, device: 'iPhone 17 Pro, iOS 26.5', ...extra })
const runFiles = dir => {
  const marker = JSON.parse(fs.readFileSync(path.join(dir, MARKER)))
  return { marker, manifestPath: path.join(dir, marker.manifest), manifest: JSON.parse(fs.readFileSync(path.join(dir, marker.manifest))) }
}
const rec = recordPictures({ dir: runDir, tool: 'web-capture', pictures: [web('today-before-1280', BEFORE, { details: { side: 'before' } }), web('today-after-1280', AFTER)] })
const { marker, manifestPath, manifest: m } = runFiles(runDir)
const fileOf = name => `${name.toLowerCase()}.${c.sha256.slice(0, 16)}.png`
assert.match(marker.manifest, /^manifest\.[0-9a-f]{16}\.json$/)
assert.deepEqual(fs.readdirSync(runDir).sort(), [MARKER, marker.manifest, fileOf('today-after-1280'), fileOf('today-before-1280')].sort(), 'pictures, manifest and marker, nothing else')
assert.equal(MARKER, 'run-marker.json')
const saved = fs.readFileSync(path.join(runDir, fileOf('today-before-1280')))
assert.ok(saved.equals(c.png), 'the saved picture is the cleaned one')
for (const f of fs.readdirSync(runDir)) assert.equal(mode(path.join(runDir, f)), 0o600, `${f} is readable by its owner only`)
assert.equal(m.practice_data, true)
assert.equal(m.pictures.length, 2)
const e = m.pictures[0]
assert.equal(e.name, 'today-before-1280')
assert.equal(e.file, fileOf('today-before-1280'))
assert.equal(e.source, 'fixtures')
assert.equal(e.tool, 'web-capture')
assert.equal(e.commit, BEFORE)
assert.equal(e.clock, CLOCK)
assert.equal(e.width, 1280)
assert.equal(e.device, undefined)
assert.equal(e.sha256, hex(saved), 'the manifest holds the cleaned file\'s hash')
assert.equal(e.pixels_sha256, c.pixelsSha256)
assert.equal(e.practice_data, true)
assert.equal(e.image_width, W)
assert.equal(e.image_height, H)
assert.deepEqual(e.details, { side: 'before' })
assert.equal(m.pictures[1].commit, AFTER)
assert.equal(marker.manifest_sha256, hex(fs.readFileSync(manifestPath)), 'the marker is written with the manifest it vouches for')
assert.equal(marker.tool, 'web-capture')
assert.ok(!Number.isNaN(Date.parse(marker.written_at)))
assert.deepEqual(rec.pictures.map(x => x.sha256), m.pictures.map(x => x.sha256))
const run = readRun(runDir)
assert.deepEqual(run.pictures.map(x => x.path), [path.join(runDir, fileOf('today-before-1280')), path.join(runDir, fileOf('today-after-1280'))])
assert.equal(readRun(path.join(linkTmp, '..', 'tmpM', 'pictures', 'demo-app', 'DEMO-7')).pictures.length, 2)
refused(() => readRun(scratchDir({ repo: 'demo-app', issue: 'NEVER-MADE' })), 'no_marker')

// iPhone sources record a device, not a width. A second capture adds to the run.
const phoneDir = scratchDir({ repo: 'demo-app', issue: 'DEMO-8' })
recordPictures({ dir: phoneDir, tool: 'phone-ci-fetch', pictures: [phone('SampleJourney-testHome-Home', 'ci_screenshots')] })
assert.equal(mode(phoneDir), 0o700, 'recording into a new folder opens it owner-only')
recordPictures({ dir: phoneDir, tool: 'phone-sim-before', pictures: [phone('launch-before', 'simulator')] })
const pm = runFiles(phoneDir).manifest
assert.deepEqual(pm.pictures.map(x => [x.name, x.source, x.tool, x.device]), [
  ['SampleJourney-testHome-Home', 'ci_screenshots', 'phone-ci-fetch', 'iPhone 17 Pro, iOS 26.5'],
  ['launch-before', 'simulator', 'phone-sim-before', 'iPhone 17 Pro, iOS 26.5'],
], 'a second capture adds to the folder\'s manifest')
assert.equal(readRun(phoneDir).pictures.length, 2)
const oldLaunch = path.join(phoneDir, pm.pictures[1].file)
recordPictures({ dir: phoneDir, tool: 'phone-sim-before', pictures: [phone('Launch-Before', 'simulator', { png: dirty })] })
const pm2 = runFiles(phoneDir).manifest
assert.deepEqual(pm2.pictures.map(x => x.name), ['SampleJourney-testHome-Home', 'Launch-Before'], 'a retake under the same name, in any case, replaces its entry')
assert.equal(pm2.pictures[1].sha256, c.sha256)
assert.ok(!fs.existsSync(oldLaunch), 'the replaced picture is deleted')
assert.equal(fs.readdirSync(phoneDir).length, 4, 'two pictures, a manifest and a marker')
refused(() => recordPictures({ dir: phoneDir, tool: 'phone-ci-fetch', pictures: [phone('launch-before', 'ci_screenshots')] }), 'name_taken', /phone-sim-before/)
refused(() => recordPictures({ dir: phoneDir, tool: 'phone-sim-before', pictures: [phone('launch-before', 'ci_screenshots')] }), 'name_taken')
assert.deepEqual(runFiles(phoneDir).manifest, pm2, 'a refused retake changes nothing')

// Only the three practice-data sources; every field is checked; nothing is written on a refusal.
assert.deepEqual([...SOURCES], ['fixtures', 'ci_screenshots', 'simulator'])
const emptyDir = openScratchDir({ repo: 'demo-app', issue: 'DEMO-9' })
const refuses = (pictures, code, message, tool = 'web-capture') => {
  refused(() => recordPictures({ dir: emptyDir, tool, pictures }), code, message)
  assert.deepEqual(fs.readdirSync(emptyDir), [], 'nothing was written')
}
for (const source of ['production', 'check_app', 'FIXTURES', '', undefined]) refuses([web('x', BEFORE, { source })], 'source_refused')
refuses([web('x', BEFORE, { practice_data: false })], 'bad_field', /practice_data/)
refuses([web('x', BEFORE, { sha256: 'f'.repeat(64) })], 'bad_field')
refuses([web('x', 'abc1234')], 'bad_field', /commit/)
refuses([web('x', BEFORE.toUpperCase())], 'bad_field', /commit/)
for (const clock of ['yesterday', '2026-07-22T10:18:00', '2026-02-31T10:00:00Z', '2026-02-30T24:00Z', '2026-13-45T10:18:00Z', '2026-04-31T00:00Z', '2026-07-22T10:60:00Z', '2026-07-22T10:18:00+15:00'])
  refuses([web('x', BEFORE, { clock })], 'bad_field', /clock/)
const clockDir = scratchDir({ repo: 'demo-app', issue: 'DEMO-12' })
for (const [n, clock] of ['2028-02-29T23:59:59.5+14:00', '2026-07-22T10:18:00Z', '2026-07-22T10:18Z', '2026-12-31T00:00-12:00', '2026-04-30T00:00:00+05:30'].entries())
  assert.equal(recordPictures({ dir: clockDir, tool: 'web-capture', pictures: [web(`clock-${n}`, BEFORE, { clock })] }).pictures.at(-1).clock, clock, `${clock} is a real moment`)
refuses([web('x', BEFORE, { width: undefined, device: 'iPhone 17 Pro' })], 'bad_field', /width/)
refuses([web('x', BEFORE, { device: 'iPhone 17 Pro' })], 'bad_field', /device/)
for (const width of [0, 4001, 1280.5, '1280']) refuses([web('x', BEFORE, { width })], 'bad_field', /width/)
refuses([phone('x', 'ci_screenshots', { width: 390 })], 'bad_field', /width/)
refuses([phone('x', 'simulator', { device: undefined })], 'bad_field', /device/)
refuses([phone('x', 'simulator', { device: 'iPhone\n17' })], 'bad_field', /device/)
refuses([web('x', BEFORE, { details: 'side=before' })], 'bad_field', /details/)
refuses([web('x', BEFORE, { details: { note: 'x'.repeat(5000) } })], 'bad_field', /details/)
for (const name of ['../evil', 'a/b', '', '.hidden', 'x'.repeat(201), undefined]) refuses([web(name, BEFORE)], 'bad_name')
refuses([web('same', BEFORE), web('same', AFTER)], 'bad_field', /twice/)
refuses([web('Home', BEFORE), web('home', AFTER)], 'bad_field', /twice/)
refuses([web('x', BEFORE), web('y', AFTER, { png: Buffer.from('not a picture') })], 'not_png')
refuses([web('x', BEFORE, { png: plain(4001, 1) })], 'image_too_large')
refuses([], 'bad_field')
refuses([web('x', BEFORE)], 'bad_field', /tool/, '')
refuses([web('x', BEFORE)], 'bad_field', /tool/, 'Web Capture!')
refused(() => recordPictures({ dir: mk('not-scratch', 'demo-app', 'DEMO-1'), tool: 'web-capture', pictures: [web('x', BEFORE)] }), 'outside_scratch')
assert.deepEqual(fs.readdirSync(path.join(T, 'not-scratch', 'demo-app', 'DEMO-1')), [])

// Captures writing one folder at the same moment all land.
const pngPath = path.join(mk('shared'), 'shot.png')
fs.writeFileSync(pngPath, dirty)
const manifestUrl = pathToFileURL(path.join(LIB, 'manifest.mjs')).href
// Each child waits for a shared start time, so the captures really do meet.
const childCode = `import fs from 'node:fs'
import { recordPictures } from ${JSON.stringify(manifestUrl)}
const png = fs.readFileSync(process.env.PNG)
while (Date.now() < Number(process.env.START)) {}
recordPictures({ dir: process.env.DIR, tool: 'web-capture', pictures: [{ name: process.env.NAME, png, source: 'fixtures', commit: '${BEFORE}', clock: '${CLOCK}', width: 1280 }] })`
const child = (dir, name, start) => new Promise(resolve => {
  const proc = spawn(process.execPath, ['--input-type=module', '-e', childCode], { env: { ...process.env, DIR: dir, NAME: name, PNG: pngPath, START: String(start) }, stdio: ['ignore', 'ignore', 'pipe'] })
  let err = ''
  proc.stderr.on('data', d => { err += d })
  proc.on('close', status => resolve({ status, err }))
})
const together = async (dir, names) => {
  const start = Date.now() + 300
  const results = await Promise.all(names.map(n => child(dir, n, start)))
  for (const r of results) assert.equal(r.status, 0, r.err)
  return readRun(dir).pictures.map(x => x.name).sort()
}
const several = (prefix, n) => Array.from({ length: n }, (_, i) => `${prefix}-${i + 1}`)
for (let round = 0; round < 3; round++) {
  const dir = scratchDir({ repo: 'demo-app', issue: `RACE-${round}` })
  assert.deepEqual(await together(dir, several('state', 4)), several('state', 4), `round ${round}: every capture is in the manifest`)
  assert.ok(!fs.existsSync(path.join(dir, '.lock')), 'the lock is let go')
}
// A lock left by a capture that died is taken over by one waiting capture at a time.
for (let round = 0; round < 20; round++) {
  const dir = openScratchDir({ repo: 'demo-app', issue: `TAKEOVER-${round}` })
  fs.writeFileSync(path.join(dir, '.lock'), `${deadPid}\n`)
  assert.deepEqual(await together(dir, several('take', 6)), several('take', 6), `round ${round}: every capture after a dead one lands`)
}
// Captures that reopen a folder over 24 hours old at the same moment all land.
for (let round = 0; round < 8; round++) {
  const dir = openScratchDir({ repo: 'demo-app', issue: `STALE-${round}` })
  recordPictures({ dir, tool: 'web-capture', pictures: several('old', 20).map(n => web(n, BEFORE)) })
  for (const f of fs.readdirSync(dir)) age(path.join(dir, f), 25)
  age(dir, 25)
  const got = await together(dir, several('fresh', 4))
  for (const n of several('fresh', 4)) assert.ok(got.includes(n), `round ${round}: ${n} landed in ${got}`)
}

// A capture cut off part way leaves the run as it was; a lock left behind is taken over.
const cutDir = openScratchDir({ repo: 'demo-app', issue: 'DEMO-13' })
recordPictures({ dir: cutDir, tool: 'web-capture', pictures: [web('first', BEFORE)] })
const committed = runFiles(cutDir)
fs.writeFileSync(path.join(cutDir, `first.${'0'.repeat(16)}.png`), good)
fs.writeFileSync(path.join(cutDir, `manifest.${'0'.repeat(16)}.json`), '{"half": "written"}')
fs.writeFileSync(path.join(cutDir, '.first.png.123.abc.tmp'), 'partial')
assert.deepEqual(readRun(cutDir).pictures.map(x => x.sha256), committed.manifest.pictures.map(x => x.sha256), 'files written before the marker are not part of the run')
fs.writeFileSync(path.join(cutDir, '.lock'), `${deadPid}\n`)
recordPictures({ dir: cutDir, tool: 'web-capture', pictures: [web('second', AFTER)] })
assert.deepEqual(readRun(cutDir).pictures.map(x => x.name), ['first', 'second'], 'a lock whose capture died is taken over')
assert.equal(fs.readdirSync(cutDir).length, 4, 'leftovers of the cut-off capture are cleared at the next commit')
fs.writeFileSync(path.join(cutDir, '.lock'), `${process.pid}\n`)
fs.utimesSync(path.join(cutDir, '.lock'), hours(1), hours(1))
recordPictures({ dir: cutDir, tool: 'web-capture', pictures: [web('third', AFTER)] })
assert.equal(readRun(cutDir).pictures.length, 3, 'a lock held for an hour is taken over')

// A capture that loses its lock while it writes (paused for over a minute, then taken over)
// records nothing and leaves the new holder's lock alone.
const lostDir = openScratchDir({ repo: 'demo-app', issue: 'DEMO-15' })
recordPictures({ dir: lostDir, tool: 'web-capture', pictures: [web('kept', BEFORE)] })
const lostLock = path.join(lostDir, '.lock')
for (const [when, patch] of [
  ['before its manifest is written', { writeFileSync: (f, ...rest) => {
    if (path.basename(String(f)).startsWith('.manifest.')) realWrite(lostLock, theirLock)
    return realWrite(f, ...rest)
  } }],
  ['while a picture is saved', { renameSync: (from, to) => {
    if (!String(to).endsWith('.png')) return realRename(from, to)
    realWrite(lostLock, theirLock)
    fs.rmSync(from)
    throw Object.assign(new Error(`ENOENT: no such file, rename '${from}'`), { code: 'ENOENT' })
  } }],
]) {
  intercept(patch, () => refused(() => recordPictures({ dir: lostDir, tool: 'web-capture', pictures: [web('lost', AFTER)] }), 'busy', /took this folder over/))
  assert.equal(fs.readFileSync(lostLock, 'utf8'), theirLock, `${when}: the new holder's lock is left alone`)
  fs.rmSync(lostLock)
  assert.deepEqual(readRun(lostDir).pictures.map(x => x.name), ['kept'], `${when}: nothing was recorded`)
}

// A retake that changes only the letter case, of the same picture, keeps it under the name
// given last (on a Mac the disk ignores case, so the two names are one file).
const caseDir = openScratchDir({ repo: 'demo-app', issue: 'DEMO-14' })
assert.equal(recordPictures({ dir: caseDir, tool: 'web-capture', pictures: [web('Home', BEFORE)] }).pictures[0].file, fileOf('Home'), 'picture files are named in lower case')
recordPictures({ dir: caseDir, tool: 'web-capture', pictures: [web('home', BEFORE)] })
assert.deepEqual(readRun(caseDir).pictures.map(x => [x.name, x.file]), [['home', fileOf('home')]], 'one picture, under the name given last')
assert.equal(recordPictures({ dir: caseDir, tool: 'web-capture', pictures: [web('next', AFTER)] }).pictures.length, 2, 'the folder takes the next capture')

// A capture whose folder is swept between opening and locking it opens the folder again.
const retryDir = scratchDir({ repo: 'demo-app', issue: 'DEMO-17' })
let sweptAway = false
intercept({ writeFileSync: (f, ...rest) => {
  if (!sweptAway && String(f) === path.join(retryDir, '.lock')) {
    sweptAway = true
    fs.rmSync(retryDir, { recursive: true })
  }
  return realWrite(f, ...rest)
} }, () => recordPictures({ dir: retryDir, tool: 'web-capture', pictures: [web('again', AFTER)] }))
assert.ok(sweptAway, 'sanity: the folder was swept away')
assert.deepEqual(readRun(retryDir).pictures.map(x => x.name), ['again'], 'the capture landed in the folder made again')
// And a folder moved away while it is being opened is made again.
const reopenDir = scratchDir({ repo: 'demo-app', issue: 'DEMO-19' })
const realUtimes = fs.utimesSync
let movedAway = false
intercept({ utimesSync: (p, ...rest) => {
  if (!movedAway && String(p) === reopenDir) {
    movedAway = true
    fs.rmSync(reopenDir, { recursive: true })
  }
  return realUtimes(p, ...rest)
} }, () => openScratchDir({ repo: 'demo-app', issue: 'DEMO-19' }))
assert.ok(movedAway, 'sanity: the folder was moved away')
assert.equal(mode(reopenDir), 0o700, 'the folder was made again, owner-only')

// A capture that loses its lock just after it commits leaves the new holder's files alone.
const afterDir = openScratchDir({ repo: 'demo-app', issue: 'DEMO-18' })
recordPictures({ dir: afterDir, tool: 'web-capture', pictures: [web('one', BEFORE)] })
const afterLock = path.join(afterDir, '.lock')
const theirFile = path.join(afterDir, '.their.png.1.tmp')
intercept({ renameSync: (from, to) => {
  realRename(from, to)
  if (path.basename(String(to)) === MARKER) {
    realWrite(afterLock, theirLock)
    realWrite(theirFile, 'theirs')
  }
} }, () => recordPictures({ dir: afterDir, tool: 'web-capture', pictures: [web('two', AFTER)] }))
assert.ok(fs.existsSync(theirFile), "the new holder's half-written file is left alone")
assert.equal(fs.readFileSync(afterLock, 'utf8'), theirLock, "the new holder's lock is left alone")
fs.rmSync(afterLock)
assert.deepEqual(readRun(afterDir).pictures.map(x => x.name), ['one', 'two'], 'the commit itself stands')

// Removing a folder waits for a capture still writing it.
const holdDir = openScratchDir({ repo: 'demo-app', issue: 'DEMO-16' })
const holder = spawn(process.execPath, ['-e', `const fs = require('node:fs')
const path = require('node:path')
const dir = ${JSON.stringify(holdDir)}
fs.writeFileSync(path.join(dir, '.lock'), process.pid + ' holder\\n', { flag: 'wx' })
Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 400)
fs.writeFileSync(path.join(dir, 'late.png'), 'x')
fs.rmSync(path.join(dir, '.lock'))`], { stdio: ['ignore', 'ignore', 'pipe'] })
let holderErr = ''
holder.stderr.on('data', d => { holderErr += d })
const holderDone = new Promise(resolve => holder.on('close', resolve))
for (const until = Date.now() + 5000; !fs.existsSync(path.join(holdDir, '.lock')); ) {
  assert.ok(Date.now() < until, 'sanity: the holder took the lock')
  await new Promise(resolve => setTimeout(resolve, 5))
}
removeScratchDir(holdDir)
assert.equal(await holderDone, 0, `the holder finished its write: ${holderErr}`)
assert.ok(!fs.existsSync(holdDir), 'then the folder was removed')

// The manifest and its marker hold together, each file matches its hash, and each came out of
// the cleaner.
const tamperDir = openScratchDir({ repo: 'demo-app', issue: 'DEMO-10' })
const fresh = () => {
  removeScratchDir(tamperDir)
  recordPictures({ dir: tamperDir, tool: 'web-capture', pictures: [web('shot', AFTER)] })
}
// Rewrites the manifest and a marker that vouches for it, as a hand edit that knows the format.
const forge = change => {
  const { marker: mk2, manifest } = runFiles(tamperDir)
  change(manifest)
  const bytes = Buffer.from(`${JSON.stringify(manifest, null, 2)}\n`)
  const name = `manifest.${hex(bytes).slice(0, 16)}.json`
  fs.writeFileSync(path.join(tamperDir, name), bytes)
  fs.writeFileSync(path.join(tamperDir, MARKER), JSON.stringify({ ...mk2, manifest: name, manifest_sha256: hex(bytes) }))
}
fresh()
const shotFile = path.join(tamperDir, runFiles(tamperDir).manifest.pictures[0].file)
fs.writeFileSync(path.join(tamperDir, 'stray.png'), good)
assert.deepEqual(readRun(tamperDir).pictures.map(x => x.name), ['shot'], 'a file the manifest does not list is not part of the run')
fs.rmSync(path.join(tamperDir, MARKER))
refused(() => readRun(tamperDir), 'no_marker')
recordPictures({ dir: tamperDir, tool: 'web-capture', pictures: [web('after-loss', AFTER)] })
assert.deepEqual(readRun(tamperDir).pictures.map(x => x.name), ['after-loss'], 'with no marker there is no run: the next capture starts one')
assert.deepEqual(fs.readdirSync(tamperDir).filter(f => f.endsWith('.png')), [runFiles(tamperDir).manifest.pictures[0].file], 'files of the lost run are cleared')
fresh()
fs.writeFileSync(path.join(tamperDir, MARKER), JSON.stringify({ manifest: runFiles(tamperDir).marker.manifest, manifest_sha256: runFiles(tamperDir).marker.manifest_sha256 }))
refused(() => readRun(tamperDir), 'no_marker', /not one this library wrote/)
fresh()
const mPath = runFiles(tamperDir).manifestPath
fs.writeFileSync(mPath, fs.readFileSync(mPath, 'utf8').replace(AFTER, 'c'.repeat(40)))
refused(() => readRun(tamperDir), 'manifest_mismatch', /run marker/)
refused(() => recordPictures({ dir: tamperDir, tool: 'web-capture', pictures: [web('more', AFTER)] }), 'manifest_mismatch')
removeScratchDir(tamperDir)
assert.equal(recordPictures({ dir: tamperDir, tool: 'web-capture', pictures: [web('more', AFTER)] }).pictures.length, 1, 'a broken folder is removed and the capture starts over')
fresh()
fs.rmSync(runFiles(tamperDir).manifestPath)
refused(() => readRun(tamperDir), 'manifest_mismatch')
// Hand edits that recompute the marker are still held to the rules.
for (const [why, change, message] of [
  ['a source off the list', m2 => { m2.pictures[0].source = 'production' }, /breaks the rules/],
  ['a file outside the folder', m2 => { m2.pictures[0].file = '../../../outside.png' }, /breaks the rules/],
  ['an entry not marked practice data', m2 => { m2.pictures[0].practice_data = false }, /breaks the rules/],
  ['a manifest not marked practice data', m2 => { m2.practice_data = false }, /practice data/],
  ['two entries with one name', m2 => { m2.pictures.push({ ...m2.pictures[0], name: 'SHOT' }) }, /breaks the rules/],
  ['an impossible clock', m2 => { m2.pictures[0].clock = '2026-02-31T10:00:00Z' }, /clock/],
]) {
  fresh()
  forge(change)
  refused(() => readRun(tamperDir), 'manifest_mismatch', message)
}
fresh()
fs.writeFileSync(shotFile, p.png)
refused(() => readRun(tamperDir), 'hash_mismatch')
fresh()
fs.rmSync(shotFile)
refused(() => readRun(tamperDir), 'hash_mismatch')
fresh()
// A file that never went through the cleaner, with a manifest and marker forged to match it.
const rawName = `shot.${hex(dirty).slice(0, 16)}.png`
fs.writeFileSync(path.join(tamperDir, rawName), dirty)
forge(m2 => Object.assign(m2.pictures[0], { file: rawName, sha256: hex(dirty) }))
refused(() => readRun(tamperDir), 'not_clean')
const noRun = openScratchDir({ repo: 'demo-app', issue: 'DEMO-11' })
fs.writeFileSync(path.join(noRun, 'loose.png'), good)
refused(() => readRun(noRun), 'no_marker', /capture tool/)
refused(() => readRun(mk('outside-run', 'demo-app', 'DEMO-1')), 'outside_scratch')

// ---------- no command cleans or labels a file on its own ----------

for (const f of fs.readdirSync(LIB)) {
  const src = fs.readFileSync(path.join(LIB, f), 'utf8')
  assert.ok(!src.startsWith('#!'), `${f} is a library, not a command`)
  assert.ok(!src.includes('process.argv'), `${f} reads no command line`)
}
const loose = path.join(mk('loose'), 'shot.png')
fs.writeFileSync(loose, dirty)
const tmpL = mk('tmpL')
for (const f of ['png.mjs', 'scratch.mjs', 'manifest.mjs']) {
  const r = spawnSync(process.execPath, [path.join(LIB, f), loose], { encoding: 'utf8', env: { ...process.env, TMPDIR: tmpL } })
  assert.equal(r.status, 0, r.stderr)
  assert.equal(r.stdout + r.stderr, '', `running ${f} does nothing`)
}
assert.ok(fs.readFileSync(loose).equals(dirty), 'the file is left as it was')
assert.deepEqual(fs.readdirSync(path.dirname(loose)), ['shot.png'], 'no manifest or marker appears beside it')
assert.deepEqual(fs.readdirSync(tmpL), [], 'no scratch folder is made')

console.log('pictures-lib: all checks passed')
NODE
