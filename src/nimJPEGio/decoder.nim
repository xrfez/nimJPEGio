## JPEG header peeking, the way down a picture row by row, and decoding all of it in a call.

import std/importutils
from std/algorithm import fill
import
  ./[
    decoderstate, layout, markers, output, progressive, scanheader, segmentwalk,
    sequential, types,
  ]

{.push raises: [].}

privateAccess(JpegDecoder)

type PictureRows* = object
  ## How far a picture has come, from its first scan header on. Its MCU rows are judged from
  ## the top, one after the other, and picture rows become ready with them.
  plan*: RowPlan
  ring: bool
    ## the store holds one or two MCU rows, and each row is decoded when its turn comes;
    ## otherwise it holds all of them, and every scan is decoded before the first is judged
  scansDue: bool ## without a ring: the scans are still to be decoded
  cursor: ScanCursor ## with a ring: where its one scan stands
  across: int ## with a ring: the scan's MCUs in one MCU row
  judged: int ## MCU rows judged
  ready: int ## picture rows, from the top, that can be written
  written*: int ## picture rows, from the top, that were written
  mcus: int ## good MCUs in the rows judged
  anyMissing: bool ## whether one of those rows misses an MCU
  status*: JpegStatus ## the first fault so far, or why no picture was started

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
  ## invalid, impossible or unrepresentable size, or a stride below the bytes of a row.
  ## With `opts.stride` that is one stride for each row but the last, and the bytes
  ## of the last row. Use `peekJpeg` with `opts` to check decode limits.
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
  ## Whether the colour model, the output and the stride fit the stream, and the output
  ## and the planes are within their limits; peek and decode agree through this one test.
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

proc peekJpegPrefix*(
    data: openArray[byte], opts: JpegOptions, needsMore: var bool
): JpegResult =
  ## Peeks at the bytes available and reports whether more can change the result.
  var d = JpegDecoder(opts: opts, peeking: true)
  d.info.format = prefixFormat(data, needsMore)
  if d.info.format != jfJpeg:
    result.status = jsNotJpeg
  else:
    d.pos = 2
    let s = walk(d, data)
    # A prefix may end between markers, even after an accepted frame.
    needsMore = needsMore or s == jsTruncated or (d.eoi and not d.sawEoi)
    if d.hasFrame:
      result.status = checkOutput(d)
      result.mcusTotal = d.mcusX * d.mcusY
    elif s == jsOk:
      result.status = jsNoFrame
    else:
      result.status = s
  result.info = d.info

proc peekJpeg*(data: openArray[byte], opts: JpegOptions = JpegOptions()): JpegResult =
  ## Reads through the first scan header without decoding samples. Once the
  ## frame and output options are accepted, the result is `jsOk` with the first
  ## frame and the marker information read so far, even if the stream is cut or
  ## a later segment is invalid or unsupported. The result includes density,
  ## orientation, ICC and XMP presence, and the restart interval. `colour` and
  ## `inverted` follow from the markers read, so on a cut stream they may differ
  ## from a decode of the whole file. An accepted progressive frame sets
  ## `info.progressive`. An unsupported first frame gives its own status.
  ## A JPEG-LS stream returns `jsNotJpeg`.
  ## Checks the frame, limits, output, colour model and stride of `opts` as
  ## `decodeJpeg` into a buffer does, including the plane, source-block and
  ## progressive memory limits.
  ## A frame refused for its size still reports its claimed width, height and
  ## component count. `info.format` is set even without a frame.
  var needsMore: bool
  result = peekJpegPrefix(data, opts, needsMore)

proc holdMcuRows(d: var JpegDecoder, band: RowBand) =
  ## Says which MCU rows the planes and states hold, for the picture and each component.
  d.mcuRows = band
  for i in 0 ..< d.ncomp:
    d.comps[i].resident = residentRows(band, d.comps[i].v, d.comps[i].side)

proc takeMcuRow(d: var JpegDecoder, row: int) =
  ## Gives MCU row `row` its slot in the planes and states. If it is not held yet, the row
  ## `mcuRows.count` above it loses that slot. Its blocks are missing until they are
  ## decoded, but those that only pad the picture are good: no scan needs to send them.
  ## Rows are taken from the top. Taking one again before it is decoded changes nothing.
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
  ## Sizes planes and states for `held` MCU rows of the admitted picture and takes the first
  ## ones. Relies on `held in 1 .. d.mcusY`. A progressive picture and one of several scans
  ## need all rows at once, and so does `allDone`.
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
  # What the scans of a progressive picture have sent. The first is checked against it.
  d.scans = 0
  for i in 0 .. 3:
    d.pquantSet[i] = false
    for k in 0 ..< 64:
      d.coefAl[i][k] = -1

proc admitPicture*(
    d: var JpegDecoder, data: openArray[byte], tables: JpegTables, opts: JpegOptions
): JpegStatus =
  ## Resets the decoder and reads the headers. Returns `jsOk` at the first scan, only if
  ## the frame and the output fit their limits. The size of a buffer is not looked at.
  reset(d, tables, opts)
  d.info.format = identifyFormat(data)
  if d.info.format == jfJpeg:
    d.pos = 2
    result = walk(d, data)
    if result == jsOk:
      if d.eoi:
        result = if d.hasFrame: jsNoScan else: jsNoFrame
      else:
        d.model = if d.opts.colour == jcDefault: d.info.colour else: d.opts.colour
        result = checkOutput(d)
  else:
    result = jsNotJpeg

proc decodeScans(d: var JpegDecoder, data: openArray[byte]): JpegStatus =
  ## Starts at the first scan, with a store of all rows, and keeps the first fault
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

func finalStatus(d: JpegDecoder, picture: PictureRows): JpegStatus =
  ## The status of a started picture, once all its rows are judged: its first fault, or
  ## what is wrong with a picture whose scans had none.
  result = picture.status
  let complete =
    if d.info.progressive:
      not d.info.incomplete
    else:
      not picture.anyMissing
  if result == jsOk and not complete:
    # whole scans and an end of image, with every DC sent: the script stopped there
    var dcSent = true
    for i in 0 ..< d.ncomp:
      dcSent = dcSent and d.coefAl[i][0] >= 0
    if not (d.info.progressive and d.sawEoi and dcSent):
      result = jsTruncated
  if result == jsOk and picture.mcus != d.mcusX * d.mcusY:
    result = jsDamaged

proc startPicture*(
    d: var JpegDecoder,
    data: openArray[byte],
    wholeStore: bool,
    picture: var PictureRows,
) =
  ## Stands at the first scan of the admitted picture. Chooses its store by the header of
  ## that scan, and sizes it. A sequential scan that holds every component gets a ring,
  ## unless `wholeStore` asks for all rows at once. No scan is decoded yet.
  ## `picture.status` is `jsOk` if there is a picture, and otherwise why its first scan was
  ## refused.
  var scan: SequentialScan
  if d.info.progressive:
    picture.status = checkProgressiveScan(d, data)
  else:
    # What is parsed here serves the ring alone. For a store of all rows the header is
    # only checked: `decodeScans` parses it again, like that of every later scan.
    picture.status = parseSequentialScan(d, data, scan)
    picture.ring = scan.sel.ns == d.ncomp and not wholeStore
  if picture.status == jsOk:
    picture.plan = planRows(d)
    let held =
      if not picture.ring:
        d.mcusY
      elif picture.plan.reachesOver:
        min(2, d.mcusY)
      else:
        1
    allocatePicture(d, held)
    prepareRows(d, picture.plan)
    if picture.ring:
      picture.cursor = startScan(d, scan)
      picture.across = mcusPerRow(d, scan.sel)
    else:
      picture.scansDue = true

proc readyMcuRow(d: var JpegDecoder, data: openArray[byte], picture: var PictureRows) =
  ## Judges the next MCU row of a started picture and moves `picture.ready` on. In a ring
  ## the row is decoded first; without one, every scan before the first row. The rows that
  ## were ready before have to be written by then: in a ring the new row takes the place of
  ## the oldest. `data` is the same in every call.
  let row = picture.judged
  if picture.scansDue:
    picture.scansDue = false
    picture.status = decodeScans(d, data)
    if d.info.progressive:
      finishProgressive(d)
      d.info.incomplete = not progressiveComplete(d)
  elif picture.ring:
    takeMcuRow(d, row)
    # Behind damage the scan can go on further down. The row, or its first part, is then
    # left as it was taken: missing.
    discard decodeUntil(d, data, picture.cursor, (row + 1) * picture.across)
    picture.status = picture.cursor.fault
  picture.mcus += judgeMcuRow(d, row)
  picture.anyMissing = picture.anyMissing or d.anyMissing(row)
  inc picture.judged
  picture.ready = d.readyRows(picture.plan, picture.judged)

proc writeRows*(
    d: var JpegDecoder,
    data: openArray[byte],
    picture: var PictureRows,
    count: int,
    dst: var openArray[byte],
) =
  ## Writes the next `count` rows of a started picture to `dst`, whatever faults its scans
  ## have. Relies on so many being left, and on `dst` having room for them. `data` is the
  ## same in every call and shares no memory with `dst`, unless all rows are held and
  ## written at once.
  let batch = picture.written ..< picture.written + count
  while picture.written <= batch.b:
    if picture.written == picture.ready:
      readyMcuRow(d, data, picture)
    let stop = min(picture.ready, batch.b + 1)
    emitRows(d, picture.plan, picture.written ..< stop, batch, dst)
    picture.written = stop

func outcome*(d: JpegDecoder, picture: PictureRows): JpegResult =
  ## The result of a picture as far as its rows are judged, or of a refused one, with
  ## `written` 0.
  result = JpegResult(status: picture.status, info: d.info, mcus: picture.mcus)
  if d.hasFrame:
    result.mcusTotal = d.mcusX * d.mcusY
    if picture.judged == d.mcusY:
      result.status = finalStatus(d, picture)

func overlap*(a, b: openArray[byte]): bool =
  ## Whether the two share a byte of memory.
  if a.len == 0 or b.len == 0:
    result = false
  else:
    let first = cast[uint](addr a[0])
    let second = cast[uint](addr b[0])
    result =
      if first <= second:
        second - first < uint(a.len)
      else:
        first - second < uint(b.len)

proc decodeImpl(
    d: var JpegDecoder,
    data: openArray[byte],
    tables: JpegTables,
    dst: var openArray[byte],
    opts: JpegOptions,
    wholeStore = false,
): JpegResult =
  ## `wholeStore` keeps every row where a ring would do, with the same result. The tests
  ## compare the two.
  var picture = PictureRows(status: admitPicture(d, data, tables, opts))
  if picture.status == jsOk:
    let needed = outputSize(d.info, opts)
    if needed == 0 or dst.len < needed: # 0: more than any buffer holds
      picture.status = jsBufferSize
    else:
      # A ring writes rows while the scan is still read, so it may not write over the scan.
      startPicture(d, data, wholeStore or overlap(data, dst), picture)
  var written = 0
  if picture.status == jsOk:
    writeRows(d, data, picture, d.outH, dst)
    written = pictureBytes(d)
  result = outcome(d, picture)
  result.written = written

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
  ## With `opts.fillGuesses` a guess is filled like a missing MCU, so in RGBA and BGRA
  ## an alpha other than 255 in `opts.fillAlpha` tells the good MCUs from the rest.
  ## Without it nothing in the result tells the good MCUs from the guesses: there is only
  ## the count, and both have alpha 255. Samples of either can equal the fill.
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
  ## The result's `info.format` is set even without a frame. `info` reports
  ## picture metadata at the first scan header, including density and EXIF
  ## orientation. The decoder writes the pixels in the stored orientation.
  ## Apply `orientPixels` to turn them for display. It needs tightly packed rows from
  ## the top, so not a buffer read with `stride` or `bottomUp`.
  ## `data` and `dst` may overlap. The result is the same, but the decode then needs
  ## working memory for the whole picture. That they share memory is seen by its address
  ## alone: do not pass two mappings of the same pages of a file. Otherwise a sequential
  ## picture whose first scan holds every component needs working memory for one or two
  ## rows of MCUs only.
  ## For a picture whose pixels do not fit in memory, use `startRows` and `nextRows`.
  ## `dec` retains its workspace between calls and allocates when a decode
  ## needs more capacity, for example for a wider picture, for one of several scans or
  ## for progressive coefficients, even when the picture size is unchanged.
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
