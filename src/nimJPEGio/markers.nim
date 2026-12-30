## `markers` walks segments and reads frame headers and standalone tables.
## Imports `decoderstate`, `exif`, `layout`, `segmentwalk`, `tables` and `types`.

import std/importutils
import ./[decoderstate, exif, layout, segmentwalk, tables, types]

{.push raises: [].}

privateAccess(JpegDecoder)

func defaultColour(info: JpegInfo): JpegColour =
  case info.components
  of 1:
    result = jcGrey
  of 2:
    result = jcDefault # two inks, luma and alpha, ...: the file does not say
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

proc setFullGeometry(d: var JpegDecoder, hmax, vmax: int) =
  ## Count source blocks before rounding the visible sample dimensions.
  let w = d.info.width
  let h = d.info.height
  let srcMcuW = 8 * hmax
  let srcMcuH = 8 * vmax
  d.mcusX = (w + srcMcuW - 1) div srcMcuW
  d.mcusY = (h + srcMcuH - 1) div srcMcuH
  let side = 8
  d.outW = w
  d.outH = h
  d.mcuW = side * hmax
  d.mcuH = side * vmax
  for i in 0 ..< d.ncomp:
    let c = addr d.comps[i]
    c.bw = (w * c.h + srcMcuW - 1) div srcMcuW
    c.bh = (h * c.v + srcMcuH - 1) div srcMcuH
    c.gridW = d.mcusX * c.h
    c.gridH = d.mcusY * c.v
    c.side = side
    c.cw = (w * c.h * c.side + srcMcuW - 1) div srcMcuW
    c.ch = (h * c.v * c.side + srcMcuH - 1) div srcMcuH
    c.stride = c.gridW * c.side

proc setReducedGeometry(d: var JpegDecoder, plan: FramePlan) =
  let side = 8 div d.opts.scale.divisor
  d.mcusX = plan.mcusX
  d.mcusY = plan.mcusY
  d.outW = plan.width
  d.outH = plan.height
  d.mcuW = side * plan.hmax
  d.mcuH = side * plan.vmax
  for i in 0 ..< d.ncomp:
    let p = plan.planes[i]
    let c = addr d.comps[i]
    c.bw = p.bw
    c.bh = p.bh
    c.gridW = p.gridW
    c.gridH = p.gridH
    c.side = p.side
    c.cw = p.width
    c.ch = p.height
    c.stride = p.stride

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
  if nf notin 1 .. 4:
    return jsComponents
  if b - a != 6 + 3 * nf:
    return jsBadFrame
  d.info.width = w # reported even when the frame is refused, so a caller can say
  d.info.height = h # what the stream claimed
  d.info.components = nf
  if d.opts.scale == jscFull and (
    w > d.opts.maxWidth or h > d.opts.maxHeight or
    int64(w) * int64(h) * int64(nf) > int64(d.opts.maxSamples)
  ):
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
  let progressive = marker == 0xC2
  if d.opts.scale == jscFull:
    setFullGeometry(d, hmax, vmax)
  else:
    var info = d.info
    info.progressive = progressive
    # An incompatible output is reported after the frame, when colour is resolved.
    # One channel leaves the source sample limit in force even for that output.
    let channels = max(1, outputChannels(info, d.opts.output))
    let plan = planLayout(info, channels, d.opts.scale, d.opts, d.opts.maxSourceBlocks)
    if plan.status != jsOk:
      return plan.status
    setReducedGeometry(d, plan)
  d.info.precision = 8
  d.info.progressive = progressive
  d.hasFrame = true
  result = jsOk

proc finishInfo(d: var JpegDecoder) =
  d.info.inverted = d.info.components == 4 and d.info.adobe
  d.info.colour = defaultColour(d.info)
  d.info.restartInterval = d.ri

func readMetadata(info: var JpegInfo, data: openArray[byte], span: SegmentSpan) =
  let segment = segmentView(data, span)
  let a = segment.body.a
  case segment.kind
  of jkJfif:
    if segment.body.len >= 9:
      let unit =
        case data[a + 2]
        of 0: juNone
        of 1: juInch
        of 2: juCm
        else: juUnknown
      info.jfif = true
      info.density = JpegDensity(
        x: float64(be16(data, a + 3)), y: float64(be16(data, a + 5)), unit: unit
      )
  of jkExif:
    if info.exif == jeNone:
      readExif(info, data.toOpenArray(a, segment.body.b))
  of jkIcc:
    info.icc = true
  of jkXmp, jkXmpExtended:
    info.xmp = true
  else:
    discard

proc readSegment(
    d: var JpegDecoder, data: openArray[byte], span: SegmentSpan
): JpegStatus =
  ## Interprets a framed segment. `d.sosB` is 0 until the first scan header.
  let (m, a, b) = (span.marker, span.a, span.b)
  result = jsOk
  case m
  of 0xC4, 0xDB:
    if not (d.peeking and d.hasFrame):
      result =
        if m == 0xC4:
          parseDht(d.tabs, data, a, b)
        else:
          parseDqt(d.tabs, data, a, b)
  of 0xDD:
    if b - a != 2:
      result = jsBadMarker
    else:
      # Later scans use the new interval even after info is final.
      d.ri = be16(data, a)
  of 0xE0 .. 0xE2:
    if d.sosB == 0:
      readMetadata(d.info, data, span)
  of 0xEE:
    if d.sosB == 0 and b - a >= 12 and data[a] == byte('A') and data[a + 1] == byte('d') and
        data[a + 2] == byte('o') and data[a + 3] == byte('b') and
        data[a + 4] == byte('e'):
      d.info.adobe = true
      d.info.adobeTransform = int(data[a + 11])
  of 0xC0, 0xC1, 0xC2:
    result = parseSof(d, data, a, b, m)
  of 0xC9, 0xCA, 0xCC:
    result = jsArithmetic
  of 0xC3, 0xCB:
    result = jsLossless
  of 0xC5, 0xC6, 0xC7, 0xCD, 0xCE, 0xCF, 0xDE, 0xDF:
    result = jsHierarchical
  of 0xDC:
    result = jsDnl
  of 0xDA:
    if not d.hasFrame:
      result = jsNoFrame
    else:
      d.sosA = a
      d.sosB = b
  else:
    discard # APPn, COM, JPGn: skipped

proc walk*(d: var JpegDecoder, data: openArray[byte]): JpegStatus =
  ## Reads segments from `d.pos` through the next scan header (`d.sosA ..< d.sosB`)
  ## or until the end of the image (`d.eoi`) or a segment error.
  result = jsOk
  let beforeFirstScan = d.sosB == 0
  var span: SegmentSpan
  while true:
    result = nextSegment(data, d.pos, span)
    if result != jsOk:
      if result == jsNotJpeg:
        d.info.format = jfJpegLs
      break
    case span.marker
    of -1, 0xD9:
      d.eoi = true
      d.sawEoi = span.marker == 0xD9
      break
    else:
      result = readSegment(d, data, span)
      if result != jsOk or span.marker == 0xDA:
        break
  if beforeFirstScan:
    finishInfo(d)

proc readJpegTables*(data: openArray[byte], tables: var JpegTables): JpegStatus =
  ## Reads a tables-only stream (SOI, DQT and DHT segments, EOI; as in a TIFF's
  ## JPEGTables tag or a PDF's shared tables) into `tables`, which keeps what it
  ## held before except the tables the stream defines again. APPn, COM and DRI
  ## segments are skipped. A JPEG-LS frame returns `jsNotJpeg`. Other frame or
  ## scan headers return `jsBadMarker`. After a failure `tables` is unspecified
  ## and should be discarded.
  if not hasSoi(data):
    return jsNotJpeg
  var pos = 2
  var span: SegmentSpan
  result = jsOk
  while result == jsOk:
    result = nextSegment(data, pos, span)
    case span.marker
    of -1, 0xD9:
      break
    of 0xD8, 0xDA, 0xC0 .. 0xC3, 0xC5 .. 0xCB, 0xCD .. 0xCF, 0x02 .. 0xBF:
      # Tables streams reject these markers before considering their length.
      result = jsBadMarker
    else:
      if result == jsOk:
        case span.marker
        of 0xC4:
          result = parseDht(tables, data, span.a, span.b)
        of 0xDB:
          result = parseDqt(tables, data, span.a, span.b)
        else:
          discard
