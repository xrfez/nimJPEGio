## Reads sequential and progressive JPEG and writes baseline JPEG with 8-bit
## samples. Use `readJpeg` to read a file, or use `peekJpeg` and `outputSize`
## to size a caller-owned buffer for `decodeJpeg`. File access is confined to
## the bounded reader in `files.nim`.
##
## Writing
## =======
## `encodeJpeg` appends a baseline JPEG from interleaved grey, RGB, RGBA or
## CMYK pixels. Grey and YCbCr streams carry JFIF. RGB and RGBA default to
## YCbCr. The defaults are quality 75, 4:2:0 sampling and optimised Huffman tables.
## Use `colour: jcRgb` for stored RGB. Stored RGB and CMYK use full-size
## components and carry Adobe transform 0 in complete streams. Supply CMYK
## as ink amounts (zero for no ink). The default `jiAuto` stores 255 minus
## ink when writing Adobe and stores ink amounts in abbreviated streams.
## Reuse a `JpegEncoder` across pictures.
## For abbreviated streams, set `sharedTables` and use `writeJpegTables` once
## with the same options. The tables depend only on quality, whether the
## model is YCbCr, and the Huffman choice.
## A different quality gives wrong colours that no status reports.
## Such streams omit APP markers and the shared tables.
## `jcYcck` returns `jsBadColour` from both writer calls.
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
##   byte stuffing. JFIF and Adobe segments contribute to the colour model.
##   JFIF and EXIF density, EXIF orientation, and ICC and XMP presence are
##   reported in `JpegInfo` from the headers before the first scan.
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
## it), this bounds the time: the worst work is `maxScans` passes over the source block grid, whatever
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
## Decoding hostile input
## ======================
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
## The caller supplies `outputSize(info, opts)` bytes. At full size, the component
## planes may use up to twice `maxSamples` bytes plus 4 MiB. Reduced decodes size
## the component planes at the selected scale, with whole-MCU padding.
## Progressive decoding also needs 128 bytes per padded source block. At reduced
## scales that store is capped at four times `maxSamples` bytes plus 8 MiB.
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
## `JpegOptions.fillAlpha` (0, transparent, by default). Decoding writes the
## pixels in their stored orientation. Apply the EXIF orientation reported in
## `JpegInfo.orientation` with `orientPixels` or turn a `JpegPicture` with
## `upright`. Orientations 5..8 swap width and height (and the density axes).
##
## Colour: the caller may state the colour model (TIFF and PDF say it
## themselves) or leave `jcDefault`, which uses the rule of libjpeg and the
## Adobe note: with three components a JFIF segment means YCbCr; else an Adobe
## segment with transform 0 means RGB, otherwise YCbCr; with no marker they are
## YCbCr unless their ids are the letters 'R', 'G', 'B' (then RGB). With four
## components (JFIF is ignored) no Adobe segment means CMYK, Adobe transform 0
## CMYK and any other transform YCCK.
##
## An Adobe marker signals inverted CMYK, where 255 means no ink.
## `JpegInfo.inverted` reports this convention from the markers. `joStored`
## and `joCmyk` return the raw samples. When these are inverted, compute
## `255 - v` to get an ink amount. Conversion to grey or RGB treats samples
## as inverted when Adobe is present and as ink amounts otherwise. Use
## `JpegOptions.inverted` to override the convention for conversion. The conversion uses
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
## ratio; `JpegOptions.fancy = false` replicates everywhere, and so does
## `jscEighth`. YCbCr to RGB uses the JFIF equations in 16-bit fixed point.
##
## Header metadata
## ===============
## `peekJpeg` and `decodeJpeg` report metadata from before the first scan.
## The last JFIF segment with a complete header supplies `info.density`. The
## first EXIF segment supplies `info.exifDensity` and `info.orientation` from
## its first TIFF directory. Internal metadata damage leaves the JPEG status
## and pixels unaffected. Use `pixelsPerInch` to prefer complete JFIF density
## in a physical unit, falling back to EXIF density.

import std/importutils
import
  ./nimJPEGio/[
    encoder, files, layout, markers, metadata, orient, output, progressive, segmentwalk,
    sequential, types,
  ]

export
  JpegLayout, JpegSubsampling, JpegHuffman, JpegEncodeOptions, JpegEncoder, encodeJpeg

export writeJpegTables

export
  JpegStatus, JpegColour, JpegInverted, JpegOutput, JpegScale, JpegOptions, JpegInfo,
  JpegResult, JpegTables, JpegDecoder, MaxProgressiveScans, outputChannels,
  readJpegTables, JpegSegmentKind, JpegSegment, jpegSegments, readIccProfile,
  JpegDensityUnit, JpegDensity, JpegExifState, JpegPicture, orientPixels, upright

{.push raises: [].}

privateAccess(JpegDecoder)

# ------------------------------------------------------------------ small helpers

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
  of jsTooLarge: "the picture, metadata or file exceeds the configured limit"
  of jsBufferSize: "the buffer is smaller than the picture"
  of jsBadColour: "the colour model or output does not fit the components"
  of jsBadSize: "invalid dimensions, stride, channels or orientation"
  of jsAbsent: "the stream does not hold what was asked for"
  of jsBadMetadata: "the pieces of the metadata are missing, repeated or not valid"

func ok*(r: JpegResult): bool {.inline.} =
  ## True for `jsOk`, including a successful header peek or an incomplete progressive script.
  r.status == jsOk

func pixelsPerInch*(info: JpegInfo): JpegDensity =
  ## Uses JFIF density first, then EXIF, if both axes have a value and a physical
  ## unit. Converts pixels per centimetre to pixels per inch. Returns zero
  ## density if neither source gives both axes in a physical unit.
  for density in [info.density, info.exifDensity]:
    if density.unit in {juInch, juCm} and density.x > 0 and density.y > 0:
      let scale = if density.unit == juCm: 2.54 else: 1.0
      return JpegDensity(x: density.x * scale, y: density.y * scale, unit: juInch)

func outputBytes(w, h, ch: int): int =
  result = 0
  if w > 0 and h > 0 and ch > 0:
    if w <= high(int) div h div ch:
      result = w * h * ch

func outputWidth*(info: JpegInfo, scale: JpegScale): int {.inline.} =
  ## Output width at `scale`, rounded up, or zero for a nonpositive source width.
  scaledAxis(info.width, scale)

func outputHeight*(info: JpegInfo, scale: JpegScale): int {.inline.} =
  ## Output height at `scale`, rounded up, or zero for a nonpositive source height.
  scaledAxis(info.height, scale)

func outputSize*(info: JpegInfo, output: JpegOutput): int {.inline.} =
  ## Full-size output bytes, or zero for an invalid, impossible or unrepresentable size.
  outputBytes(info.width, info.height, outputChannels(info, output))

func outputSize*(info: JpegInfo, opts: JpegOptions): int {.inline.} =
  ## Output bytes at `opts.scale`, or zero for an invalid, impossible or
  ## unrepresentable size. Use `peekJpeg` with `opts` to check decode limits.
  outputBytes(
    info.outputWidth(opts.scale),
    info.outputHeight(opts.scale),
    outputChannels(info, opts.output),
  )

func outputSize(d: JpegDecoder): int {.inline.} =
  outputBytes(d.outW, d.outH, outputChannels(d.info, d.opts.output))

proc allDone(d: JpegDecoder): bool =
  if d.info.progressive:
    return progressiveComplete(d)
  result = d.hasFrame
  for i in 0 ..< d.ncomp:
    for v in d.done[i]:
      if not v:
        return false

# ------------------------------------------------------------------ public procs

func planesFit(d: JpegDecoder): bool =
  ## Whether the full-size planes, padded to whole MCUs, are within their cap.
  ## Reduced decodes check theirs when the layout is planned.
  var padded = 0'i64
  for i in 0 ..< d.ncomp:
    padded += int64(d.comps[i].stride) * int64(d.comps[i].rows)
  # twice the limit plus slack for the rounding up to whole MCUs, saturated
  let room =
    if int64(d.opts.maxSamples) > (high(int64) - (1 shl 22)) div 2:
      high(int64)
    else:
      int64(d.opts.maxSamples) * 2 + (1 shl 22)
  result = padded <= room and padded <= int64(high(int)) div 2

proc checkOutput(d: JpegDecoder): JpegStatus =
  ## Whether the colour model and the output fit the stream and the output and
  ## the planes are within their limits; peek and decode agree through this one test.
  let model = if d.opts.colour == jcDefault: d.info.colour else: d.opts.colour
  let need =
    case model
    of jcGrey: 1
    of jcYCbCr, jcRgb: 3
    else: 4
  let size = outputSize(d)
  if need != d.info.components or size == 0:
    result = jsBadColour
  elif size > d.opts.maxSamples:
    result = jsTooLarge # the output counts against the sample limit too
  elif d.opts.scale == jscFull and not planesFit(d):
    result = jsTooLarge
  else:
    result = jsOk

proc peekJpeg*(data: openArray[byte], opts: JpegOptions = JpegOptions()): JpegResult =
  ## Reads through the first scan header without decoding samples. Once the
  ## frame and output options are accepted, a cut or damaged stream returns
  ## `jsOk` with the first frame and the marker information read so far,
  ## including density, orientation, ICC and XMP presence, and restart
  ## interval. `colour` and `inverted` follow from it, so on a cut
  ## stream they may differ from a decode of the whole file.
  ## A progressive stream gives `jsOk` (and `info.progressive`); the kinds that
  ## are not supported give their own status.
  ## Checks the frame, limits, output and colour model of `opts` as `decodeJpeg`
  ## does, including the plane, source-block and progressive memory limits.
  ## A frame refused for its size still reports its claimed width, height and
  ## component count.
  var d = JpegDecoder(opts: opts, peeking: true)
  if not hasSoi(data):
    result.status = jsNotJpeg
  else:
    d.pos = 2
    let s = walk(d, data)
    result.info = d.info
    if d.hasFrame:
      result.status = checkOutput(d)
      result.mcusTotal = d.mcusX * d.mcusY
    elif s == jsOk:
      result.status = jsNoFrame
    else:
      result.status = s

proc prepare(d: var JpegDecoder, dstLen: int): JpegStatus =
  ## Colour, output and buffer checks, then the planes: before the first scan.
  d.model = if d.opts.colour == jcDefault: d.info.colour else: d.opts.colour
  result = checkOutput(d)
  if result != jsOk:
    return
  let size = outputSize(d)
  if dstLen < size:
    return jsBufferSize
  d.inverted =
    case d.opts.inverted
    of jiAuto: d.info.inverted
    of jiYes: true
    of jiNo: false
  for i in 0 ..< d.ncomp:
    let c = d.comps[i]
    d.planes[i].setLen(c.stride * c.rows)
    d.done[i].setLen(c.gridW * c.gridH)
    for y in 0 ..< c.gridH:
      for x in 0 ..< c.gridW:
        d.done[i][y * c.gridW + x] = x >= c.bw or y >= c.bh
  if d.info.progressive:
    # Each padded source block holds 64 coefficients, zeroed between pictures.
    for i in 0 ..< d.ncomp:
      let n = d.comps[i].gridW * d.comps[i].gridH * 64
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
  d.outW = 0
  d.outH = 0
  d.mcuW = 0
  d.mcuH = 0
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
  if not hasSoi(data):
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
    result.written = outputSize(d)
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
  ## layout `opts.output` at `opts.scale` in tightly packed rows. `dst` must
  ## hold at least `outputSize(info, opts)` bytes (`jsBufferSize` otherwise; nothing is written). A
  ## picture that decodes only in part still fills the whole picture area (see
  ## the module description); `result.written` is 0 when no picture was
  ## started. The result's `info` is valid from the frame header on. It reports
  ## marker information at the first scan header, including density and EXIF
  ## orientation. The decoder writes the pixels in the stored orientation.
  ## Apply `orientPixels` to turn them for display.
  ## `dec` keeps its memory between calls, so decoding many
  ## pictures of one size allocates only the first time.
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

proc readJpeg*(
    path: string, opts = JpegOptions(output: joRgb), maxBytes = 1 shl 28
): JpegPicture {.raises: [IOError].} =
  ## Reads and decodes a JPEG file in its stored orientation. Raises `IOError`
  ## if the file cannot be opened or read. The JPEG status accompanies the
  ## pixels, including when a damaged scan gives a partial picture.
  ## Input beyond `maxBytes`, or a negative limit, returns `jsTooLarge`.
  ## The default output is RGB. Supplied options replace the default object,
  ## so `JpegOptions(scale: jscHalf)` selects half-size stored components.
  ## File reads can block.
  var data: seq[byte] = @[]
  result.status = readJpegBytes(path, maxBytes, data)
  if result.status == jsOk:
    var dec: JpegDecoder
    var decoded = decodeJpeg(dec, data, result.pixels, opts)
    if decoded.status == jsBufferSize:
      result.pixels = newSeq[byte](outputSize(decoded.info, opts))
      decoded = decodeJpeg(dec, data, result.pixels, opts)
    result.status = decoded.status
    result.info = decoded.info
    result.orientation = decoded.info.orientation
    result.pixels.setLen(decoded.written)
    if decoded.written > 0:
      result.width = outputWidth(decoded.info, opts.scale)
      result.height = outputHeight(decoded.info, opts.scale)
      result.channels = outputChannels(decoded.info, opts.output)
