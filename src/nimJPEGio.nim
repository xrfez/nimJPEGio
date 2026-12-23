## Decodes 8-bit sequential and progressive JPEG streams into caller-owned buffers.
## Use `peekJpeg` and `outputSize` to size the buffer before calling `decodeJpeg`.
##
## What is decoded
## ===============
## * Sequential Huffman coding, 8-bit samples: baseline (SOF0) and extended
##   sequential (SOF1, which may use four tables of each kind and 16-bit
##   quantisation tables).
## * Progressive Huffman coding (SOF2), 8-bit: any scan script that the standard
##   allows (T.81 Annex G): DC and AC scans, spectral selection, successive
##   approximation (first and refinement scans, with end-of-band runs and the
##   correction bits), interleaved DC scans, restart intervals. The coefficients
##   of the whole picture are kept until the last scan, then transformed once.
## * 1, 3 or 4 components with sampling factors 1..4 in each direction (4:4:4,
##   4:2:2, 4:2:0, 4:1:1 and unusual ones; ratios that are not whole numbers
##   are decoded by replication but were not compared with another decoder);
##   interleaved and non-interleaved scans, in any number of scans.
## * DQT (8- and 16-bit entries), DHT, DRI and restart markers, fill bytes,
##   byte stuffing; APPn and COM segments are skipped. The JFIF segment and
##   the Adobe segment (its transform byte) are read for the colour model.
## * Tables from a separate stream (`readJpegTables`): a TIFF's JPEGTables tag
##   or a PDF's shared tables are read once and the many image streams that go
##   with them decode against them; tables inside an image stream override.
##
## What is refused, each with its own status
## =========================================
## arithmetic coding, lossless, hierarchical (differential) frames, precision other than 8 bits
## (such as 12-bit), a frame height of zero that a DNL marker would define, and any
## component count other than 1, 3 or 4.
##
## Progressive scan scripts
## ========================
## A scan header that the standard forbids is refused with `jsBadScan`, and what the
## scans before it gave is the picture: a DC scan (Ss 0) has Se 0 and may have several
## components, an AC scan has exactly one; Ss <= Se <= 63; Ah and Al are at most 13 and
## a refinement has Al = Ah - 1. Each coefficient of each component is sent once (Ah 0,
## which must not have been sent before) and then refined one bit at a time, each scan
## of a bit following the one of the bit above it; a scan that repeats, overlaps,
## skips a bit or refines what was never sent is refused (a corrupt file may therefore
## show less than a decoder that only warns would show). Together with a limit of
## `JpegOptions.maxScans` scans (default `MaxProgressiveScans`, 500; a caller may lower
## it), this bounds the time: the worst work is `maxScans` passes over the picture, whatever
## the stream says (a scan sent 500 times is refused at its second sending). The first scan of a component needs its quantisation table (it is the table
## as first used that dequantises the whole component), and a scan needs the Huffman
## tables it uses at its own place in the stream (tables may be defined again between
## scans). A block whose DC has been decoded counts as good; the AC data refine it.
## A script need not send everything: when whole scans are followed by the end of image
## and the DC of every component was sent, the status is `jsOk`, and `JpegInfo.incomplete`
## says that the script ended before every coefficient reached its last bit (the picture
## is then coarser; libjpeg's block smoothing of such pictures is not done). A stream that
## ends inside a scan, or with no end of image after its last scan, or before the DC of a
## component, or that is damaged, is decoded as it stands with status `jsTruncated` (or
## `jsDamaged`) and `mcus` counting the MCUs with their DC; a block that the cut falls
## inside keeps what the scans before gave it.
##
## Hostile input
## =============
## Nothing here raises and nothing allocates by an unchecked number. The caller
## sets the largest width, height and sample count (`JpegOptions`); a frame
## above them is refused before any allocation (a 140-byte stream that claims
## 16384 x 16384 is refused by the default limits at its frame header). Every
## index and size is tested by an ordinary `if`, so a `-d:danger` build is as
## safe as a debug build, with these exceptions: the bit reader, the block
## decoders (sequential and progressive), the inverse DCT and the row kernels (upsampling, colour
## conversion, packing) run with the compiler's overflow and bounds checks off.
## They are safe because of invariants stated at each of them (the lengths of
## the rows are tested before the loop, the table indices are masked or tested,
## the arithmetic is on 64-bit values, or on 32-bit ones within the limit proved at
## `FastIdctLimit`), and `-d:jpegChecked` turns
## the checks back on in debug and release builds.
## The indexing of the per-block `done` flags, the per-MCU validity flags and
## the planes by block coordinates (in the scan and in the output stage) is
## not tested by an `if` of its own: it is correct by construction from the
## frame geometry (the grids are sized from it) and is checked by the compiler
## in debug and release builds; only `-d:danger` leaves it unchecked.
##
## The caller supplies `outputSize` bytes. Component planes are padded to whole
## MCUs and together may use up to twice `maxSamples` bytes plus 4 MiB.
## Progressive decoding also needs two bytes per padded sample for coefficients.
## A reusable `JpegDecoder` retains its workspace until reset with `JpegDecoder()`
## or dropped. It keeps no reference to the input. Use a separate decoder per thread.
##
## A damaged scan is not all lost: the MCUs decoded before the damage are
## kept (for a progressive stream, see the scan scripts above), the rest of the
## picture is filled with `JpegOptions.fill`, and the status says what went wrong
## (`jsDamaged` or `jsTruncated`) with the count of MCUs that are good in
## `JpegResult.mcus`. The buffer is then fully written and valid as a picture. The contract for such a picture: a good MCU never
## depends on data that was not decoded (its output is bit-identical whatever
## the decoder's memory held before: zeros or another picture); components
## at full size are exact in good MCUs; chroma is exact except for the samples
## whose upsampling filter would reach a block that was not decoded, which are
## computed with edge replication, as at the border of the picture.
##
## Output
## ======
## `decodeJpeg` writes interleaved 8-bit samples, row after row, into a buffer
## the caller owns: the components as stored (`joStored`, chroma upsampled to
## full size, no colour conversion), grey, RGB, RGBA (alpha 255) or CMYK.
## In a partly decoded picture the alpha of the filled MCUs is
## `JpegOptions.fillAlpha` (0, transparent, by default).
##
## Colour: the caller may state the colour model (TIFF and PDF say it
## themselves) or leave `jcDefault`, which uses the rule of libjpeg and the
## Adobe note: with three components a JFIF segment means YCbCr; else an Adobe
## segment with transform 0 means RGB, otherwise YCbCr; with no marker they are
## YCbCr unless their ids are the letters 'R', 'G', 'B' (then RGB). With four
## components (JFIF is ignored) no Adobe segment means CMYK, Adobe transform 0
## CMYK and any other transform YCCK.
##
## CMYK from Adobe-marked files is stored inverted: 255 means no
## ink. `JpegInfo.inverted` says so, `joStored` and `joCmyk` give the samples
## as stored (a caller who wants ink amounts computes `255 - v`), and the
## conversion to grey or RGB takes it into account. Without the Adobe segment
## the samples are taken as ink amounts. A caller that knows better (a TIFF
## never inverts, a PDF has its own rules) states it in `JpegOptions.inverted`;
## `JpegInfo.inverted` always reports only what the markers say. The conversion is the simple
## `R = (1 - C)(1 - K)` (likewise G and B) and is approximate: it knows nothing
## of inks or profiles. YCCK is converted to CMYK as libjpeg does (the YCC part
## to RGB, then C, M, Y = 255 minus R, G, B, K unchanged).
##
## The inverse DCT is the integer "accurate" form with 13-bit constants (the
## factorisation uses 12 multiplications and the
## constants are the cosines of the factorisation times 2^13), exact to the
## standard's tolerance for 8-bit data. Chroma is upsampled with the triangle
## filter ("fancy") for 2:1 horizontally with 1:1 or 2:1 vertically (and 1:1
## horizontally with 2:1 vertically), and by replication for every other
## ratio; `JpegOptions.fancy = false` replicates everywhere. YCbCr to RGB uses
## the JFIF equations in 16-bit fixed point.

import std/endians

{.push raises: [].}

const
  MaxProgressiveScans* = 500
    ## The default of `JpegOptions.maxScans`: the most scans a progressive stream may have
    ## (libjpeg's default script has 10 for colour and 6 for grey, a script that splits
    ## the bands and the bits finely a few hundred); the next one is refused with `jsBadScan`.
  FastBits = 9
  Zigzag = [
    0'u8, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48,
    41, 34, 27, 20, 13, 6, 7, 14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15,
    23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
  ]

type Huff = object
  valid: bool
  fast: array[1 shl FastBits, uint16] ## length shl 8 or symbol; 0: longer than FastBits
  fastAc: array[1 shl FastBits, int32]
    ## for an AC table: the code and its value bits together when they fit in FastBits,
    ## as `value shl 8 or run shl 4 or bits taken` (the value already extended, never 0);
    ## 0: the general path
  maxcode: array[17, int32] ## last code of each length, -1 when none
  mincode: array[17, int32]
  valptr: array[17, int32]
  vals: array[256, uint8]
  nvals: int

type
  JpegStatus* = enum
    jsOk ## the whole picture decoded
    jsDamaged ## the scan data is invalid after `JpegResult.mcus` good MCUs
    jsTruncated ## the data ends before the picture is complete
    jsNotJpeg ## the data does not start with an SOI marker
    jsBadMarker ## a marker, a segment length or an order of segments is invalid
    jsBadFrame ## the frame header is invalid (a zero width, duplicate ids, ...)
    jsBadTable ## a DQT or DHT segment is invalid (over-subscribed codes, a bad length)
    jsMissingTable ## a scan names a quantisation or Huffman table that was never defined
    jsBadScan
      ## a scan header names a missing or repeated component or too many blocks, or
      ## (progressive) breaks the scan script rules or is beyond the scan limit
    jsNoScan ## the stream ends before any scan
    jsNoFrame ## the stream ends, or a scan starts, before a frame header
    jsArithmetic ## arithmetic coding: not supported
    jsLossless ## lossless coding: not supported
    jsHierarchical ## a hierarchical or differential frame: not supported
    jsPrecision ## a sample precision other than 8 bits
    jsDnl ## the frame height is zero (defined by a DNL marker): not supported
    jsComponents ## a component count other than 1, 3 or 4
    jsBadSampling ## a sampling factor outside 1..4
    jsTooLarge ## the frame is above the caller's width, height or sample limit
    jsBufferSize ## the caller's buffer is smaller than the picture
    jsBadColour ## the stated colour model or output does not fit the components

  JpegColour* = enum
    jcDefault ## (an option only) use the default rule; never reported in `JpegInfo`
    jcGrey ## one component
    jcYCbCr ## three components, luma and two chroma
    jcRgb ## three components, red green blue
    jcCmyk ## four components, cyan magenta yellow black
    jcYcck ## four components, YCbCr of the CMY part and black

  JpegInverted* = enum
    jiAuto ## inverted when the stream has an Adobe segment (four components)
    jiYes ## the four components are stored as 255 minus the ink
    jiNo ## the four components are ink amounts

  JpegOutput* = enum
    joStored ## the components as stored: 1, 3 or 4 samples per pixel
    joGrey ## one sample per pixel
    joRgb ## three samples per pixel
    joRgba ## four samples per pixel, the last 255 (`fillAlpha` in filled MCUs)
    joCmyk ## four samples per pixel (CMYK or YCCK streams only), as stored

  JpegOptions* = object ## What to decode into and the limits that guard it.
    output*: JpegOutput = joStored ## the layout of the output samples
    colour*: JpegColour = jcDefault ## the colour model, or `jcDefault` for the rule
    maxWidth*: int = 65535 ## frames wider than this are refused (`jsTooLarge`)
    maxHeight*: int = 65535 ## frames higher than this are refused
    maxSamples*: int = 1 shl 26
      ## largest `width * height * components` accepted, and
      ## largest `width * height * output channels`
    fill*: byte = 0
      ## the value of every colour sample of an MCU that could not be decoded
    fillAlpha*: byte = 0 ## the alpha of such an MCU in `joRgba` (0: transparent)
    inverted*: JpegInverted = jiAuto
      ## whether four-component samples are stored inverted
    fancy*: bool = true ## triangle upsampling where it applies; false: replication
    maxScans*: int = MaxProgressiveScans
      ## most scans of a progressive stream (`jsBadScan` beyond)

  JpegInfo* = object ## What the headers say, without decoding the picture.
    width*, height*: int ## the picture's size in pixels
    components*: int ## 1, 3 or 4
    precision*: int ## bits per sample (8)
    hSamp*, vSamp*: array[4, int]
      ## sampling factors per component (first `components` used)
    ids*: array[4, int] ## component identifiers as in the frame header
    progressive*: bool ## the frame is progressive (SOF2)
    incomplete*: bool
      ## progressive, set by a decode: the script ended before every
      ## coefficient reached its last bit (a coarser picture)
    jfif*: bool ## a JFIF segment was seen
    adobe*: bool ## an Adobe APP14 segment was seen
    adobeTransform*: int ## its transform byte (0 when `adobe` is false)
    inverted*: bool
      ## the four components are stored inverted (CMYK with an Adobe segment)
    colour*: JpegColour ## the colour model by the default rule
    restartInterval*: int ## MCUs between restart markers (0: none) as far as read

  JpegResult* = object ## The outcome of a peek or a decode.
    status*: JpegStatus ## what stopped it, or no problem; `describe` words it
    info*: JpegInfo ## valid once the frame header has been read
    written*: int
      ## bytes of the buffer holding a picture (0: the buffer was not touched)
    mcus*: int ## MCUs decoded without a fault
    mcusTotal*: int ## MCUs in the picture

  JpegTables* = object
    ## Quantisation and Huffman tables, read from a tables-only stream or
    ## carried over from earlier. A default value holds no table.
    quant: array[4, array[64, uint16]] # in zigzag order
    hasQuant: array[4, bool]
    dc: array[4, Huff]
    ac: array[4, Huff]

type
  Comp = object
    id, h, v, tq: int
    cw, ch: int ## size of the component's own samples
    bw, bh: int ## its own block grid (non-interleaved scans)
    stride, rows: int ## the plane, padded to whole MCUs
    scanned: bool

  JpegDecoder* = object
    ## Scratch memory for decoding many pictures one after the other (tiles of
    ## a TIFF): the planes and row buffers are kept and grown as needed, so
    ## decodes after the first of a size allocate nothing. Use one per thread.
    tabs: JpegTables
    info: JpegInfo
    opts: JpegOptions
    pos: int
    sosA, sosB: int
    hasFrame, eoi, sawEoi, started: bool
    ri: int
    ncomp, hmax, vmax, mcusX, mcusY: int
    comps: array[4, Comp]
    planes: array[4, seq[byte]]
    done: array[4, seq[bool]]
    model: JpegColour
    peeking: bool
    inverted: bool
    rows: array[4, seq[byte]]
    xmaps: array[4, seq[int32]]
    valid, rowValid: seq[bool]
    coefs: array[4, seq[int16]] ## progressive: quantised coefficients, zigzag order
    coefAl: array[4, array[64, int8]]
      ## progressive: point transform reached, -1 none yet
    pquant: array[4, array[64, uint16]] ## progressive: quantisation tables as first used
    pquantSet: array[4, bool]
    scans: int ## progressive: scans accepted so far

  BitReader = object
    bits: uint64
    cnt, fake, pos: int
    stop, ended: bool
    code: int ## the marker that stopped the reader

# ------------------------------------------------------------------ small helpers

func be16(data: openArray[byte], p: int): int {.inline.} =
  (int(data[p]) shl 8) or int(data[p + 1])

func out8(v: int64): byte {.inline.} =
  ## A level-shifted sample: `v + 128` limited to 0..255.
  if v < -128:
    0'u8
  elif v > 127:
    255'u8
  else:
    byte(v + 128)

func clamp255(v: int): byte {.inline.} =
  if v < 0:
    0'u8
  elif v > 255:
    255'u8
  else:
    byte(v)

func div255(x: int): int {.inline.} =
  let t = x + 128
  (t + (t shr 8)) shr 8

func describe*(s: JpegStatus): string =
  ## A short phrase for a status, for a caller's message.
  case s
  of jsOk: "no problem"
  of jsDamaged: "the image data is damaged"
  of jsTruncated: "the image data ends too soon"
  of jsNotJpeg: "not a JPEG stream"
  of jsBadMarker: "a marker or segment is not valid"
  of jsBadFrame: "the frame header is not valid"
  of jsBadTable: "a quantisation or Huffman table is not valid"
  of jsMissingTable: "a table used by the image was never defined"
  of jsBadScan: "a scan header is not valid"
  of jsNoScan: "the stream has no image data"
  of jsNoFrame: "the stream has no frame header"
  of jsArithmetic: "arithmetic coding is not supported"
  of jsLossless: "lossless JPEG is not supported"
  of jsHierarchical: "hierarchical JPEG is not supported"
  of jsPrecision: "only 8-bit samples are supported"
  of jsDnl: "a frame height defined by a DNL marker is not supported"
  of jsComponents: "only 1, 3 or 4 components are supported"
  of jsBadSampling: "a sampling factor is not in 1..4"
  of jsTooLarge: "the picture is larger than the limits allow"
  of jsBufferSize: "the buffer is smaller than the picture"
  of jsBadColour: "the colour model or output does not fit the components"

func ok*(r: JpegResult): bool {.inline.} =
  ## True for `jsOk`, including a successful header peek or an incomplete progressive script.
  r.status == jsOk

func outputChannels*(info: JpegInfo, output: JpegOutput): int =
  ## Samples per pixel of `output` for this stream, 0 when the combination is
  ## impossible (`joCmyk` needs four components).
  case output
  of joStored:
    info.components
  of joGrey:
    1
  of joRgb:
    3
  of joRgba:
    4
  of joCmyk:
    if info.components == 4: 4 else: 0

func outputSize*(info: JpegInfo, output: JpegOutput): int =
  ## Bytes `decodeJpeg` needs for the picture in `output`, 0 when impossible
  ## or when the size does not fit an `int`.
  let ch = outputChannels(info, output)
  if ch == 0 or info.width <= 0 or info.height <= 0:
    result = 0
  else:
    let n = int64(info.width) * int64(info.height) * int64(ch)
    result =
      if n > int64(high(int)):
        0
      else:
        int(n)

# ------------------------------------------------------------------ Huffman tables

proc buildHuff(h: var Huff, counts: array[16, int], vals: openArray[byte]): bool =
  ## Canonical codes from the lengths; false when over-subscribed or when a
  ## length takes the all-ones code (T.81 C.2 reserves it).
  h = Huff()
  var code = 0
  var k = 0
  for l in 1 .. 16:
    let n = counts[l - 1]
    h.valptr[l] = int32(k)
    h.mincode[l] = int32(code)
    if n > 0:
      if code + n >= (1 shl l) or k + n > vals.len:
        return false
      h.maxcode[l] = int32(code + n - 1)
      if l <= FastBits:
        for i in 0 ..< n:
          let first = (code + i) shl (FastBits - l)
          let e = uint16((l shl 8) or int(vals[k + i]))
          for j in 0 ..< (1 shl (FastBits - l)):
            h.fast[first + j] = e
          let sym = int(vals[k + i])
          let sz = sym and 15
          if sz > 0 and l + sz <= FastBits:
            for j in 0 ..< (1 shl (FastBits - l)):
              let mag = (j shr (FastBits - l - sz)) and ((1 shl sz) - 1)
              let v =
                if mag < (1 shl (sz - 1)):
                  mag - (1 shl sz) + 1
                else:
                  mag
              h.fastAc[first + j] = int32((v shl 8) or ((sym shr 4) shl 4) or (l + sz))
    else:
      h.maxcode[l] = -1
    k += n
    code = (code + n) shl 1
  for i in 0 ..< k:
    h.vals[i] = vals[i]
  h.nvals = k
  h.valid = true
  result = true

proc parseDht(tabs: var JpegTables, data: openArray[byte], a, b: int): JpegStatus =
  var p = a
  result = jsOk
  while p < b and result == jsOk:
    if p + 17 > b:
      result = jsBadTable
    else:
      let tc = int(data[p]) shr 4
      let th = int(data[p]) and 15
      var counts: array[16, int]
      var total = 0
      for i in 0 ..< 16:
        counts[i] = int(data[p + 1 + i])
        total += counts[i]
      p += 17
      if tc > 1 or th > 3 or total > 256 or p + total > b:
        result = jsBadTable
      else:
        var okTable = false
        if tc == 0:
          okTable = buildHuff(tabs.dc[th], counts, data.toOpenArray(p, p + total - 1))
        else:
          okTable = buildHuff(tabs.ac[th], counts, data.toOpenArray(p, p + total - 1))
        if not okTable:
          result = jsBadTable
        p += total

proc parseDqt(tabs: var JpegTables, data: openArray[byte], a, b: int): JpegStatus =
  var p = a
  result = jsOk
  while p < b and result == jsOk:
    let pq = int(data[p]) shr 4
    let tq = int(data[p]) and 15
    inc p
    if pq > 1 or tq > 3 or p + 64 * (pq + 1) > b:
      result = jsBadTable
    else:
      for k in 0 ..< 64:
        if pq == 0:
          tabs.quant[tq][k] = uint16(data[p + k])
        else:
          tabs.quant[tq][k] = uint16(be16(data, p + 2 * k))
      tabs.hasQuant[tq] = true
      p += 64 * (pq + 1)

# ------------------------------------------------------------------ marker walking

proc nextMarker(data: openArray[byte], pos: var int): int =
  ## The code of the next marker (pos moves past it), -1 at the end of the data.
  var p = pos
  result = -1
  while p < data.len and result < 0:
    if data[p] == 0xFF:
      while p < data.len and data[p] == 0xFF:
        inc p
      if p < data.len:
        let m = int(data[p])
        inc p
        if m != 0:
          result = m
    else:
      inc p
  pos = p

func defaultColour(info: JpegInfo): JpegColour =
  case info.components
  of 1:
    result = jcGrey
  of 3:
    if info.jfif:
      result = jcYCbCr
    elif info.adobe:
      result = if info.adobeTransform == 0: jcRgb else: jcYCbCr
    elif info.ids[0] == int('R') and info.ids[1] == int('G') and info.ids[2] == int('B'):
      result = jcRgb
    else:
      result = jcYCbCr
  else:
    if not info.adobe or info.adobeTransform == 0:
      result = jcCmyk
    else:
      result = jcYcck

proc parseSof(
    d: var JpegDecoder, data: openArray[byte], a, b, marker: int
): JpegStatus =
  if d.hasFrame:
    return jsBadFrame
  if b - a < 6:
    return jsBadFrame
  let prec = int(data[a])
  let h = be16(data, a + 1)
  let w = be16(data, a + 3)
  let nf = int(data[a + 5])
  if prec != 8:
    return jsPrecision
  if h == 0:
    return jsDnl
  if w == 0:
    return jsBadFrame
  if nf != 1 and nf != 3 and nf != 4:
    return jsComponents
  if b - a != 6 + 3 * nf:
    return jsBadFrame
  d.info.width = w # reported even when the frame is refused, so a caller can say
  d.info.height = h # what the stream claimed
  d.info.components = nf
  if w > d.opts.maxWidth or h > d.opts.maxHeight or
      int64(w) * int64(h) * int64(nf) > int64(d.opts.maxSamples):
    return jsTooLarge
  var hmax = 1
  var vmax = 1
  for i in 0 ..< nf:
    let p = a + 6 + 3 * i
    let hs = int(data[p + 1]) shr 4
    let vs = int(data[p + 1]) and 15
    let tq = int(data[p + 2])
    if hs < 1 or hs > 4 or vs < 1 or vs > 4:
      return jsBadSampling
    if tq > 3:
      return jsBadFrame
    for j in 0 ..< i:
      if d.comps[j].id == int(data[p]):
        return jsBadFrame
    d.comps[i] = Comp(id: int(data[p]), h: hs, v: vs, tq: tq)
    d.info.ids[i] = int(data[p])
    d.info.hSamp[i] = hs
    d.info.vSamp[i] = vs
    hmax = max(hmax, hs)
    vmax = max(vmax, vs)
  d.ncomp = nf
  d.hmax = hmax
  d.vmax = vmax
  d.mcusX = (w + 8 * hmax - 1) div (8 * hmax)
  d.mcusY = (h + 8 * vmax - 1) div (8 * vmax)
  for i in 0 ..< nf:
    let c = addr d.comps[i]
    c.cw = (w * c.h + hmax - 1) div hmax
    c.ch = (h * c.v + vmax - 1) div vmax
    c.bw = (c.cw + 7) div 8
    c.bh = (c.ch + 7) div 8
    c.stride = d.mcusX * c.h * 8
    c.rows = d.mcusY * c.v * 8
  d.info.width = w
  d.info.height = h
  d.info.components = nf
  d.info.precision = 8
  d.info.progressive = marker == 0xC2
  d.hasFrame = true
  result = jsOk

proc finishInfo(d: var JpegDecoder) =
  d.info.inverted = d.info.components == 4 and d.info.adobe
  d.info.colour = defaultColour(d.info)
  d.info.restartInterval = d.ri

proc walk(d: var JpegDecoder, data: openArray[byte]): JpegStatus =
  ## Reads segments from `d.pos` up to a scan header (`d.sosA`..`d.sosB`), an end
  ## of image (`d.eoi`), or, when peeking, the frame header.
  result = jsOk
  var stop = false
  while not stop:
    let m = nextMarker(data, d.pos)
    if m < 0 or m == 0xD9:
      d.eoi = true
      d.sawEoi = m == 0xD9
      stop = true
    elif m == 0x01 or (m >= 0xD0 and m <= 0xD7):
      discard
    elif m == 0xD8:
      result = jsBadMarker
      stop = true
    elif d.pos + 2 > data.len:
      result = jsTruncated
      stop = true
    else:
      let len = be16(data, d.pos)
      let a = d.pos + 2
      let b = d.pos + len
      if len < 2:
        result = jsBadMarker
        stop = true
      elif b > data.len:
        result = jsTruncated
        stop = true
      else:
        d.pos = b
        case m
        of 0xC4:
          result = parseDht(d.tabs, data, a, b)
        of 0xDB:
          result = parseDqt(d.tabs, data, a, b)
        of 0xDD:
          if len != 4:
            result = jsBadMarker
          else:
            d.ri = be16(data, a)
        of 0xE0:
          if b - a >= 14 and data[a] == byte('J') and data[a + 1] == byte('F') and
              data[a + 2] == byte('I') and data[a + 3] == byte('F') and data[a + 4] == 0:
            d.info.jfif = true
        of 0xEE:
          if b - a >= 12 and data[a] == byte('A') and data[a + 1] == byte('d') and
              data[a + 2] == byte('o') and data[a + 3] == byte('b') and
              data[a + 4] == byte('e'):
            d.info.adobe = true
            d.info.adobeTransform = int(data[a + 11])
        of 0xC0, 0xC1, 0xC2:
          result = parseSof(d, data, a, b, m)
          if result == jsOk and d.peeking:
            stop = true
        of 0xC9, 0xCA, 0xCC:
          result = jsArithmetic
        of 0xC3, 0xCB:
          result = jsLossless
        of 0xC5, 0xC6, 0xC7, 0xCD, 0xCE, 0xCF, 0xDE, 0xDF:
          result = jsHierarchical
        of 0xDC:
          result = jsDnl
        of 0xC8, 0x02 .. 0xBF:
          result = jsBadMarker
        of 0xDA:
          if not d.hasFrame:
            result = jsNoFrame
          else:
            d.sosA = a
            d.sosB = b
            stop = true
        else:
          discard # APPn, COM, JPGn: skipped
        if result != jsOk:
          stop = true
  finishInfo(d)

# ------------------------------------------------------------------ bit reader

# The bit reader and the block decoder run without the compiler's overflow and bounds
# checks. `refill` leaves at least 57 bits, `readCoefBlock` asks for one when fewer
# than 32 remain, a symbol takes at most 16 and a value at most 15 of them; every table
# index is masked or tested (`idx < nvals`, `k <= 63`); the sums are of values below
# 2^40. `-d:jpegChecked` builds them with the checks on.
when not defined(jpegChecked):
  {.push overflowChecks: off, boundChecks: off.}

proc refill(r: var BitReader, data: openArray[byte]) =
  ## Adds whole bytes until at least 57 bits are held. Fast part: when the next 8 bytes
  ## hold no 0xFF (no marker, no stuffed zero), up to 7 of them are taken at once (they
  ## are the bytes the loop below would take one at a time; it only runs on a partial
  ## fill, or near a 0xFF or the end of the data).
  if not r.stop and r.cnt <= 56 and r.pos + 8 <= data.len:
    var w: uint64
    copyMem(addr w, addr data[r.pos], 8)
    bigEndian64(addr w, addr w)
    if (((not w) - 0x0101010101010101'u64) and w and 0x8080808080808080'u64) == 0:
      let n = min((64 - r.cnt) shr 3, 7)
      r.bits = (r.bits shl (8 * n)) or (w shr (64 - 8 * n))
      r.cnt += 8 * n
      r.pos += n
  while r.cnt <= 56:
    var b = 0
    if not r.stop:
      if r.pos >= data.len:
        r.stop = true
        r.ended = true
      else:
        let x = int(data[r.pos])
        if x != 0xFF:
          b = x
          inc r.pos
        else:
          var p = r.pos + 1
          while p < data.len and data[p] == 0xFF:
            inc p
          if p >= data.len:
            r.stop = true
            r.ended = true
            r.pos = data.len
          elif data[p] == 0:
            b = 0xFF
            r.pos = p + 1
          else:
            r.stop = true
            r.code = int(data[p])
            r.pos = p - 1
    if r.stop:
      r.fake += 8
    r.bits = (r.bits shl 8) or uint64(b)
    r.cnt += 8

proc decodeHuff(r: var BitReader, h: Huff, data: openArray[byte]): int {.inline.} =
  ## The next symbol, -1 for a bit pattern no code has.
  if r.cnt < 32:
    refill(r, data)
  let look = int((r.bits shr (r.cnt - FastBits)) and ((1'u64 shl FastBits) - 1))
  let e = int(h.fast[look])
  if e != 0:
    r.cnt -= e shr 8
    result = e and 255
  else:
    result = -1
    var l = FastBits + 1
    while l <= 16:
      let code = int((r.bits shr (r.cnt - l)) and ((1'u64 shl l) - 1))
      if code <= int(h.maxcode[l]):
        let idx = int(h.valptr[l]) + code - int(h.mincode[l])
        if idx >= 0 and idx < h.nvals:
          r.cnt -= l
          result = int(h.vals[idx])
        l = 17
      else:
        inc l

proc receiveExtend(r: var BitReader, n: int): int {.inline.} =
  ## `n` (1..15) bits as a signed value, T.81 F.2.2.1 (`n` is 0 for no bits).
  if n == 0:
    result = 0
  else:
    let v = int((r.bits shr (r.cnt - n)) and ((1'u64 shl n) - 1))
    r.cnt -= n
    result =
      if v < (1 shl (n - 1)):
        v - (1 shl n) + 1
      else:
        v

proc getBit(r: var BitReader, data: openArray[byte]): int {.inline.} =
  ## The next bit (zero bits past the end of the data, counted in `fake`).
  if r.cnt < 1:
    refill(r, data)
  r.cnt -= 1
  result = int((r.bits shr r.cnt) and 1)

proc getBits(r: var BitReader, n: int): int {.inline.} =
  ## `n` (0..15) bits as an unsigned value; the caller has made sure they are there.
  if n == 0:
    result = 0
  else:
    result = int((r.bits shr (r.cnt - n)) and ((1'u64 shl n) - 1))
    r.cnt -= n

when not defined(jpegChecked):
  {.pop.}

type RestartStep = enum
  rsOk
  rsEnded
  rsBad

proc syncRestart(r: var BitReader, data: openArray[byte], expect: int): RestartStep =
  ## Moves to the restart marker that must come next and past it.
  var p = r.pos
  var m = -1
  while p < data.len and m < 0:
    if data[p] == 0xFF:
      var q = p + 1
      while q < data.len and data[q] == 0xFF:
        inc q
      if q >= data.len:
        p = data.len
      elif data[q] == 0:
        p = q + 1
      else:
        m = int(data[q])
        p = q + 1
    else:
      inc p
  if m < 0 or m == 0xD9:
    result = rsEnded
  elif m == 0xD0 + expect:
    result = rsOk
    r = BitReader(pos: p)
  else:
    result = rsBad

# ------------------------------------------------------------------ inverse DCT

func fix13(x: float): int64 {.compileTime.} =
  int64(x * 8192.0 + 0.5)

const
  Pass1 = 2
  F0298 = fix13(0.298631336)
  F0390 = fix13(0.390180644)
  F0541 = fix13(0.541196100)
  F0765 = fix13(0.765366865)
  F0899 = fix13(0.899976223)
  F1175 = fix13(1.175875602)
  F1501 = fix13(1.501321110)
  F1847 = fix13(1.847759065)
  F1961 = fix13(1.961570560)
  F2053 = fix13(2.053119869)
  F2562 = fix13(2.562915447)
  F3072 = fix13(3.072711026)

# The fast transform. The two passes of the transform below on 32-bit lanes: `V8` holds
# one value for each of 8 columns (or rows), every statement is a loop over its 8 lanes,
# and the compiler turns each loop into one vector operation. The result is that of the
# 64-bit code below, bit for bit, as long as no intermediate leaves 32 bits. Every
# intermediate is a sum of the 8 inputs times constants whose absolute values add up to at
# most 61214 (the sum of the absolute weights of each of them, found by following the
# weights through the steps), so with inputs of at most `FastIdctLimit` = 1173 the first
# pass stays below 2^27 and its results (at most (61214 * 1173 + 1024) shr 11 = 35061 in
# absolute value) are the inputs of the second, whose intermediates stay below
# 35061 * 61214 + 2^17 < 2^31. A block with a larger coefficient (damaged data, or the
# extremes of a very coarse table) takes the 64-bit code. Built with the checks on, the
# adds and multiplies here are checked, which is the test of this argument.
const FastIdctLimit = 1173'i32

type V8 = array[8, int32]

when not defined(jpegChecked):
  {.push boundChecks: off, overflowChecks: off.}

template lane(r: var V8, e: untyped) =
  ## Sets every lane `c` of `r` to `e`.
  for c {.inject.} in 0 ..< 8:
    r[c] = e

proc core8(i: array[8, V8], o: var array[8, V8], sh: static int) {.inline.} =
  const
    A0298 = int32(F0298)
    A0390 = int32(F0390)
    A0541 = int32(F0541)
    A0765 = int32(F0765)
    A0899 = int32(F0899)
    A1175 = int32(F1175)
    A1501 = int32(F1501)
    A1847 = int32(F1847)
    A1961 = int32(F1961)
    A2053 = int32(F2053)
    A2562 = int32(F2562)
    A3072 = int32(F3072)
    Rnd = 1'i32 shl (sh - 1)
  var z1, z2, z3, z4, z5, tmp0, tmp1, tmp2, tmp3, t10, t11, t12, t13: V8
  lane(z1, (i[2][c] + i[6][c]) * A0541)
  lane(tmp2, z1[c] - i[6][c] * A1847)
  lane(tmp3, z1[c] + i[2][c] * A0765)
  lane(tmp0, (i[0][c] + i[4][c]) shl 13)
  lane(tmp1, (i[0][c] - i[4][c]) shl 13)
  lane(t10, tmp0[c] + tmp3[c])
  lane(t13, tmp0[c] - tmp3[c])
  lane(t11, tmp1[c] + tmp2[c])
  lane(t12, tmp1[c] - tmp2[c])
  lane(z1, i[7][c] + i[1][c])
  lane(z2, i[5][c] + i[3][c])
  lane(z3, i[7][c] + i[3][c])
  lane(z4, i[5][c] + i[1][c])
  lane(z5, (z3[c] + z4[c]) * A1175)
  lane(tmp0, i[7][c] * A0298)
  lane(tmp1, i[5][c] * A2053)
  lane(tmp2, i[3][c] * A3072)
  lane(tmp3, i[1][c] * A1501)
  lane(z1, z1[c] * -A0899)
  lane(z2, z2[c] * -A2562)
  lane(z3, z3[c] * -A1961 + z5[c])
  lane(z4, z4[c] * -A0390 + z5[c])
  lane(tmp0, tmp0[c] + z1[c] + z3[c])
  lane(tmp1, tmp1[c] + z2[c] + z4[c])
  lane(tmp2, tmp2[c] + z2[c] + z3[c])
  lane(tmp3, tmp3[c] + z1[c] + z4[c])
  lane(o[0], (t10[c] + tmp3[c] + Rnd) shr sh)
  lane(o[7], (t10[c] - tmp3[c] + Rnd) shr sh)
  lane(o[1], (t11[c] + tmp2[c] + Rnd) shr sh)
  lane(o[6], (t11[c] - tmp2[c] + Rnd) shr sh)
  lane(o[2], (t12[c] + tmp1[c] + Rnd) shr sh)
  lane(o[5], (t12[c] - tmp1[c] + Rnd) shr sh)
  lane(o[3], (t13[c] + tmp0[c] + Rnd) shr sh)
  lane(o[4], (t13[c] - tmp0[c] + Rnd) shr sh)

when not defined(jpegChecked):
  {.pop.}

proc idctFast(coef: var array[64, int32], dst: var openArray[byte], base, stride: int) =
  ## The transform of `idct` for coefficients of at most `FastIdctLimit` (the caller tests it
  ## and `base + 7 * stride + 8 <= dst.len`); `coef` is zeroed.
  when not defined(jpegChecked):
    {.push boundChecks: off, overflowChecks: off.}
  var a, b: array[8, V8]
  for k in 0 ..< 8:
    for c in 0 ..< 8:
      a[k][c] = coef[k * 8 + c]
  core8(a, b, 11)
  # `b[r][c]` is row `r`, column `c`; the second pass has the 8 rows as its lanes
  for r in 0 ..< 8:
    for c in 0 ..< 8:
      a[c][r] = b[r][c]
  core8(a, b, 18)
  for r in 0 ..< 8:
    var row: array[8, byte]
    for x in 0 ..< 8:
      row[x] = byte(min(max(b[x][r] + 128, 0), 255))
    copyMem(addr dst[base + r * stride], addr row, 8)
  for i in 0 ..< 64:
    coef[i] = 0
  when not defined(jpegChecked):
    {.pop.}

proc idctWide(coef: var array[64, int32], dst: var openArray[byte], base, stride: int) =
  ## The transform of `idct` on 64-bit values, for any coefficients clamped to +-2^16 (the
  ## arithmetic stays below 2^50, so nothing overflows); the caller has tested `base` and
  ## `stride`. It runs unchecked for speed. `coef` is zeroed.
  var ws: array[64, int64]
  when not defined(jpegChecked):
    {.push overflowChecks: off, boundChecks: off.}
  for c in 0 ..< 8:
    if coef[c + 8] == 0 and coef[c + 16] == 0 and coef[c + 24] == 0 and coef[c + 32] == 0 and
        coef[c + 40] == 0 and coef[c + 48] == 0 and coef[c + 56] == 0:
      let dc = int64(coef[c]) shl Pass1
      for r in 0 ..< 8:
        ws[c + 8 * r] = dc
    else:
      var z2 = int64(coef[c + 16])
      var z3 = int64(coef[c + 48])
      var z1 = (z2 + z3) * F0541
      var tmp2 = z1 - z3 * F1847
      var tmp3 = z1 + z2 * F0765
      z2 = int64(coef[c])
      z3 = int64(coef[c + 32])
      var tmp0 = (z2 + z3) shl 13
      var tmp1 = (z2 - z3) shl 13
      let tmp10 = tmp0 + tmp3
      let tmp13 = tmp0 - tmp3
      let tmp11 = tmp1 + tmp2
      let tmp12 = tmp1 - tmp2
      tmp0 = int64(coef[c + 56])
      tmp1 = int64(coef[c + 40])
      tmp2 = int64(coef[c + 24])
      tmp3 = int64(coef[c + 8])
      z1 = tmp0 + tmp3
      z2 = tmp1 + tmp2
      z3 = tmp0 + tmp2
      var z4 = tmp1 + tmp3
      let z5 = (z3 + z4) * F1175
      tmp0 *= F0298
      tmp1 *= F2053
      tmp2 *= F3072
      tmp3 *= F1501
      z1 *= -F0899
      z2 *= -F2562
      z3 = z3 * -F1961 + z5
      z4 = z4 * -F0390 + z5
      tmp0 += z1 + z3
      tmp1 += z2 + z4
      tmp2 += z2 + z3
      tmp3 += z1 + z4
      const Sh = 13 - Pass1
      const Rnd = 1 shl (Sh - 1)
      ws[c] = (tmp10 + tmp3 + Rnd) shr Sh
      ws[c + 56] = (tmp10 - tmp3 + Rnd) shr Sh
      ws[c + 8] = (tmp11 + tmp2 + Rnd) shr Sh
      ws[c + 48] = (tmp11 - tmp2 + Rnd) shr Sh
      ws[c + 16] = (tmp12 + tmp1 + Rnd) shr Sh
      ws[c + 40] = (tmp12 - tmp1 + Rnd) shr Sh
      ws[c + 24] = (tmp13 + tmp0 + Rnd) shr Sh
      ws[c + 32] = (tmp13 - tmp0 + Rnd) shr Sh
  for r in 0 ..< 8:
    let w = 8 * r
    let o = base + r * stride
    const Sh2 = 13 + Pass1 + 3
    const Rnd2 = 1 shl (Sh2 - 1)
    if ws[w + 1] == 0 and ws[w + 2] == 0 and ws[w + 3] == 0 and ws[w + 4] == 0 and
        ws[w + 5] == 0 and ws[w + 6] == 0 and ws[w + 7] == 0:
      let v = out8((ws[w] + (1 shl (Pass1 + 2))) shr (Pass1 + 3))
      for x in 0 ..< 8:
        dst[o + x] = v
    else:
      var z2 = ws[w + 2]
      var z3 = ws[w + 6]
      var z1 = (z2 + z3) * F0541
      var tmp2 = z1 - z3 * F1847
      var tmp3 = z1 + z2 * F0765
      var tmp0 = (ws[w] + ws[w + 4]) shl 13
      var tmp1 = (ws[w] - ws[w + 4]) shl 13
      let tmp10 = tmp0 + tmp3
      let tmp13 = tmp0 - tmp3
      let tmp11 = tmp1 + tmp2
      let tmp12 = tmp1 - tmp2
      tmp0 = ws[w + 7]
      tmp1 = ws[w + 5]
      tmp2 = ws[w + 3]
      tmp3 = ws[w + 1]
      z1 = tmp0 + tmp3
      z2 = tmp1 + tmp2
      z3 = tmp0 + tmp2
      var z4 = tmp1 + tmp3
      let z5 = (z3 + z4) * F1175
      tmp0 *= F0298
      tmp1 *= F2053
      tmp2 *= F3072
      tmp3 *= F1501
      z1 *= -F0899
      z2 *= -F2562
      z3 = z3 * -F1961 + z5
      z4 = z4 * -F0390 + z5
      tmp0 += z1 + z3
      tmp1 += z2 + z4
      tmp2 += z2 + z3
      tmp3 += z1 + z4
      dst[o] = out8((tmp10 + tmp3 + Rnd2) shr Sh2)
      dst[o + 7] = out8((tmp10 - tmp3 + Rnd2) shr Sh2)
      dst[o + 1] = out8((tmp11 + tmp2 + Rnd2) shr Sh2)
      dst[o + 6] = out8((tmp11 - tmp2 + Rnd2) shr Sh2)
      dst[o + 2] = out8((tmp12 + tmp1 + Rnd2) shr Sh2)
      dst[o + 5] = out8((tmp12 - tmp1 + Rnd2) shr Sh2)
      dst[o + 3] = out8((tmp13 + tmp0 + Rnd2) shr Sh2)
      dst[o + 4] = out8((tmp13 - tmp0 + Rnd2) shr Sh2)
  when not defined(jpegChecked):
    {.pop.}
  for i in 0 ..< 64:
    coef[i] = 0

func fastIdctOk(coef: array[64, int32]): bool =
  ## Whether every coefficient is within `FastIdctLimit`, so that `idctFast` is exact.
  var peak = 0'i32
  for i in 0 ..< 64:
    peak = max(peak, abs(coef[i]))
  result = peak <= FastIdctLimit

proc idct(
    coef: var array[64, int32],
    dst: var openArray[byte],
    base, stride: int,
    dcOnly: bool,
) =
  ## The 8x8 inverse DCT of dequantised, natural-order coefficients into the
  ## plane at `base`, rows `stride` apart, with the +128 level shift and
  ## clamping. The coefficients were clamped to +-2^16. Within `FastIdctLimit` the 32-bit
  ## lanes of `idctFast` are used (see the proof above it), beyond it the 64-bit code of
  ## `idctWide`; both give the same bytes. `dcOnly`: all other coefficients are zero.
  ## `coef` is zeroed.
  if base < 0 or base + 7 * stride + 8 > dst.len:
    return
  if dcOnly:
    # the column and row shortcuts of `idctWide` give (dc + 4) shr 3 for every sample
    let v = out8((int64(coef[0]) + 4) shr 3)
    for r in 0 ..< 8:
      for x in 0 ..< 8:
        dst[base + r * stride + x] = v
    coef[0] = 0
  elif fastIdctOk(coef):
    idctFast(coef, dst, base, stride)
  else:
    idctWide(coef, dst, base, stride)

# ------------------------------------------------------------------ one block

when not defined(jpegChecked):
  {.push overflowChecks: off, boundChecks: off.}

proc readCoefBlock(
    r: var BitReader,
    data: openArray[byte],
    dcT, acT: Huff,
    q: array[64, uint16],
    pred: var int64,
    coef: var array[64, int32],
): int =
  ## Decodes one block's coefficients, dequantised, into `coef` (natural order).
  ## Returns the zigzag index of the last coefficient set (0: the DC only), or
  ## -1 when the data is invalid.
  let t = decodeHuff(r, dcT, data)
  if t < 0 or t > 15:
    return -1
  if r.cnt < 32:
    refill(r, data)
  pred += int64(receiveExtend(r, t))
  const Lim = 1'i64 shl 16
  coef[0] = int32(clamp(pred * int64(q[0]), -Lim, Lim))
  result = 0
  var k = 1
  while k < 64:
    if r.cnt < 32:
      refill(r, data)
    let fa = int(
      acT.fastAc[int((r.bits shr (r.cnt - FastBits)) and ((1'u64 shl FastBits) - 1))]
    )
    if fa != 0 and k + ((fa shr 4) and 15) <= 63:
      # the code and its value bits are in the lookahead; same coefficient as below
      k += (fa shr 4) and 15
      r.cnt -= fa and 15
      coef[int(Zigzag[k])] = int32(clamp(int64(fa shr 8) * int64(q[k]), -Lim, Lim))
      result = k
      inc k
    else:
      let rs = decodeHuff(r, acT, data)
      if rs < 0:
        return -1
      let s = rs and 15
      let run = rs shr 4
      if s == 0:
        if run == 15:
          k += 16
        else:
          k = 64
      else:
        k += run
        if k > 63:
          return -1
        if r.cnt < 16:
          refill(r, data)
        let v = receiveExtend(r, s)
        coef[int(Zigzag[k])] = int32(clamp(int64(v) * int64(q[k]), -Lim, Lim))
        result = k
        inc k

when not defined(jpegChecked):
  {.pop.}

# ------------------------------------------------------------------ progressive blocks

# The progressive block decoders run without the compiler's checks, like `readCoefBlock`.
# Their caller has tested `base >= 0` and `base + 64 <= store.len`, every index is
# `base + k` with `k` in `ss..se` (`ss <= se <= 63`, tested in the scan header) or
# `base`, the shifts are by `al <= 13` of 64-bit values below 2^42 (a sum of at most
# 2^26 differences of 2^15), and the bit reader holds
# at least 32 bits after a `decodeHuff` or a refill, which is more than a symbol's value
# bits (15), an end-of-band run's bits (14) or one correction bit need.
when not defined(jpegChecked):
  {.push overflowChecks: off, boundChecks: off.}

func sat16(v: int64): int16 {.inline.} =
  ## A coefficient limited to +-32767 (hostile data cannot wrap it).
  int16(clamp(v, -32767'i64, 32767'i64))

proc decodeDcFirst(
    r: var BitReader,
    data: openArray[byte],
    dcT: Huff,
    al: int,
    pred: var int64,
    store: var openArray[int16],
    base: int,
): bool =
  ## The first scan of a DC coefficient: the difference, shifted left by `al`.
  let t = decodeHuff(r, dcT, data)
  if t < 0 or t > 15:
    return false
  if r.cnt < 32:
    refill(r, data)
  pred += int64(receiveExtend(r, t))
  store[base] = sat16(pred shl al)
  result = true

proc decodeDcRefine(
    r: var BitReader,
    data: openArray[byte],
    al: int,
    store: var openArray[int16],
    base: int,
) =
  ## A DC refinement scan: one more bit of the coefficient.
  if getBit(r, data) != 0:
    store[base] = sat16(int64(store[base]) or (1'i64 shl al))

proc decodeAcFirst(
    r: var BitReader,
    data: openArray[byte],
    acT: Huff,
    ss, se, al: int,
    eobrun: var int,
    store: var openArray[int16],
    base: int,
): bool =
  ## The first scan of the band `ss..se` for one block (T.81 G.1.2.2): run/size
  ## symbols, a zero run (0xF0) or an end of band run, of which `eobrun` counts
  ## the blocks still to be skipped.
  result = true
  if eobrun > 0:
    dec eobrun
  else:
    var k = ss
    while k <= se and result:
      let rs = decodeHuff(r, acT, data)
      if rs < 0:
        result = false
      else:
        let s = rs and 15
        let run = rs shr 4
        if s != 0:
          k += run
          if k > se:
            result = false
          else:
            if r.cnt < 16:
              refill(r, data)
            let v = receiveExtend(r, s)
            store[base + k] = sat16(int64(v) shl al)
            inc k
        elif run == 15:
          k += 16
        else:
          if r.cnt < 16:
            refill(r, data)
          eobrun = (1 shl run) + getBits(r, run) - 1
          k = se + 1

proc refineCoef(
    r: var BitReader, data: openArray[byte], store: var openArray[int16], pos, p1: int
) {.inline.} =
  ## The correction bit of a coefficient that is already nonzero.
  if getBit(r, data) != 0:
    let v = int(store[pos])
    if (v and p1) == 0:
      store[pos] = sat16(
        int64(
          if v >= 0:
            v + p1
          else:
            v - p1
        )
      )

proc decodeAcRefine(
    r: var BitReader,
    data: openArray[byte],
    acT: Huff,
    ss, se, al: int,
    eobrun: var int,
    store: var openArray[int16],
    base: int,
): bool =
  ## A refinement scan of the band `ss..se` for one block (T.81 G.1.2.3). Each
  ## symbol says how many zero coefficients to pass (the nonzero ones in between
  ## take a correction bit each) before a coefficient that becomes +-1 at this
  ## bit; the end of band run gives every remaining nonzero coefficient its bit.
  result = true
  let p1 = 1 shl al
  var k = ss
  if eobrun == 0:
    var inBand = true
    while k <= se and inBand and result:
      let rs = decodeHuff(r, acT, data)
      if rs < 0:
        result = false
      else:
        var run = rs shr 4
        let s = rs and 15
        var newVal = 0
        if s != 0:
          if s != 1:
            result = false
          else:
            newVal =
              if getBit(r, data) != 0:
                p1
              else:
                -p1
        elif run != 15:
          if r.cnt < 16:
            refill(r, data)
          eobrun = (1 shl run) + getBits(r, run)
          inBand = false
        if result and inBand:
          var found = false
          while k <= se and not found:
            let pos = base + k
            if store[pos] != 0:
              refineCoef(r, data, store, pos, p1)
              inc k
            elif run == 0:
              found = true
            else:
              dec run
              inc k
          if s != 0:
            if found:
              store[base + k] = int16(newVal)
            else:
              result = false
          inc k
  if result and eobrun > 0:
    while k <= se:
      let pos = base + k
      if store[pos] != 0:
        refineCoef(r, data, store, pos, p1)
      inc k
    dec eobrun

when not defined(jpegChecked):
  {.pop.}

# ------------------------------------------------------------------ the scan

proc runScan(d: var JpegDecoder, data: openArray[byte]): JpegStatus =
  ## Parses the scan header at `d.sosA`..`d.sosB` and decodes the scan.
  let a = d.sosA
  let b = d.sosB
  if b - a < 1:
    return jsBadScan
  let ns = int(data[a])
  if ns < 1 or ns > d.ncomp or b - a != 1 + 2 * ns + 3:
    return jsBadScan
  var sc: array[4, int]
  var dcSel, acSel: array[4, int]
  var blocks = 0
  for i in 0 ..< ns:
    let id = int(data[a + 1 + 2 * i])
    var ci = -1
    for j in 0 ..< d.ncomp:
      if d.comps[j].id == id:
        ci = j
    for j in 0 ..< i:
      if sc[j] == ci:
        ci = -1
    if ci < 0 or d.comps[ci].scanned:
      return jsBadScan # not in the frame, repeated here, or already scanned
    sc[i] = ci
    dcSel[i] = int(data[a + 2 + 2 * i]) shr 4
    acSel[i] = int(data[a + 2 + 2 * i]) and 15
    if dcSel[i] > 3 or acSel[i] > 3:
      return jsBadScan
    blocks += d.comps[ci].h * d.comps[ci].v
  if ns > 1 and blocks > 10:
    return jsBadScan
  var qt: array[4, array[64, uint16]]
  for i in 0 ..< ns:
    let c = d.comps[sc[i]]
    if not d.tabs.hasQuant[c.tq] or not d.tabs.dc[dcSel[i]].valid or
        not d.tabs.ac[acSel[i]].valid:
      return jsMissingTable
    qt[i] = d.tabs.quant[c.tq]
  d.started = true
  for i in 0 ..< ns:
    d.comps[sc[i]].scanned = true
  let interleaved = ns > 1
  let total =
    if interleaved:
      d.mcusX * d.mcusY
    else:
      d.comps[sc[0]].bw * d.comps[sc[0]].bh
  var r = BitReader(pos: d.sosB)
  var pred: array[4, int64]
  var coef: array[64, int32]
  var rst = 0
  var m = 0
  result = jsOk
  while m < total and result == jsOk:
    if d.ri > 0 and m > 0 and m mod d.ri == 0:
      case syncRestart(r, data, rst)
      of rsOk:
        rst = (rst + 1) and 7
        pred = [0'i64, 0, 0, 0]
      of rsEnded:
        result = jsTruncated
      of rsBad:
        result = jsDamaged
    if result == jsOk:
      var good = true
      var si = 0
      while si < ns and good:
        let ci = sc[si]
        let hh =
          if interleaved:
            d.comps[ci].h
          else:
            1
        let vv =
          if interleaved:
            d.comps[ci].v
          else:
            1
        let gridW = d.comps[ci].stride div 8
        for by in 0 ..< vv:
          for bx in 0 ..< hh:
            if good:
              var X, Y: int
              if interleaved:
                X = (m mod d.mcusX) * hh + bx
                Y = (m div d.mcusX) * vv + by
              else:
                X = m mod d.comps[ci].bw
                Y = m div d.comps[ci].bw
              let k = readCoefBlock(
                r,
                data,
                d.tabs.dc[dcSel[si]],
                d.tabs.ac[acSel[si]],
                qt[si],
                pred[si],
                coef,
              )
              if k < 0 or X >= gridW or Y * 8 >= d.comps[ci].rows:
                good = false
                for i in 0 ..< 64:
                  coef[i] = 0
              else:
                idct(
                  coef,
                  d.planes[ci],
                  Y * 8 * d.comps[ci].stride + X * 8,
                  d.comps[ci].stride,
                  k == 0,
                )
        inc si
      if r.cnt < r.fake:
        result = if r.ended or r.code == 0xD9: jsTruncated else: jsDamaged
      elif not good:
        result = jsDamaged
      else:
        for si2 in 0 ..< ns:
          let ci = sc[si2]
          let hh =
            if interleaved:
              d.comps[ci].h
            else:
              1
          let vv =
            if interleaved:
              d.comps[ci].v
            else:
              1
          let gridW = d.comps[ci].stride div 8
          for by in 0 ..< vv:
            for bx in 0 ..< hh:
              var X, Y: int
              if interleaved:
                X = (m mod d.mcusX) * hh + bx
                Y = (m div d.mcusX) * vv + by
              else:
                X = m mod d.comps[ci].bw
                Y = m div d.comps[ci].bw
              d.done[ci][Y * gridW + X] = true
    inc m
  d.pos = min(r.pos, data.len)

# ------------------------------------------------------------------ progressive scans

proc progressiveComplete(d: JpegDecoder): bool =
  ## Every coefficient of every component has been sent down to the last bit.
  result = d.hasFrame
  for i in 0 ..< d.ncomp:
    for k in 0 ..< 64:
      if d.coefAl[i][k] != 0:
        return false

proc runProgScan(d: var JpegDecoder, data: openArray[byte]): JpegStatus =
  ## Parses the scan header at `d.sosA`..`d.sosB`, checks it against the rules of a
  ## progressive scan script and against what the earlier scans sent, and decodes
  ## the scan into the coefficient store.
  let a = d.sosA
  let b = d.sosB
  if b - a < 1:
    return jsBadScan
  let ns = int(data[a])
  if ns < 1 or ns > d.ncomp or b - a != 1 + 2 * ns + 3:
    return jsBadScan
  var sc: array[4, int]
  var dcSel, acSel: array[4, int]
  var blocks = 0
  for i in 0 ..< ns:
    let id = int(data[a + 1 + 2 * i])
    var ci = -1
    for j in 0 ..< d.ncomp:
      if d.comps[j].id == id:
        ci = j
    for j in 0 ..< i:
      if sc[j] == ci:
        ci = -1
    if ci < 0:
      return jsBadScan # not in the frame, or repeated in this scan
    sc[i] = ci
    dcSel[i] = int(data[a + 2 + 2 * i]) shr 4
    acSel[i] = int(data[a + 2 + 2 * i]) and 15
    if dcSel[i] > 3 or acSel[i] > 3:
      return jsBadScan
    blocks += d.comps[ci].h * d.comps[ci].v
  if ns > 1 and blocks > 10:
    return jsBadScan
  let ss = int(data[a + 1 + 2 * ns])
  let se = int(data[a + 2 + 2 * ns])
  let ah = int(data[a + 3 + 2 * ns]) shr 4
  let al = int(data[a + 3 + 2 * ns]) and 15
  let isDc = ss == 0
  # T.81 G.1.1.1.1: a DC scan has Se = 0 and may have several components; an AC scan
  # has one; the refinement of a bit follows the scan of the next higher bit
  if d.scans >= d.opts.maxScans or ss > 63 or se > 63 or ss > se or (isDc and se != 0) or
      (not isDc and ns != 1) or ah > 13 or al > 13 or (ah != 0 and al != ah - 1):
    return jsBadScan
  for i in 0 ..< ns:
    for k in ss .. se:
      let have = int(d.coefAl[sc[i]][k])
      if (ah == 0 and have != -1) or (ah != 0 and have != ah):
        return jsBadScan # sent before, or refined before it was sent, or a bit skipped
  for i in 0 ..< ns:
    let c = d.comps[sc[i]]
    if (not d.pquantSet[sc[i]] and not d.tabs.hasQuant[c.tq]) or
        (isDc and ah == 0 and not d.tabs.dc[dcSel[i]].valid) or
        (not isDc and not d.tabs.ac[acSel[i]].valid):
      return jsMissingTable
  for i in 0 ..< ns:
    let ci = sc[i]
    if not d.pquantSet[ci]:
      d.pquantSet[ci] = true
      d.pquant[ci] = d.tabs.quant[d.comps[ci].tq]
    for k in ss .. se:
      d.coefAl[ci][k] = int8(al)
  inc d.scans
  d.started = true
  let interleaved = ns > 1
  let total =
    if interleaved:
      d.mcusX * d.mcusY
    else:
      d.comps[sc[0]].bw * d.comps[sc[0]].bh
  var r = BitReader(pos: d.sosB)
  var pred: array[4, int64]
  var eobrun = 0
  var saved: array[64, int16]
  var snapped = false
  var rst = 0
  var m = 0
  result = jsOk
  while m < total and result == jsOk:
    if d.ri > 0 and m > 0 and m mod d.ri == 0:
      case syncRestart(r, data, rst)
      of rsOk:
        rst = (rst + 1) and 7
        pred = [0'i64, 0, 0, 0]
        eobrun = 0
      of rsEnded:
        result = jsTruncated
      of rsBad:
        result = jsDamaged
    if result == jsOk:
      var good = true
      var si = 0
      while si < ns and good:
        let ci = sc[si]
        let hh =
          if interleaved:
            d.comps[ci].h
          else:
            1
        let vv =
          if interleaved:
            d.comps[ci].v
          else:
            1
        let gridW = d.comps[ci].stride div 8
        for by in 0 ..< vv:
          for bx in 0 ..< hh:
            if good:
              var X, Y: int
              if interleaved:
                X = (m mod d.mcusX) * hh + bx
                Y = (m div d.mcusX) * vv + by
              else:
                X = m mod d.comps[ci].bw
                Y = m div d.comps[ci].bw
              let base = (Y * gridW + X) * 64
              if X >= gridW or Y * 8 >= d.comps[ci].rows or base < 0 or
                  base + 64 > d.coefs[ci].len:
                good = false
              elif isDc:
                if ah == 0:
                  good = decodeDcFirst(
                    r, data, d.tabs.dc[dcSel[si]], al, pred[si], d.coefs[ci], base
                  )
                else:
                  decodeDcRefine(r, data, al, d.coefs[ci], base)
              else:
                # a block that ends in damaged or missing data keeps what it held; a first
                # scan's block inside an end-of-band run is not touched, so it needs no copy
                snapped = not (ah == 0 and eobrun > 0)
                if snapped:
                  copyMem(addr saved[0], addr d.coefs[ci][base], sizeof(saved))
                if ah == 0:
                  good = decodeAcFirst(
                    r, data, d.tabs.ac[acSel[0]], ss, se, al, eobrun, d.coefs[ci], base
                  )
                else:
                  good = decodeAcRefine(
                    r, data, d.tabs.ac[acSel[0]], ss, se, al, eobrun, d.coefs[ci], base
                  )
                if not good or r.cnt < r.fake:
                  good = false
                  if snapped:
                    copyMem(addr d.coefs[ci][base], addr saved[0], sizeof(saved))
        inc si
      if r.cnt < r.fake:
        result = if r.ended or r.code == 0xD9: jsTruncated else: jsDamaged
      elif not good:
        result = jsDamaged
      elif isDc and ah == 0:
        # a block counts once its DC is known
        for si2 in 0 ..< ns:
          let ci = sc[si2]
          let hh =
            if interleaved:
              d.comps[ci].h
            else:
              1
          let vv =
            if interleaved:
              d.comps[ci].v
            else:
              1
          let gridW = d.comps[ci].stride div 8
          for by in 0 ..< vv:
            for bx in 0 ..< hh:
              var X, Y: int
              if interleaved:
                X = (m mod d.mcusX) * hh + bx
                Y = (m div d.mcusX) * vv + by
              else:
                X = m mod d.comps[ci].bw
                Y = m div d.comps[ci].bw
              d.done[ci][Y * gridW + X] = true
    inc m
  d.pos = min(r.pos, data.len)

when not defined(jpegChecked):
  {.push boundChecks: off, overflowChecks: off.}

proc dequantBlock(
    store: openArray[int16], q: array[64, uint16], coef: var array[64, int32]
): bool =
  ## The 64 coefficients of a block (zigzag order, `store.len == 64`) dequantised into `coef`
  ## (natural order, limited to +-2^16); true when every AC coefficient is zero. The
  ## products are below 2^31 (a 16-bit value times a 16-bit one).
  const Lim = 1'i32 shl 16
  var any = 0'i16
  for k in 0 ..< 64:
    coef[int(Zigzag[k])] = min(max(int32(store[k]) * int32(q[k]), -Lim), Lim)
  for k in 1 ..< 64:
    any = any or store[k]
  result = any == 0

when not defined(jpegChecked):
  {.pop.}

proc finishProgressive(d: var JpegDecoder) =
  ## The inverse transform of every block whose DC is known, from the coefficient
  ## store and the quantisation tables as the component's first scan used them.
  var coef: array[64, int32]
  for ci in 0 ..< d.ncomp:
    let c = d.comps[ci]
    let gw = c.stride div 8
    if d.pquantSet[ci] and gw * (c.rows div 8) <= d.done[ci].len:
      for by in 0 ..< min(c.bh, c.rows div 8):
        for bx in 0 ..< min(c.bw, gw):
          let base = (by * gw + bx) * 64
          if d.done[ci][by * gw + bx] and base + 64 <= d.coefs[ci].len:
            let acZero =
              dequantBlock(d.coefs[ci].toOpenArray(base, base + 63), d.pquant[ci], coef)
            idct(coef, d.planes[ci], by * 8 * c.stride + bx * 8, c.stride, acZero)

# ------------------------------------------------------------------ upsampling

const
  KindCopy = 0 ## the component is at full size
  KindH2V1 = 1 ## triangle filter, 2:1 across
  KindH2V2 = 2 ## triangle filter, 2:1 across and down
  KindH1V2 = 3 ## triangle filter, 2:1 down
  KindRepeat = 4 ## replication through a map

# The middle of the triangle filters, as kernels over `openArray` rows (see the interleavers
# below: a loop that indexes the decoder's `seq` rows stays scalar). 16-bit arithmetic
# (the sums are at most 4088) gives 16 lanes of a 256-bit vector. The ends of a row are
# the callers'.
when not defined(jpegChecked):
  {.push boundChecks: off, overflowChecks: off.}

proc h2v1Mid(s: openArray[byte], dst: var openArray[byte], cw: int) =
  ## Output samples 2 to `2 * cw - 3` of a row of `cw` samples (`cw >= 3`).
  for x in 1 ..< cw - 1:
    let cur = 3'u16 * uint16(s[x])
    dst[2 * x] = byte((cur + uint16(s[x - 1]) + 1) shr 2)
    dst[2 * x + 1] = byte((cur + uint16(s[x + 1]) + 2) shr 2)

proc h2v2Mid(s0, s1: openArray[byte], dst: var openArray[byte], cw: int) =
  ## The same for the filter over two rows, `s0` the near one, weights 3 and 1.
  for x in 1 ..< cw - 1:
    let last = 3'u16 * uint16(s0[x - 1]) + uint16(s1[x - 1])
    let cur = 3'u16 * uint16(s0[x]) + uint16(s1[x])
    let nxt = 3'u16 * uint16(s0[x + 1]) + uint16(s1[x + 1])
    dst[2 * x] = byte((3'u16 * cur + last + 8) shr 4)
    dst[2 * x + 1] = byte((3'u16 * cur + nxt + 7) shr 4)

proc h1v2Row(s0, s1: openArray[byte], dst: var openArray[byte], w: int, bias: uint16) =
  for x in 0 ..< w:
    dst[x] = byte((3'u16 * uint16(s0[x]) + uint16(s1[x]) + bias) shr 2)

when not defined(jpegChecked):
  {.pop.}

proc upsampleRow(
    c: Comp,
    plane: openArray[byte],
    xmap: openArray[int32],
    vmax, w, y: int,
    kind: int,
    dst: var openArray[byte],
): bool =
  ## Row `y` of the component at full size into `dst` (at least `w + 8` long);
  ## false when nothing was written (the caller then clears the row).
  ## Everything the loops index is tested here first; the loops then run
  ## without the compiler's checks. The triangle kinds are for components at
  ## least 3 samples wide (the caller chooses), as in libjpeg.
  let st = c.stride
  let cw = c.cw
  if st < 1 or c.rows < 1 or int64(st) * int64(c.rows) > int64(plane.len) or
      dst.len < w + 8 or y < 0 or cw < 1 or c.ch < 1 or cw > st or c.ch > c.rows or w < 1:
    return false
  case kind
  of KindCopy:
    if y < c.rows and w <= st:
      result = true
      let o = y * st
      for x in 0 ..< w:
        dst[x] = plane[o + x]
  of KindH2V1:
    if cw >= 3 and 2 * cw <= dst.len:
      result = true
      let o = min(y, c.ch - 1) * st
      when not defined(jpegChecked):
        {.push overflowChecks: off, boundChecks: off.}
      dst[0] = plane[o]
      dst[1] = byte((3 * int(plane[o]) + int(plane[o + 1]) + 2) shr 2)
      h2v1Mid(plane.toOpenArray(o, o + cw - 1), dst, cw)
      let e = cw - 1
      dst[2 * e] = byte((3 * int(plane[o + e]) + int(plane[o + e - 1]) + 1) shr 2)
      dst[2 * e + 1] = plane[o + e]
      when not defined(jpegChecked):
        {.pop.}
  of KindH2V2:
    if cw >= 3 and 2 * cw <= dst.len:
      result = true
      let sy = min(y shr 1, c.ch - 1)
      let ny =
        if (y and 1) == 0:
          max(sy - 1, 0)
        else:
          min(sy + 1, c.ch - 1)
      let o0 = sy * st
      let o1 = ny * st
      when not defined(jpegChecked):
        {.push overflowChecks: off, boundChecks: off.}
      let cur = 3 * int(plane[o0]) + int(plane[o1])
      let nxt = 3 * int(plane[o0 + 1]) + int(plane[o1 + 1])
      dst[0] = byte((4 * cur + 8) shr 4)
      dst[1] = byte((3 * cur + nxt + 7) shr 4)
      h2v2Mid(
        plane.toOpenArray(o0, o0 + cw - 1), plane.toOpenArray(o1, o1 + cw - 1), dst, cw
      )
      let e = cw - 1
      let pe = 3 * int(plane[o0 + e]) + int(plane[o1 + e])
      let pp = 3 * int(plane[o0 + e - 1]) + int(plane[o1 + e - 1])
      dst[2 * e] = byte((3 * pe + pp + 8) shr 4)
      dst[2 * e + 1] = byte((4 * pe + 7) shr 4)
      when not defined(jpegChecked):
        {.pop.}
  of KindH1V2:
    if w <= st:
      result = true
      let sy = min(y shr 1, c.ch - 1)
      let ny =
        if (y and 1) == 0:
          max(sy - 1, 0)
        else:
          min(sy + 1, c.ch - 1)
      let bias = if (y and 1) == 0: 1 else: 2
      let o0 = sy * st
      let o1 = ny * st
      when not defined(jpegChecked):
        {.push overflowChecks: off, boundChecks: off.}
      h1v2Row(
        plane.toOpenArray(o0, o0 + w - 1),
        plane.toOpenArray(o1, o1 + w - 1),
        dst,
        w,
        uint16(bias),
      )
      when not defined(jpegChecked):
        {.pop.}
  else:
    let sy = min((y * c.v) div vmax, c.ch - 1)
    if xmap.len >= w:
      result = true
      let o = sy * st
      for x in 0 ..< w:
        let sx = int(xmap[x])
        if sx >= 0 and sx < st:
          dst[x] = plane[o + sx]

proc upsampleGuarded(
    c: Comp,
    plane: openArray[byte],
    done: openArray[bool],
    y: int,
    kind: int,
    dst: var openArray[byte],
): bool =
  ## The triangle kinds for a picture with MCUs that did not decode: a
  ## neighbouring sample that lies in a block that was not decoded is replaced
  ## by the sample itself, as at the edge of the picture, so the garbage of an
  ## empty plane never reaches a good MCU. Plain checked code: damaged pictures
  ## are rare.
  let st = c.stride
  let gw = st div 8
  if st < 1 or c.rows < 1 or int64(st) * int64(c.rows) > int64(plane.len) or
      dst.len < (if kind == KindH1V2: c.cw else: 2 * c.cw) or y < 0 or c.cw < 1 or
      c.ch < 1 or c.cw > st or c.ch > c.rows or done.len < gw * (c.rows div 8):
    return false
  result = true
  template ok(x, yy: int): bool =
    x >= 0 and x < c.cw and yy >= 0 and yy < c.ch and done[(yy shr 3) * gw + (x shr 3)]

  template at(x, yy: int): int =
    int(plane[yy * st + x])

  case kind
  of KindH2V1:
    let sy = min(y, c.ch - 1)
    for x in 0 ..< c.cw:
      let cur = at(x, sy)
      let prev =
        if ok(x - 1, sy):
          at(x - 1, sy)
        else:
          cur
      let nxt =
        if ok(x + 1, sy):
          at(x + 1, sy)
        else:
          cur
      dst[2 * x] = byte((3 * cur + prev + 1) shr 2)
      dst[2 * x + 1] = byte((3 * cur + nxt + 2) shr 2)
  of KindH2V2:
    let sy = min(y shr 1, c.ch - 1)
    let ny =
      if (y and 1) == 0:
        max(sy - 1, 0)
      else:
        min(sy + 1, c.ch - 1)
    template colsum(x: int): int =
      3 * at(x, sy) + (if ok(x, ny): at(x, ny) else: at(x, sy))

    for x in 0 ..< c.cw:
      let cur = colsum(x)
      let last =
        if ok(x - 1, sy):
          colsum(x - 1)
        else:
          cur
      let nxt =
        if ok(x + 1, sy):
          colsum(x + 1)
        else:
          cur
      dst[2 * x] = byte((3 * cur + last + 8) shr 4)
      dst[2 * x + 1] = byte((3 * cur + nxt + 7) shr 4)
  else:
    let sy = min(y shr 1, c.ch - 1)
    let ny =
      if (y and 1) == 0:
        max(sy - 1, 0)
      else:
        min(sy + 1, c.ch - 1)
    let bias = if (y and 1) == 0: 1 else: 2
    for x in 0 ..< min(c.cw, dst.len):
      let a = at(x, sy)
      let b =
        if ok(x, ny):
          at(x, ny)
        else:
          a
      dst[x] = byte((3 * a + b + bias) shr 2)

# ------------------------------------------------------------------ colour

template sat8(v: int32): int32 =
  ## `v` limited to 0..255 (min and max, which the vectoriser turns into packed ones).
  min(max(v, 0'i32), 255'i32)

proc yccToRgb(r0, r1, r2: var openArray[byte], w: int, invert: bool) =
  ## YCbCr rows to RGB in place (`invert`: to 255 - RGB, the CMY of YCCK).
  ## The arithmetic is the JFIF equations in 16-bit fixed point on 32-bit values
  ## (the products are below 2^24, so nothing overflows), written as one loop over
  ## the row for the compiler's vectoriser. The rounding is that of libjpeg's tables
  ## (`(k * c + 32768) shr 16`, the green terms added before the shift).
  if w > r0.len or w > r1.len or w > r2.len:
    return
  when not defined(jpegChecked):
    {.push boundChecks: off, overflowChecks: off.}
  if invert:
    for x in 0 ..< w:
      let y = int32(r0[x])
      let cb = int32(r1[x]) - 128
      let cr = int32(r2[x]) - 128
      r0[x] = byte(255 - sat8(y + ((91881'i32 * cr + 32768) shr 16)))
      r1[x] = byte(255 - sat8(y + ((-22554'i32 * cb + 32768 - 46802'i32 * cr) shr 16)))
      r2[x] = byte(255 - sat8(y + ((116130'i32 * cb + 32768) shr 16)))
  else:
    for x in 0 ..< w:
      let y = int32(r0[x])
      let cb = int32(r1[x]) - 128
      let cr = int32(r2[x]) - 128
      r0[x] = byte(sat8(y + ((91881'i32 * cr + 32768) shr 16)))
      r1[x] = byte(sat8(y + ((-22554'i32 * cb + 32768 - 46802'i32 * cr) shr 16)))
      r2[x] = byte(sat8(y + ((116130'i32 * cb + 32768) shr 16)))
  when not defined(jpegChecked):
    {.pop.}

proc cmykToRgb(r0, r1, r2, r3: var openArray[byte], w: int, inverted: bool) =
  ## CMYK rows to RGB in place: `R = (1 - C)(1 - K)`, approximate. `inverted`:
  ## the samples are already 255 minus the ink.
  if w > r0.len or w > r1.len or w > r2.len or w > r3.len:
    return
  let flip = if inverted: 0 else: 255
  when not defined(jpegChecked):
    {.push boundChecks: off.}
  for x in 0 ..< w:
    let k = abs(flip - int(r3[x]))
    r0[x] = byte(div255(abs(flip - int(r0[x])) * k))
    r1[x] = byte(div255(abs(flip - int(r1[x])) * k))
    r2[x] = byte(div255(abs(flip - int(r2[x])) * k))
  when not defined(jpegChecked):
    {.pop.}

# ------------------------------------------------------------------ output

# The row interleavers. Each is its own proc over `openArray` rows and a `var openArray`
# output, with the checks off (the caller `pack` has tested every length): a loop that
# indexes the decoder's `seq` rows directly reloads their data pointers after every store
# and stays scalar, one over `openArray` parameters gets packed shuffles.
when not defined(jpegChecked):
  {.push boundChecks: off, overflowChecks: off.}

proc copyRow(r0: openArray[byte], dst: var openArray[byte], o, w: int) =
  for x in 0 ..< w:
    dst[o + x] = r0[x]

proc lumaRow(r0, r1, r2: openArray[byte], dst: var openArray[byte], o, w: int) =
  for x in 0 ..< w:
    dst[o + x] = byte(
      (77'i32 * int32(r0[x]) + 150'i32 * int32(r1[x]) + 29'i32 * int32(r2[x]) + 128) shr
        8
    )

proc interleave3(r0, r1, r2: openArray[byte], dst: var openArray[byte], o, w: int) =
  for x in 0 ..< w:
    dst[o + 3 * x] = r0[x]
    dst[o + 3 * x + 1] = r1[x]
    dst[o + 3 * x + 2] = r2[x]

proc interleave4(r0, r1, r2, r3: openArray[byte], dst: var openArray[byte], o, w: int) =
  for x in 0 ..< w:
    dst[o + 4 * x] = r0[x]
    dst[o + 4 * x + 1] = r1[x]
    dst[o + 4 * x + 2] = r2[x]
    dst[o + 4 * x + 3] = r3[x]

proc interleaveOpaque(
    r0, r1, r2: openArray[byte], dst: var openArray[byte], o, w: int
) =
  for x in 0 ..< w:
    dst[o + 4 * x] = r0[x]
    dst[o + 4 * x + 1] = r1[x]
    dst[o + 4 * x + 2] = r2[x]
    dst[o + 4 * x + 3] = 255

when not defined(jpegChecked):
  {.pop.}

proc pack(
    rows: array[4, seq[byte]],
    nin: int,
    model: JpegColour,
    output: JpegOutput,
    w: int,
    dst: var openArray[byte],
    o: int,
) =
  ## Interleaves `w` pixels of the converted rows into `dst` at `o`.
  let nout =
    case output
    of joGrey: 1
    of joRgb: 3
    else: 4
  let chans = if output == joStored: nin else: nout
  # the rows the unchecked loops below read
  let need =
    case output
    of joStored:
      nin
    of joCmyk:
      4
    else:
      (if model == jcGrey: 1 else: 3)
  if o < 0 or w < 0 or o + w * chans > dst.len or nin < need or nin > 4 or nin == 2 or
      (output == joStored and nin != 1 and nin != 3 and nin != 4) or
      (output == joCmyk and nin != 4):
    return
  for i in 0 ..< nin:
    if rows[i].len < w:
      return
  case output
  of joStored, joCmyk:
    case nin
    of 1:
      copyRow(rows[0], dst, o, w)
    of 3:
      interleave3(rows[0], rows[1], rows[2], dst, o, w)
    else:
      interleave4(rows[0], rows[1], rows[2], rows[3], dst, o, w)
  of joGrey:
    if model == jcGrey:
      copyRow(rows[0], dst, o, w)
    else:
      lumaRow(rows[0], rows[1], rows[2], dst, o, w)
  of joRgb, joRgba:
    let g = if model == jcGrey: 0 else: 1 # grey: the one row three times
    if output == joRgba:
      interleaveOpaque(rows[0], rows[g], rows[2 * g], dst, o, w)
    else:
      interleave3(rows[0], rows[g], rows[2 * g], dst, o, w)

proc allDone(d: JpegDecoder): bool =
  if d.info.progressive:
    return progressiveComplete(d)
  result = d.hasFrame
  for i in 0 ..< d.ncomp:
    for v in d.done[i]:
      if not v:
        return false

proc emit(d: var JpegDecoder, dst: var openArray[byte]): int =
  ## Writes the whole picture into `dst`; returns the number of good MCUs.
  let w = d.info.width
  let h = d.info.height
  let n = d.ncomp
  let chans =
    case d.opts.output
    of joStored: n
    of joGrey: 1
    of joRgb: 3
    else: 4
  let rowBytes = w * chans
  # which MCUs decoded fully
  d.valid.setLen(d.mcusX * d.mcusY)
  d.rowValid.setLen(d.mcusY)
  result = 0
  var anyBad = false
  for my in 0 ..< d.mcusY:
    d.rowValid[my] = true
    for mx in 0 ..< d.mcusX:
      var good = true
      for i in 0 ..< n:
        let c = d.comps[i]
        let gw = c.stride div 8
        for by in 0 ..< c.v:
          for bx in 0 ..< c.h:
            if not d.done[i][(my * c.v + by) * gw + mx * c.h + bx]:
              good = false
      d.valid[my * d.mcusX + mx] = good
      if good:
        inc result
      else:
        d.rowValid[my] = false
        anyBad = true
  var kinds: array[4, int]
  for i in 0 ..< n:
    d.rows[i].setLen(w + 8)
    let c = d.comps[i]
    if c.h == d.hmax and c.v == d.vmax:
      kinds[i] = KindCopy
    elif d.opts.fancy and d.hmax == 2 * c.h and d.vmax == c.v and c.cw > 2:
      kinds[i] = KindH2V1
    elif d.opts.fancy and d.hmax == 2 * c.h and d.vmax == 2 * c.v and c.cw > 2:
      kinds[i] = KindH2V2
    elif d.opts.fancy and d.hmax == c.h and d.vmax == 2 * c.v:
      kinds[i] = KindH1V2
    else:
      kinds[i] = KindRepeat
      d.xmaps[i].setLen(w)
      for x in 0 ..< w:
        d.xmaps[i][x] = int32(min((x * c.h) div d.hmax, c.cw - 1))
  let model = d.model
  let stored = d.opts.output == joStored
  let mcuW = 8 * d.hmax
  let mcuH = 8 * d.vmax
  for y in 0 ..< h:
    for i in 0 ..< n:
      var wrote = false
      if anyBad and kinds[i] >= KindH2V1 and kinds[i] <= KindH1V2:
        wrote =
          upsampleGuarded(d.comps[i], d.planes[i], d.done[i], y, kinds[i], d.rows[i])
      else:
        wrote = upsampleRow(
          d.comps[i], d.planes[i], d.xmaps[i], d.vmax, w, y, kinds[i], d.rows[i]
        )
      if not wrote:
        for j in 0 ..< d.rows[i].len:
          d.rows[i][j] = 0 # never a stale row
    var cur = model
    if not stored:
      if model == jcYCbCr and d.opts.output == joGrey:
        cur = jcGrey # the luma is the grey picture
      elif model == jcYCbCr:
        yccToRgb(d.rows[0], d.rows[1], d.rows[2], w, false)
        cur = jcRgb
      elif model == jcYcck:
        yccToRgb(d.rows[0], d.rows[1], d.rows[2], w, true)
        cur = jcCmyk
      if cur == jcCmyk and d.opts.output != joCmyk:
        cmykToRgb(d.rows[0], d.rows[1], d.rows[2], d.rows[3], w, d.inverted)
        cur = jcRgb
    pack(d.rows, n, cur, d.opts.output, w, dst, y * rowBytes)
    let my = y div mcuH
    if my < d.mcusY and not d.rowValid[my]:
      for mx in 0 ..< d.mcusX:
        if not d.valid[my * d.mcusX + mx]:
          let x0 = mx * mcuW
          let x1 = min(w, x0 + mcuW)
          let o = y * rowBytes
          if x0 < x1 and o + x1 * chans <= dst.len:
            for x in x0 ..< x1:
              for j in 0 ..< chans:
                dst[o + x * chans + j] =
                  if d.opts.output == joRgba and j == 3:
                    d.opts.fillAlpha
                  else:
                    d.opts.fill

# ------------------------------------------------------------------ public procs

proc checkOutput(info: JpegInfo, opts: JpegOptions): JpegStatus =
  ## Whether the colour model and the output fit the stream and the output is
  ## within the sample limit; peek and decode agree through this one test.
  let model = if opts.colour == jcDefault: info.colour else: opts.colour
  let need =
    case model
    of jcGrey: 1
    of jcYCbCr, jcRgb: 3
    else: 4
  let size = outputSize(info, opts.output)
  if need != info.components or size == 0:
    result = jsBadColour
  elif int64(size) > int64(opts.maxSamples):
    result = jsTooLarge # the output counts against the sample limit too
  else:
    result = jsOk

proc peekJpeg*(data: openArray[byte], opts: JpegOptions = JpegOptions()): JpegResult =
  ## Reads the headers up to the frame header and reports the picture's size,
  ## components, sampling, colour model by the default rule, and whether it is
  ## progressive, without decoding anything. Progressive streams are peeked
  ## successfully (status `jsOk`, `info.progressive`); the other unsupported
  ## kinds give their status. The limits, the output and the colour model of `opts`
  ## are checked as `decodeJpeg` checks them, so a peek that succeeds is not
  ## followed by a refusal for those reasons. A frame refused for its size still
  ## reports the width, height and components it claimed.
  var d = JpegDecoder(opts: opts, peeking: true)
  if data.len < 2 or data[0] != 0xFF or data[1] != 0xD8:
    result.status = jsNotJpeg
  else:
    d.pos = 2
    var s = walk(d, data)
    if s == jsOk and not d.hasFrame:
      s = jsNoFrame
    if s == jsOk:
      s = checkOutput(d.info, opts) # the same refusals as a decode would give
    result.status = s
    result.info = d.info
    if d.hasFrame:
      result.mcusTotal = d.mcusX * d.mcusY

proc readJpegTables*(data: openArray[byte], tables: var JpegTables): JpegStatus =
  ## Reads a tables-only stream (SOI, DQT and DHT segments, EOI; as in a TIFF's
  ## JPEGTables tag or a PDF's shared tables) into `tables`, which keeps what it
  ## held before except the tables the stream defines again. APPn, COM and DRI
  ## segments are skipped; a frame or scan header is `jsBadMarker`. After a
  ## failure `tables` is unspecified and should be discarded.
  if data.len < 2 or data[0] != 0xFF or data[1] != 0xD8:
    return jsNotJpeg
  var pos = 2
  result = jsOk
  var stop = false
  while not stop:
    let m = nextMarker(data, pos)
    if m < 0 or m == 0xD9:
      stop = true
    elif m == 0x01 or (m >= 0xD0 and m <= 0xD7):
      discard
    elif m == 0xD8 or m == 0xDA or (m >= 0xC0 and m <= 0xCF and m != 0xC4 and m != 0xCC) or
        m < 0xC0:
      result = jsBadMarker
      stop = true
    elif pos + 2 > data.len:
      result = jsTruncated
      stop = true
    else:
      let len = be16(data, pos)
      let a = pos + 2
      let b = pos + len
      if len < 2:
        result = jsBadMarker
      elif b > data.len:
        result = jsTruncated
      else:
        pos = b
        if m == 0xC4:
          result = parseDht(tables, data, a, b)
        elif m == 0xDB:
          result = parseDqt(tables, data, a, b)
      if result != jsOk:
        stop = true

proc prepare(d: var JpegDecoder, dstLen: int): JpegStatus =
  ## Colour, output and buffer checks, then the planes: before the first scan.
  d.model = if d.opts.colour == jcDefault: d.info.colour else: d.opts.colour
  result = checkOutput(d.info, d.opts)
  if result != jsOk:
    return
  let size = outputSize(d.info, d.opts.output)
  if dstLen < size:
    return jsBufferSize
  var padded = 0'i64
  for i in 0 ..< d.ncomp:
    padded += int64(d.comps[i].stride) * int64(d.comps[i].rows)
  # twice the limit plus slack for the rounding up to whole MCUs, saturated
  let room =
    if int64(d.opts.maxSamples) > (high(int64) - (1 shl 22)) div 2:
      high(int64)
    else:
      int64(d.opts.maxSamples) * 2 + (1 shl 22)
  if padded > room or padded > int64(high(int)) div 2:
    return jsTooLarge
  d.inverted =
    case d.opts.inverted
    of jiAuto: d.info.inverted
    of jiYes: true
    of jiNo: false
  for i in 0 ..< d.ncomp:
    let c = d.comps[i]
    d.planes[i].setLen(c.stride * c.rows)
    let gw = c.stride div 8
    d.done[i].setLen(gw * (c.rows div 8))
    for y in 0 ..< c.rows div 8:
      for x in 0 ..< gw:
        d.done[i][y * gw + x] = x >= c.bw or y >= c.bh
  if d.info.progressive:
    # the coefficient store: 16 bits per padded sample of every component (twice
    # the planes' bytes), zeroed so that nothing of an earlier picture is in it
    for i in 0 ..< d.ncomp:
      let n = d.comps[i].stride * d.comps[i].rows
      d.coefs[i].setLen(n)
      if n > 0:
        zeroMem(addr d.coefs[i][0], n * sizeof(int16))
      for k in 0 ..< 64:
        d.coefAl[i][k] = -1
      d.pquantSet[i] = false
    d.scans = 0
  result = jsOk

proc reset(d: var JpegDecoder, tables: JpegTables, opts: JpegOptions) =
  ## A decoder ready for a new stream, keeping its memory.
  d.tabs = tables
  d.info = JpegInfo()
  d.opts = opts
  d.pos = 0
  d.sosA = 0
  d.sosB = 0
  d.hasFrame = false
  d.eoi = false
  d.sawEoi = false
  d.started = false
  d.ri = 0
  d.ncomp = 0
  d.hmax = 1
  d.vmax = 1
  d.mcusX = 0
  d.mcusY = 0
  d.comps = default(array[4, Comp])
  d.model = jcGrey
  d.peeking = false
  d.inverted = false

proc decodeImpl(
    d: var JpegDecoder,
    data: openArray[byte],
    tables: JpegTables,
    dst: var openArray[byte],
    opts: JpegOptions,
): JpegResult =
  reset(d, tables, opts)
  if data.len < 2 or data[0] != 0xFF or data[1] != 0xD8:
    result.status = jsNotJpeg
    return
  d.pos = 2
  var status = jsOk
  var prepared = false
  var running = true
  while running:
    status = walk(d, data)
    if status != jsOk:
      running = false
    elif d.eoi:
      if not d.hasFrame:
        status = jsNoFrame
      elif not d.started:
        status = jsNoScan
      running = false
    else:
      if not prepared:
        status = prepare(d, dst.len)
        prepared = true
      if status == jsOk:
        status =
          if d.info.progressive:
            runProgScan(d, data)
          else:
            runScan(d, data)
      if status != jsOk or allDone(d):
        running = false
  result.info = d.info
  if d.hasFrame:
    result.mcusTotal = d.mcusX * d.mcusY
  if d.started:
    if d.info.progressive:
      finishProgressive(d)
    if d.info.progressive:
      d.info.incomplete = not progressiveComplete(d)
      result.info.incomplete = d.info.incomplete
    if status == jsOk and not allDone(d):
      # whole scans and an end of image, with every DC sent: the script stopped there
      var dcSent = true
      for i in 0 ..< d.ncomp:
        dcSent = dcSent and d.coefAl[i][0] >= 0
      if not (d.info.progressive and d.sawEoi and dcSent):
        status = jsTruncated
    result.mcus = emit(d, dst)
    result.written = outputSize(d.info, d.opts.output)
    if status == jsOk and result.mcus != result.mcusTotal:
      status = jsDamaged
  result.status = status

proc decodeJpeg*(
    dec: var JpegDecoder,
    data: openArray[byte],
    tables: JpegTables,
    dst: var openArray[byte],
    opts: JpegOptions = JpegOptions(),
): JpegResult =
  ## Decodes the image stream `data`, using `tables` for any table the stream
  ## does not define itself, into `dst` as interleaved 8-bit samples in the
  ## layout `opts.output`, row by row, no padding. `dst` must hold at least
  ## `outputSize` bytes (`jsBufferSize` otherwise; nothing is written). A
  ## picture that decodes only in part still fills the whole picture area (see
  ## the module description); `result.written` is 0 when no picture was
  ## started. The result's `info` is valid from the frame header on. `dec`
  ## keeps its memory between calls, so decoding many pictures of one size
  ## allocates only the first time.
  decodeImpl(dec, data, tables, dst, opts)

proc decodeJpeg*(
    dec: var JpegDecoder,
    data: openArray[byte],
    dst: var openArray[byte],
    opts: JpegOptions = JpegOptions(),
): JpegResult =
  ## Decodes a whole JPEG file or stream that carries its own tables, with the
  ## memory of `dec`; see the overload with `tables`.
  let none = JpegTables()
  decodeImpl(dec, data, none, dst, opts)

proc decodeJpeg*(
    data: openArray[byte],
    tables: JpegTables,
    dst: var openArray[byte],
    opts: JpegOptions = JpegOptions(),
): JpegResult =
  ## Decodes the image stream `data` against `tables` with a decoder of its
  ## own (see the overload taking a `JpegDecoder` for repeated decodes).
  var dec: JpegDecoder
  decodeImpl(dec, data, tables, dst, opts)

proc decodeJpeg*(
    data: openArray[byte], dst: var openArray[byte], opts: JpegOptions = JpegOptions()
): JpegResult =
  ## Decodes a whole JPEG file or stream that carries its own tables; see the
  ## overload with `tables`.
  let none = JpegTables()
  var dec: JpegDecoder
  decodeImpl(dec, data, none, dst, opts)
