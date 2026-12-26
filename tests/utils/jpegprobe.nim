## Shared decoder checks for arbitrary input and generated pictures.

import std/assertions
import nimJPEGio
import ./[pitchrows, rowread]

const Blank = 0x3C'u8 ## what the buffer holds before a decode

type Decoded = object
  result: JpegResult
  pixels: seq[byte]

func packedSize(info: JpegInfo, opts: JpegOptions): int =
  outputSize(info, packed(opts))

proc drawStride*(data: openArray[byte], opts: JpegOptions, draw: int): int =
  ## A stride for the rows of `data`: often packed or a little longer, seldom too short
  ## or as long as can be. It follows the row, so that the buffer stays small.
  let
    info = peekJpeg(data, packed(opts)).info
    rowBytes = outputWidth(info, opts.scale) * outputChannels(info, opts.output)
  case draw and 15
  of 0 .. 5:
    result = 0
  of 6:
    result = rowBytes - 1
  of 7:
    result = high(int)
  else:
    result = rowBytes + (draw and 7) * 3

proc peekSize(
    data: openArray[byte], opts: JpegOptions
): (JpegResult, int) {.raises: [].} =
  let header = peekJpeg(data, opts)
  var size = 0
  if header.ok:
    size = outputSize(header.info, opts)
    doAssert packedSize(header.info, opts) in 1 .. opts.maxSamples
    doAssert size > 0 or opts.stride != 0, "no size for packed rows"
  result = (header, size)

proc decodeGuarded(
    dec: var JpegDecoder,
    data: openArray[byte],
    tables: JpegTables,
    opts: JpegOptions,
    size: int,
): Decoded {.raises: [].} =
  ## Decode into a slice of `size` blank bytes and check both of its edges.
  const Guard = 64
  var buf = newSeq[byte](size + 2 * Guard)
  for b in buf.mitems:
    b = Blank
  for i in 0 ..< Guard:
    buf[i] = 0xA5
    buf[Guard + size + i] = 0x5A
  let decoded =
    decodeJpeg(dec, data, tables, buf.toOpenArray(Guard, Guard + size - 1), opts)
  for i in 0 ..< Guard:
    doAssert buf[i] == 0xA5, "wrote before the buffer"
    doAssert buf[Guard + size + i] == 0x5A, "wrote past the buffer"
  doAssert decoded.written in 0 .. size
  doAssert decoded.mcus in 0 .. decoded.mcusTotal, "more good MCUs than MCUs"
  result = Decoded(result: decoded, pixels: buf[Guard ..< Guard + size])

proc checkAgainstFull(
    reduced: JpegResult, data: openArray[byte], tables: JpegTables, opts: JpegOptions
) {.raises: [].} =
  ## The scale changes neither the outcome nor the MCU counts, limits aside.
  var fullOpts = opts
  fullOpts.scale = jscFull
  fullOpts = packed(fullOpts) # the stride was made for the reduced rows
  let (_, size) = peekSize(data, fullOpts)
  var dec: JpegDecoder
  let full = decodeGuarded(dec, data, tables, fullOpts, size).result
  if full.status != jsTooLarge and reduced.status != jsTooLarge:
    doAssert reduced.status == full.status, "status differs from full size"
    doAssert reduced.mcus == full.mcus, "mcus differs from full size"
    doAssert reduced.mcusTotal == full.mcusTotal, "mcusTotal differs from full size"

proc checkPlaced(
    decoded: Decoded, data: openArray[byte], tables: JpegTables, opts: JpegOptions
) {.raises: [].} =
  ## The rows are those of a packed decode, and every other byte is still blank.
  let size = decoded.result.written
  var expected = newSeq[byte](0)
  if size > 0:
    var dec: JpegDecoder
    let rows = decodeGuarded(dec, data, tables, packed(opts), size)
    doAssert rows.result == decoded.result,
      "the stride or the order changed the outcome"
    let height = outputHeight(decoded.result.info, opts.scale)
    expected = placedRows(
      rows.pixels,
      size div height,
      opts.stride,
      decoded.pixels.len,
      opts.bottomUp,
      Blank,
    )
  else:
    expected = placedRows([], 1, 0, decoded.pixels.len, false, Blank)
  doAssert decoded.pixels == expected, "a wrong row, or a byte written beside the rows"

proc checkSegments(data: openArray[byte]) {.raises: [].} =
  var last = 1
  for s in jpegSegments(data):
    doAssert s.whole.a > last, "JPEG segments overlap or are out of order"
    doAssert s.whole.b in s.whole.a .. data.high, "whole segment is outside the stream"
    doAssert s.body.a in s.whole.a + 2 .. s.whole.b + 1 and s.body.b == s.whole.b,
      "body is outside its segment"
    last = s.whole.b

proc checkIccProfile(data: openArray[byte]) {.raises: [].} =
  var dst = @[0x5A'u8]
  let status = readIccProfile(data, dst)
  doAssert dst.len >= 1 and dst[0] == 0x5A, "the profile overwrote what dst held"
  doAssert (status == jsOk) == (dst.len > 1), "dst and the status disagree"
  doAssert dst.len - 1 <= data.len, "the profile is longer than the stream"

proc probe*(
    dec: var JpegDecoder,
    data: openArray[byte],
    opts: JpegOptions,
    tables = JpegTables(),
    shortBy = 0,
): tuple[status: JpegStatus, written: int] {.raises: [].} =
  ## Check one decode with the reused `dec` against the peek, a fresh decoder,
  ## a packed decode and, at a reduced scale, the full-size decode. Returns the status and the
  ## number of samples written.
  checkSegments(data)
  checkIccProfile(data)
  let (header, needed) = peekSize(data, opts)
  let size = max(0, needed - shortBy)
  let reused = decodeGuarded(dec, data, tables, opts, size)
  var freshDec: JpegDecoder
  let fresh = decodeGuarded(freshDec, data, tables, opts, size)
  doAssert reused.result == fresh.result and reused.pixels == fresh.pixels,
    "a reused decoder differs from a fresh one"
  let decoded = reused.result
  doAssert decoded.written == 0 or decoded.written == packedSize(decoded.info, opts)
  if decoded.written == 0 or opts.stride != 0 or opts.bottomUp:
    checkPlaced(reused, data, tables, opts)
  doAssert not decoded.ok or decoded.written > 0
  if header.ok:
    doAssert decoded.status notin {jsTooLarge, jsBadColour, jsBadSize},
      "refused after an accepting peek"
    doAssert shortBy > 0 or needed == 0 or decoded.status != jsBufferSize,
      "the peeked size is too small"
    if decoded.written > 0:
      let (peeked, read) = (header.info, decoded.info)
      doAssert peeked.density == read.density and peeked.exif == read.exif and
        peeked.exifDensity == read.exifDensity and peeked.orientation == read.orientation and
        peeked.icc == read.icc and peeked.xmp == read.xmp, "metadata differs from peek"
  if opts.scale != jscFull and shortBy == 0 and
      decoded.status notin {jsBadSize, jsBufferSize}:
    checkAgainstFull(decoded, data, tables, opts)
  if opts.fillGuesses:
    var shown = opts
    shown.fillGuesses = false
    let other = decodeGuarded(dec, data, tables, shown, size).result
    doAssert other.status == decoded.status and other.mcus == decoded.mcus,
      "fillGuesses changes the status or the count"
  result = (decoded.status, decoded.written)

proc probeRows*(
    rows: var JpegRows,
    data: openArray[byte],
    opts: JpegOptions,
    tables: JpegTables,
    draw: int,
): int {.raises: [].} =
  ## Read the picture a few rows at a time, in batches made from `draw`, with the reused
  ## `rows`, and check every call against one decode of the whole. Returns the number of
  ## samples written.
  var batches: array[5, int]
  for i, count in batches.mpairs:
    count = 1 + (draw shr (4 * i) and 15) * (if i == 4: 5 else: 1)
  let whole = wholePicture(data, tables, opts)
  checkByRows(rows, data, tables, opts, whole, batches, "by rows")
  result = whole.result.written

func hashOf(data: openArray[byte]): uint32 =
  ## FNV-1a.
  result = 2166136261'u32
  for b in data:
    result = (result xor uint32(b)) * 16777619'u32

func optionsOf(hash: uint32): JpegOptions =
  ## Options drawn from the input's hash, so that a finding replays from its file.
  ## The limits are mostly generous, else few inputs would reach the scans.
  JpegOptions(
    output: JpegOutput((hash shr 2) mod uint32(ord(high(JpegOutput)) + 1)),
    fancy: (hash and (1'u32 shl 8)) == 0,
    maxSamples: [1 shl 10, 1 shl 16, 1 shl 20, 1 shl 20][(hash shr 9) and 3],
    maxSourceBlocks:
      [8, 256, JpegOptions().maxSourceBlocks, 1 shl 22][(hash shr 11) and 3],
    bottomUp: (hash and (1'u32 shl 13)) != 0,
    fillGuesses: (hash and (1'u32 shl 31)) != 0,
  )

proc exercise*(data: openArray[byte]) {.raises: [].} =
  ## Try the bytes as an image at every scale, by rows at one of them, and as a stream of
  ## shared tables.
  var dec: JpegDecoder
  var tables: JpegTables
  discard readJpegTables(data, tables)
  let hash = hashOf(data)
  var opts = optionsOf(hash)
  # The first scale varies too, so the reused decoder sees every order of sizes.
  for i in 0 .. 3:
    opts.scale = JpegScale((uint32(i) + hash) and 3)
    opts.stride = drawStride(data, opts, int(hash shr 14) + i)
    discard probe(dec, data, opts)
  discard probe(dec, data, opts, shortBy = 1)
  var rows: JpegRows
  discard probeRows(rows, data, opts, JpegTables(), int(hash shr 8))
