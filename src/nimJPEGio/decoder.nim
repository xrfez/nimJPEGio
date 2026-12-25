## JPEG header peeking and decoding into interleaved rows.

import std/importutils
from std/algorithm import fill
import
  ./[decoderstate, layout, markers, output, progressive, segmentwalk, sequential, types]

{.push raises: [].}

privateAccess(JpegDecoder)

# ------------------------------------------------------------------ small helpers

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

func bufferBytes(w, h, ch, stride: int): int =
  ## Bytes from the start of the first row to the end of the last, 0 where
  ## `outputBytes` is, for a stride below a row and for a sum beyond `int`.
  result = outputBytes(w, h, ch)
  if result > 0 and stride != 0:
    let rowBytes = w * ch
    # Divide the room behind one row, so even a stride of high(int) cannot overflow.
    if stride >= rowBytes and h - 1 <= (high(int) - rowBytes) div stride:
      result = (h - 1) * stride + rowBytes
    else:
      result = 0

func outputWidth*(info: JpegInfo, scale: JpegScale): int {.inline.} =
  ## Output width at `scale`, rounded up, or zero for a nonpositive source width.
  scaledAxis(info.width, scale)

func outputHeight*(info: JpegInfo, scale: JpegScale): int {.inline.} =
  ## Output height at `scale`, rounded up, or zero for a nonpositive source height.
  scaledAxis(info.height, scale)

func outputSize*(info: JpegInfo, opts: JpegOptions): int {.inline.} =
  ## Bytes a buffer for the output at `opts.scale` must hold, or zero for an
  ## invalid, impossible or unrepresentable size. With `opts.stride` that is one
  ## stride for each row but the last, and the bytes of the last row. Use `peekJpeg`
  ## with `opts` to check decode limits.
  bufferBytes(
    info.outputWidth(opts.scale),
    info.outputHeight(opts.scale),
    outputChannels(info, opts.output),
    opts.stride,
  )

func pictureBytes(d: JpegDecoder): int {.inline.} =
  ## The samples of the output, without the padding of a stride.
  outputBytes(d.outW, d.outH, outputChannels(d.info, d.opts.output))

proc allDone(d: JpegDecoder): bool =
  ## Whether every block was decoded, guesses included: no scan can add to the picture.
  if d.info.progressive:
    return progressiveComplete(d)
  result = d.hasFrame
  for i in 0 ..< d.ncomp:
    for state in d.states[i]:
      if state == missing:
        return false

# ------------------------------------------------------------------ public procs

func planesFit(d: JpegDecoder): bool =
  ## Whether the full-size planes, padded to whole MCUs, are within their cap.
  ## Reduced decodes check theirs when the layout is planned.
  var padded = 0'i64
  for i in 0 ..< d.ncomp:
    let c = d.comps[i]
    padded += int64(c.stride) * int64(c.gridH) * int64(c.side)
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
  # Two components keep `jcDefault`: no rule names a model, and the caller forced none.
  let need =
    case model
    of jcDefault: 2
    of jcGrey: 1
    of jcYCbCr, jcRgb: 3
    of jcCmyk, jcYcck: 4
  let size = pictureBytes(d)
  if need != d.info.components or size == 0:
    result = jsBadColour
  elif size > d.opts.maxSamples:
    result = jsTooLarge # the output counts against the sample limit too
  elif d.opts.scale == jscFull and not planesFit(d):
    result = jsTooLarge
  elif d.opts.stride != 0 and d.opts.stride < size div d.outH:
    result = jsBadSize # the rows would overlap, or run backwards
  else:
    result = jsOk

proc peekJpeg*(data: openArray[byte], opts: JpegOptions = JpegOptions()): JpegResult =
  ## Reads through the first scan header without decoding samples. Once the
  ## frame and output options are accepted, the result is `jsOk` with the first
  ## frame and the marker information read so far, even if the stream is cut or
  ## a later segment is invalid or unsupported. The result includes density,
  ## orientation, ICC and XMP presence, and the restart interval. `colour` and
  ## `inverted` follow from the markers read, so on a cut stream they may differ
  ## from a decode of the whole file. An accepted progressive frame sets
  ## `info.progressive`. An unsupported first frame gives its own status.
  ## Checks the frame, limits, output, colour model and stride of `opts` as
  ## `decodeJpeg` into a buffer does, including the plane, source-block and
  ## progressive memory limits.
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

proc admitPicture(d: var JpegDecoder, data: openArray[byte], dstLen: int): JpegStatus =
  ## Starts just after SOI and returns `jsOk` at the first scan only if the frame,
  ## output and destination fit their limits.
  result = walk(d, data)
  if result == jsOk:
    if d.eoi:
      result = if d.hasFrame: jsNoScan else: jsNoFrame
    else:
      d.model = if d.opts.colour == jcDefault: d.info.colour else: d.opts.colour
      result = checkOutput(d)
      if result == jsOk:
        let needed = outputSize(d.info, d.opts)
        if needed == 0 or dstLen < needed: # 0: more than any buffer holds
          result = jsBufferSize

proc holdMcuRows(d: var JpegDecoder, band: RowBand) =
  ## Says which MCU rows the planes and states hold, for the picture and each component.
  d.mcuRows = band
  for i in 0 ..< d.ncomp:
    d.comps[i].resident = residentRows(band, d.comps[i].v, d.comps[i].side)

proc takeMcuRow(d: var JpegDecoder, row: int) =
  ## Gives MCU row `row` its slot in the planes and states. If it is not held yet, the row
  ## `mcuRows.count` above it loses that slot. Its blocks are missing until they are
  ## decoded, but those that only pad the picture are good: no scan needs to send them.
  ## Rows are taken from the top, each once.
  if not d.mcuRows.holds(row):
    let count = d.mcuRows.count
    holdMcuRows(d, RowBand(first: row - count + 1, count: count))
  for i in 0 ..< d.ncomp:
    let c = addr d.comps[i]
    for y in row * c.v ..< (row + 1) * c.v:
      let start = c.resident.blocks.slot(y) * c.gridW
      let sent = if y < c.bh: c.bw else: 0
      d.states[i].toOpenArray(start, start + sent - 1).fill(missing)
      d.states[i].toOpenArray(start + sent, start + c.gridW - 1).fill(good)

proc allocatePicture(d: var JpegDecoder, held: int) =
  ## Sizes planes and states for `held` MCU rows of the admitted picture, takes the first
  ## ones and resets the progressive scan state. Relies on `held in 1 .. d.mcusY`. A
  ## progressive picture and one of several scans need all rows at once, and so do
  ## `allDone` and `emit`.
  d.inverted =
    case d.opts.inverted
    of jiAuto: d.info.inverted
    of jiYes: true
    of jiNo: false
  holdMcuRows(d, RowBand(first: 0, count: held))
  for i in 0 ..< d.ncomp:
    let c = addr d.comps[i]
    d.planes[i].setLen(int(c.resident.sampleCount(c.stride)))
    d.states[i].setLen(int(c.resident.flagCount(c.gridW)))
  for row in 0 ..< held:
    takeMcuRow(d, row)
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
  d.mcuRows = RowBand()
  d.comps = default(array[4, Comp])
  d.model = jcGrey
  d.peeking = false
  d.inverted = false

proc decodeScans(d: var JpegDecoder, data: openArray[byte]): JpegStatus =
  ## Starts at the first scan with workspace ready and keeps the first fault
  ## through completion, end of image or refusal.
  result = jsOk
  while true:
    let step =
      if d.info.progressive:
        runProgScan(d, data)
      else:
        runScan(d, data)
    if result == jsOk:
      result = step
    # Only a scan whose header was accepted can leave more scans to read.
    if step notin {jsOk, jsDamaged, jsTruncated} or allDone(d):
      break
    let next = walk(d, data) # passes over what is left of a damaged scan
    if next != jsOk or d.eoi:
      if result == jsOk:
        result = next
      break

proc finishDecode(
    d: var JpegDecoder, dst: var openArray[byte], status: JpegStatus
): JpegResult =
  ## Takes the admission or scan status and reports the final outcome, emitting a
  ## picture if a scan started.
  result.status = status
  result.info = d.info
  if d.hasFrame:
    result.mcusTotal = d.mcusX * d.mcusY
  if d.started:
    if d.info.progressive:
      finishProgressive(d)
    if d.info.progressive:
      d.info.incomplete = not progressiveComplete(d)
      result.info.incomplete = d.info.incomplete
    if result.status == jsOk and not allDone(d):
      # whole scans and an end of image, with every DC sent: the script stopped there
      var dcSent = true
      for i in 0 ..< d.ncomp:
        dcSent = dcSent and d.coefAl[i][0] >= 0
      if not (d.info.progressive and d.sawEoi and dcSent):
        result.status = jsTruncated
    result.mcus = emit(d, dst)
    result.written = pictureBytes(d)
    if result.status == jsOk and result.mcus != result.mcusTotal:
      result.status = jsDamaged

proc decodeImpl(
    d: var JpegDecoder,
    data: openArray[byte],
    tables: JpegTables,
    dst: var openArray[byte],
    opts: JpegOptions,
): JpegResult =
  reset(d, tables, opts)
  if hasSoi(data):
    d.pos = 2
    var status = admitPicture(d, data, dst.len)
    if status == jsOk:
      allocatePicture(d, d.mcusY)
      status = decodeScans(d, data)
    result = finishDecode(d, dst, status)
  else:
    result.status = jsNotJpeg

proc decodeJpeg*(
    dec: var JpegDecoder,
    data: openArray[byte],
    tables: JpegTables,
    dst: var openArray[byte],
    opts: JpegOptions = JpegOptions(),
): JpegResult =
  ## Decodes the image stream `data`, using `tables` for any table the stream
  ## does not define itself, into `dst` as interleaved 8-bit samples in the
  ## layout `opts.output` at `opts.scale`. The rows are tightly packed from the top,
  ## unless `opts.stride` sets their distance or `opts.bottomUp` puts the last row
  ## first. The bytes between the rows and behind the last are never written. `dst` must
  ## hold at least `outputSize(info, opts)` bytes (`jsBufferSize` otherwise), and a stride
  ## must not be below the bytes of a row (`jsBadSize`). Neither refusal writes anything.
  ##
  ## A picture that decodes only in part (`jsDamaged`, `jsTruncated`, or a scan
  ## refused after earlier ones) is still written whole and is valid as a picture.
  ## `result.mcus` of `result.mcusTotal` MCUs are good. Each of the others is a guess
  ## or is missing. The first fault gives the status.
  ##
  ## A sequential scan goes on after a bad code, as libjpeg does. The MCUs from there
  ## to the next restart marker, or to the end of the scan, are guesses: they show what
  ## the data then decodes to, often the picture in wrong colours or out of place. An
  ## MCU that the data does not reach, or in which it ends, is missing: every colour
  ## sample of it is `opts.fill`, and its alpha in RGBA or BGRA is `opts.fillAlpha`.
  ## A progressive scan stops at a bad code, and MCUs whose DC it was to give are missing
  ## from there on. Both go on at the next restart marker, so missing MCUs can lie
  ## anywhere. The scans behind a damaged one are read too, up to a header that is refused.
  ##
  ## Nothing in the result tells the good MCUs from the guesses. There is only the
  ## count. Both have alpha 255 in RGBA and BGRA, and their samples can equal the fill.
  ## Good means decoded without a fault. Damage that still makes valid codes gives
  ## wrong samples, and a damaged or missing restart marker can put good data in
  ## the wrong place: both count as good. Data left over at the end of a scan or a
  ## restart interval is not reported.
  ## In a sequential picture the components of a good MCU at full size are exact. So
  ## is its chroma, except samples whose upsampling filter reaches another MCU: they
  ## take in the samples of a guess, and repeat the edge beside a missing one. In a
  ## progressive stream an MCU is good once its DC is decoded, so it can be
  ## coarse. A block that the damage or a cut falls inside keeps what earlier scans
  ## gave it, but later scans that refine it can give it wrong detail.
  ## `result.written` is 0 when no picture was started.
  ##
  ## The result's `info` is valid from the frame header on. It reports
  ## marker information at the first scan header, including density and EXIF
  ## orientation. The decoder writes the pixels in the stored orientation.
  ## Apply `orientPixels` to turn them for display.
  ## `dec` retains its workspace between calls and allocates when a decode
  ## needs more capacity, for example for a larger picture or for progressive
  ## coefficients even when the picture size is unchanged.
  decodeImpl(dec, data, tables, dst, opts)

proc decodeJpeg*(
    dec: var JpegDecoder,
    data: openArray[byte],
    dst: var openArray[byte],
    opts: JpegOptions = JpegOptions(),
): JpegResult =
  ## Decodes a whole JPEG file or stream that carries its own tables (a sequential
  ## frame may leave out the standard Huffman tables, as webcams do), with the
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
  ## Decodes a whole JPEG file or stream that carries its own tables (a sequential
  ## frame may leave out the standard Huffman tables, as webcams do); see the
  ## overload with `tables`.
  let none = JpegTables()
  var dec: JpegDecoder
  decodeImpl(dec, data, none, dst, opts)
