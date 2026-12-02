// Picture files: clean a PNG down to its image, hash it, and refuse anything that is not a
// small, whole PNG. Pure: bytes in, bytes out. It writes nothing. The only caller that saves
// a picture is manifest.mjs, which a capture tool calls (Picture taking plan, D10).
//
// Kept: the header (IHDR), the palette of a palette image (PLTE), transparency (tRNS) and the
// pixel data (IDAT). Dropped: every other chunk (text, time, EXIF, colour profile, a suggested
// palette on a full-colour image, ...) and every byte after IEND. The pixel data is inflated
// and deflated again into one IDAT: zlib ignores bytes after the end of its stream, so an IDAT
// copied as is could carry hidden bytes. Each row keeps its filter, so the pixels are the same.
// Because the pixels stay the same, a few bytes no viewer sees stay too: the colour under fully
// transparent pixels, row padding bits, the filter choice and unused palette entries (MCR-5219).
//
// Error codes: not_png, broken_png, file_too_large, image_too_large.

import crypto from 'node:crypto'
import zlib from 'node:zlib'

export const MAX_BYTES = 8 * 1024 * 1024
export const MAX_SIDE = 4000

const SIGNATURE = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10])
// Colour type → channels and the bit depths the PNG standard allows for it.
const COLOUR = { 0: [1, [1, 2, 4, 8, 16]], 2: [3, [8, 16]], 3: [1, [1, 2, 4, 8]], 4: [2, [8, 16]], 6: [4, [8, 16]] }
const PALETTE = 3
// Adam7 passes: first column, first row, column step, row step.
const ADAM7 = [[0, 0, 8, 8], [4, 0, 8, 8], [0, 4, 4, 8], [2, 0, 4, 4], [0, 2, 2, 4], [1, 0, 2, 2], [0, 1, 1, 2]]

const refuse = (code, message) => Object.assign(new Error(message), { code })
const broken = why => refuse('broken_png', `broken PNG: ${why}`)

export function sha256(buf) {
  return crypto.createHash('sha256').update(buf).digest('hex')
}

function chunk(type, data) {
  const out = Buffer.alloc(12 + data.length)
  out.writeUInt32BE(data.length, 0)
  out.write(type, 4, 'latin1')
  data.copy(out, 8)
  out.writeUInt32BE(zlib.crc32(out.subarray(4, 8 + data.length)), 8 + data.length)
  return out
}

// Every chunk up to and including the first IEND, and where IEND ends.
function readChunks(buf) {
  const chunks = []
  let at = SIGNATURE.length
  for (;;) {
    if (at + 12 > buf.length) throw broken('it ends before its IEND chunk')
    const length = buf.readUInt32BE(at)
    const type = buf.toString('latin1', at + 4, at + 8)
    if (!/^[A-Za-z]{4}$/.test(type)) throw broken('a chunk type is not four letters')
    if (length > 0x7fffffff || at + 12 + length > buf.length) throw broken(`the ${type} chunk runs past the end of the file`)
    if (zlib.crc32(buf.subarray(at + 4, at + 8 + length)) !== buf.readUInt32BE(at + 8 + length))
      throw broken(`the ${type} chunk's checksum is wrong`)
    chunks.push({ type, data: buf.subarray(at + 8, at + 8 + length) })
    at += 12 + length
    if (type === 'IEND') return { chunks, end: at }
  }
}

function readHeader(data) {
  if (data.length !== 13) throw broken('its IHDR chunk is not 13 bytes')
  const width = data.readUInt32BE(0)
  const height = data.readUInt32BE(4)
  const [depth, colour, compression, filter, interlace] = data.subarray(8)
  if (!width || !height) throw broken('its width or height is zero')
  if (width > MAX_SIDE || height > MAX_SIDE)
    throw refuse('image_too_large', `image is ${width}x${height} pixels, over the limit of ${MAX_SIDE} on a side`)
  const spec = COLOUR[colour]
  if (!spec || !spec[1].includes(depth)) throw broken(`bit depth ${depth} with colour type ${colour} is not a PNG format`)
  if (compression !== 0 || filter !== 0) throw broken('it names an unknown compression or filter method')
  if (interlace > 1) throw broken('it names an unknown interlace method')
  return { width, height, depth, colour, interlace, channels: spec[0] }
}

// Width and height of each pass that holds pixels: the whole image, or the Adam7 passes.
function passes({ width, height, interlace }) {
  if (!interlace) return [[width, height]]
  return ADAM7.map(([x0, y0, dx, dy]) => [Math.ceil((width - x0) / dx), Math.ceil((height - y0) / dy)])
    .filter(([w, h]) => w > 0 && h > 0)
}

const rowBytes = (w, { channels, depth }) => Math.ceil((w * channels * depth) / 8)

// Checks the pixel data inflates to exactly the size the header gives, row filters included,
// and that each row's filter is one of the five PNG filters. Returns the filtered rows and how
// many compressed bytes the zlib stream used (fewer than given means bytes after its end).
function readPixels(idat, head) {
  const layout = passes(head)
  const expected = layout.reduce((sum, [w, h]) => sum + (1 + rowBytes(w, head)) * h, 0)
  let result = null
  try {
    result = zlib.inflateSync(idat, { maxOutputLength: expected, info: true })
  } catch {
    // Not zlib, cut short, a bad checksum, or more pixel data than the header allows.
  }
  const raw = result?.buffer
  if (!raw || raw.length !== expected) throw broken('its image data does not decompress to the size its header gives')
  let at = 0
  for (const [w, h] of layout) {
    const stride = 1 + rowBytes(w, head)
    for (let y = 0; y < h; y++, at += stride) if (raw[at] > 4) throw broken('a row has an unknown filter type')
  }
  return { raw, used: result.engine.bytesWritten }
}

// Reads and checks a whole PNG. Throws on anything the cleaner refuses.
function parse(input) {
  if (!(input instanceof Uint8Array)) throw refuse('not_png', "not a PNG: expected the file's bytes")
  const buf = Buffer.from(input.buffer, input.byteOffset, input.byteLength)
  if (buf.length > MAX_BYTES) throw refuse('file_too_large', `file is ${buf.length} bytes, over the limit of ${MAX_BYTES}`)
  if (buf.length < SIGNATURE.length || !buf.subarray(0, SIGNATURE.length).equals(SIGNATURE))
    throw refuse('not_png', 'not a PNG: the file does not start with the PNG signature')

  const { chunks, end } = readChunks(buf)
  if (chunks[0].type !== 'IHDR') throw broken('the first chunk is not IHDR')
  const head = readHeader(chunks[0].data)
  if (chunks.at(-1).data.length) throw broken('its IEND chunk is not empty')

  let plte = null
  let trns = null
  const idat = []
  let idatEnded = false
  for (const { type, data } of chunks.slice(1, -1)) {
    if (type === 'IDAT') {
      if (idatEnded) throw broken('its IDAT chunks are not consecutive')
      idat.push(data)
      continue
    }
    if (idat.length) idatEnded = true
    if (type === 'IHDR') throw broken('it has a second IHDR chunk')
    if (type === 'PLTE') {
      if (plte) throw broken('it has two PLTE chunks')
      if (trns || idat.length) throw broken('its PLTE chunk comes after tRNS or the image data')
      plte = data
    } else if (type === 'tRNS') {
      if (trns) throw broken('it has two tRNS chunks')
      if (idat.length) throw broken('its tRNS chunk comes after the image data')
      trns = data
    } else if (!(type.charCodeAt(0) & 0x20)) {
      throw broken(`it has an unknown critical chunk ${type}`)
    }
    // Any other chunk is ancillary: text, time, EXIF, colour profile and the rest. Dropped.
  }

  if (head.colour === PALETTE && !plte) throw broken('a palette image has no PLTE chunk')
  if ((head.colour === 0 || head.colour === 4) && plte) throw broken('a grey image has a PLTE chunk')
  if (plte) {
    const entries = plte.length / 3
    if (!Number.isInteger(entries) || entries < 1 || entries > (head.colour === PALETTE ? 2 ** head.depth : 256))
      throw broken('its PLTE chunk has a bad length')
  }
  if (trns) {
    const fits = { 0: trns.length === 2, 2: trns.length === 6, 3: plte && trns.length <= plte.length / 3 }[head.colour]
    if (!fits) throw broken(`its tRNS chunk does not fit colour type ${head.colour}`)
  }
  if (!idat.length) throw broken('it has no image data')
  const { raw, used } = readPixels(Buffer.concat(idat), head)
  return { buf, end, head, header: chunks[0].data, plte: head.colour === PALETTE ? plte : null, trns, idat, raw, used, types: chunks.map(c => c.type) }
}

// A hash of what the picture shows: header, palette, transparency and the rows as stored.
// Unlike the file's hash it does not change with the zlib build that compressed the file.
function pixelsHash({ header, plte, trns, raw }) {
  const hash = crypto.createHash('sha256')
  for (const part of [header, plte, trns, raw]) {
    const len = Buffer.alloc(4)
    len.writeUInt32BE(part ? part.length : 0)
    hash.update(len)
    if (part) hash.update(part)
  }
  return hash.digest('hex')
}

// Cleans one PNG. Takes the file's bytes and returns the cleaned file with its hashes:
// { png, sha256, pixelsSha256, width, height }.
export function cleanPng(input) {
  const p = parse(input)
  const parts = [SIGNATURE, chunk('IHDR', p.header)]
  if (p.plte) parts.push(chunk('PLTE', p.plte))
  if (p.trns) parts.push(chunk('tRNS', p.trns))
  parts.push(chunk('IDAT', zlib.deflateSync(p.raw)), chunk('IEND', Buffer.alloc(0)))
  const png = Buffer.concat(parts)
  if (png.length > MAX_BYTES) throw refuse('file_too_large', `cleaned file is ${png.length} bytes, over the limit of ${MAX_BYTES}`)
  return { png, sha256: sha256(png), pixelsSha256: pixelsHash(p), width: p.head.width, height: p.head.height }
}

// True only for bytes in the shape cleanPng writes: the kept chunks in order, one IDAT whose
// zlib stream fills it exactly, and nothing after IEND. The attach uses it to refuse a file
// that never went through the cleaner.
export function isCleanPng(input) {
  let p
  try {
    p = parse(input)
  } catch {
    return false
  }
  const shape = ['IHDR', ...(p.plte ? ['PLTE'] : []), ...(p.trns ? ['tRNS'] : []), 'IDAT', 'IEND']
  return p.end === p.buf.length && p.idat.length === 1 && p.used === p.idat[0].length && p.types.join() === shape.join()
}
