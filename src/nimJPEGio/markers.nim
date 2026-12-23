## `markers` walks segments and reads frame headers and standalone tables.
## Imports `layout`, `tables` and `types`.

import std/importutils
import ./[layout, tables, types]

{.push raises: [].}

privateAccess(JpegDecoder)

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
    c.rows = c.gridH * c.side

proc setReducedGeometry(d: var JpegDecoder, plan: JpegLayout) =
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
    c.rows = p.rows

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

proc readSegment(d: var JpegDecoder, data: openArray[byte], m: int): JpegStatus =
  ## Reads the segment of marker `m` and moves `d.pos` past it. `d.sosB` is 0 until the
  ## first scan header: what comes later is not reported in `d.info`.
  let remaining = data.len - d.pos
  if remaining < 2:
    result = jsTruncated
  else:
    let len = be16(data, d.pos)
    if len < 2:
      result = jsBadMarker
    elif len > remaining:
      result = jsTruncated
    else:
      let a = d.pos + 2
      let b = d.pos + len
      d.pos = b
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
        if len != 4:
          result = jsBadMarker
        else:
          # Later scans use the new interval even after info is final.
          d.ri = be16(data, a)
      of 0xE0:
        if d.sosB == 0 and b - a >= 14 and data[a] == byte('J') and
            data[a + 1] == byte('F') and data[a + 2] == byte('I') and
            data[a + 3] == byte('F') and data[a + 4] == 0:
          d.info.jfif = true
      of 0xEE:
        if d.sosB == 0 and b - a >= 12 and data[a] == byte('A') and
            data[a + 1] == byte('d') and data[a + 2] == byte('o') and
            data[a + 3] == byte('b') and data[a + 4] == byte('e'):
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
      of 0xC8, 0x02 .. 0xBF:
        result = jsBadMarker
      of 0xDA:
        if not d.hasFrame:
          result = jsNoFrame
        else:
          d.sosA = a
          d.sosB = b
      else:
        discard # APPn, COM, JPGn: skipped

proc walk*(d: var JpegDecoder, data: openArray[byte]): JpegStatus =
  ## Reads segments from `d.pos` through the next scan header (`d.sosA`..`d.sosB`)
  ## or until the end of the image (`d.eoi`) or a segment error.
  result = jsOk
  let beforeFirstScan = d.sosB == 0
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
    else:
      result = readSegment(d, data, m)
      stop = result != jsOk or m == 0xDA
  if beforeFirstScan:
    finishInfo(d)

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
