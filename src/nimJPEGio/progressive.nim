## `progressive` validates scan scripts, assembles coefficient planes, and transforms
## the completed blocks. Imports `bitreader`, `blocks`, `decoderstate`, `idct`,
## `layout`, `reducedidct`, `scanheader`, `tables`, and `types`.

import std/importutils
import
  ./[
    bitreader, blocks, decoderstate, idct, layout, reducedidct, scanheader, tables,
    types,
  ]

{.push raises: [].}

privateAccess(JpegDecoder)
privateAccess(JpegTables)

type ProgressiveScan = object
  sel: ScanSelectors
  row: ScanRow ## the row of the MCU that is decoded now
  ss, se, ah, al: int

proc progressiveComplete*(d: JpegDecoder): bool =
  ## Every coefficient of every component has been sent down to the last bit.
  result = d.hasFrame
  for i in 0 ..< d.ncomp:
    for k in 0 ..< 64:
      if d.coefAl[i][k] != 0:
        return false

proc parseProgressiveScan(
    d: JpegDecoder, data: openArray[byte], scan: var ProgressiveScan
): JpegStatus =
  ## Validates the scan header and resolves its component and table selectors.
  result = readSelectors(d, data, scan.sel)
  if result != jsOk:
    return
  let ns = scan.sel.ns
  let tail = d.sosA + 1 + 2 * ns
  let ss = int(data[tail])
  let se = int(data[tail + 1])
  let ah = int(data[tail + 2]) shr 4
  let al = int(data[tail + 2]) and 15
  let isDc = ss == 0
  # T.81 G.1.1.1.1: a DC scan has Se = 0 and may have several components; an AC scan
  # has one; the refinement of a bit follows the scan of the next higher bit
  if d.scans >= d.opts.maxScans or ss > 63 or se > 63 or ss > se or (isDc and se != 0) or
      (not isDc and ns != 1) or ah > 13 or al > 13 or (ah != 0 and al != ah - 1):
    return jsBadScan
  for i in 0 ..< ns:
    for k in ss .. se:
      let have = int(d.coefAl[scan.sel.sc[i]][k])
      if (ah == 0 and have != -1) or (ah != 0 and have != ah):
        return jsBadScan # sent before, or refined before it was sent, or a bit skipped
  for i in 0 ..< ns:
    let c = d.comps[scan.sel.sc[i]]
    if (not d.pquantSet[scan.sel.sc[i]] and not d.tabs.hasQuant[c.tq]) or
        (isDc and ah == 0 and not d.tabs.dc[scan.sel.dcSel[i]].valid) or
        (not isDc and not d.tabs.ac[scan.sel.acSel[i]].valid):
      return jsMissingTable
  scan.ss = ss
  scan.se = se
  scan.ah = ah
  scan.al = al

proc beginProgressiveScan(d: var JpegDecoder, scan: ProgressiveScan) =
  ## Records first-use tables and which coefficient bits the scan supplies.
  for i in 0 ..< scan.sel.ns:
    let ci = scan.sel.sc[i]
    if not d.pquantSet[ci]:
      d.pquantSet[ci] = true
      d.pquant[ci] = d.tabs.quant[d.comps[ci].tq]
    for k in scan.ss .. scan.se:
      d.coefAl[ci][k] = int8(scan.al)
  inc d.scans

proc decodeAcBand(
    r: var BitReader,
    data: openArray[byte],
    ac: Huff,
    ss, se, ah, al: int,
    eobrun: var int,
    store: var openArray[int16],
    base: int,
): bool =
  ## A block that ends in damaged or missing data keeps what it held; a first
  ## scan's block inside an end-of-band run is not touched, so it needs no copy.
  var saved: array[64, int16]
  let snapped = not (ah == 0 and eobrun > 0)
  if snapped:
    copyMem(addr saved[0], addr store[base], sizeof(saved))
  result =
    if ah == 0:
      decodeAcFirst(r, data, ac, ss, se, al, eobrun, store, base)
    else:
      decodeAcRefine(r, data, ac, ss, se, al, eobrun, store, base)
  if not result or r.cnt < r.fake:
    result = false
    if snapped:
      copyMem(addr store[base], addr saved[0], sizeof(saved))

proc storeIndex(d: JpegDecoder, ci, x, y: int): int {.inline.} =
  ## Where the coefficients of block `x`, `y` of component `ci` begin, or -1 when the
  ## store does not hold them. That store has every block of the picture, so its rows are
  ## the picture's and not slots.
  let gridW = d.comps[ci].gridW
  result = (y * gridW + x) * 64
  if x >= gridW or y >= d.comps[ci].gridH or result < 0 or result + 64 > d.coefs[ci].len:
    result = -1

proc decodeDcMcu(
    d: var JpegDecoder,
    data: openArray[byte],
    scan: ProgressiveScan,
    m: int,
    r: var BitReader,
    pred: var array[4, int64],
): bool =
  ## Decodes the DC of every block of MCU `m`, up to the first that fails.
  result = true
  var si = 0
  while si < scan.sel.ns and result:
    let ci = scan.sel.sc[si]
    let at = mcuBlocks(d, scan.sel, scan.row, si, m)
    for y in at.y ..< at.y + at.h:
      for x in at.x ..< at.x + at.w:
        if result:
          let base = storeIndex(d, ci, x, y)
          if base < 0:
            result = false
          elif scan.ah == 0:
            let table = scan.sel.dcSel[si]
            result = decodeDcFirst(
              r, data, d.tabs.dc[table], scan.al, pred[si], d.coefs[ci], base
            )
          else:
            decodeDcRefine(r, data, scan.al, d.coefs[ci], base)
    inc si

proc decodeAcMcu(
    d: var JpegDecoder,
    data: openArray[byte],
    scan: ProgressiveScan,
    m: int,
    r: var BitReader,
    eobrun: var int,
): bool {.inline.} =
  ## Decodes the band of the one block that MCU `m` of an AC scan is.
  let ci = scan.sel.sc[0]
  let base = storeIndex(d, ci, m - scan.row.first, scan.row.y[0])
  result = base >= 0
  if result:
    let table = scan.sel.acSel[0]
    result = decodeAcBand(
      r,
      data,
      d.tabs.ac[table],
      scan.ss,
      scan.se,
      scan.ah,
      scan.al,
      eobrun,
      d.coefs[ci],
      base,
    )

proc decodeMcu(
    d: var JpegDecoder,
    data: openArray[byte],
    scan: ProgressiveScan,
    m: int,
    r: var BitReader,
    pred: var array[4, int64],
    eobrun: var int,
): JpegStatus {.inline.} =
  ## Decodes MCU `m` into the coefficient store. The first DC scan marks its blocks,
  ## but not those of an MCU that fails.
  let isDc = scan.ss == 0
  let decoded =
    if isDc:
      decodeDcMcu(d, data, scan, m, r, pred)
    else:
      decodeAcMcu(d, data, scan, m, r, eobrun)
  if r.overrun or not decoded:
    noteFault(r)
  elif isDc and scan.ah == 0 and scan.row.held:
    markMcu(d, scan.sel, scan.row, m, good) # a block counts once its DC is known
  result = r.fault # none before this MCU: the scan leaves an interval at its first fault

proc decodeProgressiveScan(
    d: var JpegDecoder, data: openArray[byte], scan: var ProgressiveScan
): JpegStatus =
  ## Decodes the scan's MCUs into the coefficient store. After damage it goes on at the
  ## next restart marker; the result is the first fault.
  let total = mcuCount(d, scan.sel)
  let interval = if d.ri > 0: d.ri else: total
  let count = (total + interval - 1) div interval
  var r = BitReader(pos: d.sosB)
  var pred: array[4, int64]
  var eobrun = 0
  var m = 0
  var due = interval # the first MCU of the next interval
  result = jsOk
  while m < total:
    if m >= scan.row.stop:
      scan.row = scanRow(d, scan.sel, m)
    let status = decodeMcu(d, data, scan, m, r, pred, eobrun)
    if status == jsOk:
      inc m
    else:
      m = due # the rest of the interval is lost
      if result == jsOk:
        result = status
    if m == due and m < total:
      m = nextInterval(r, data, m div interval, count, result) * interval
      due = m + interval
      pred = [0'i64, 0, 0, 0]
      eobrun = 0
  d.pos = min(r.pos, data.len)

proc checkProgressiveScan*(d: JpegDecoder, data: openArray[byte]): JpegStatus =
  ## Whether `runProgScan` accepts the scan header at `d.sosA`..`d.sosB`. Needs no store.
  var scan: ProgressiveScan
  result = parseProgressiveScan(d, data, scan)

proc runProgScan*(d: var JpegDecoder, data: openArray[byte]): JpegStatus =
  ## Parses the scan header at `d.sosA`..`d.sosB`, checks it against the rules of a
  ## progressive scan script and against what the earlier scans sent, and decodes
  ## the scan into the coefficient store.
  var scan: ProgressiveScan
  result = parseProgressiveScan(d, data, scan)
  if result == jsOk:
    beginProgressiveScan(d, scan)
    result = decodeProgressiveScan(d, data, scan)

when not defined(jpegChecked):
  {.push boundChecks: off, overflowChecks: off.}

proc dequantBlock(
    store: openArray[int16], q: array[64, uint16], coef: var array[64, int32]
): bool =
  ## The 64 coefficients of a block (zigzag order, `store.len == 64`) dequantised into `coef`
  ## (natural order, limited to +-2^16); true when every AC coefficient is zero.
  const Lim = 1'i32 shl 16
  when defined(jpegChecked):
    assert store.len == 64, "dequantBlock requires the 64 coefficients of one block"

  # The caller tests that the store holds the whole block before it cuts these 64 out.
  # The other arrays have 64 places and Zigzag holds 0..63 once each. A product is at most
  # 2^15 * (2^16 - 1) in magnitude, below 2^31, so int32 holds it for every input.
  var
    scan: array[64, int32]
    any = 0'i16
  # One loop per step: GCC emits packed instructions for each but the move.
  for k in 0 ..< 64:
    scan[k] = int32(store[k]) * int32(q[k])
  for k in 0 ..< 64:
    scan[k] = min(max(scan[k], -Lim), Lim)
  # The move stays scalar. GCC unrolls an inner loop of eight, but not one of 64.
  for first in countup(0, 56, 8):
    for k in first ..< first + 8:
      coef[int(Zigzag[k])] = scan[k]
  for k in 1 ..< 64:
    any = any or store[k]
  result = any == 0

when not defined(jpegChecked):
  {.pop.}

proc finishProgressive*(d: var JpegDecoder) =
  ## The inverse transform of every block whose DC is known, from the coefficient
  ## store and the quantisation tables as the component's first scan used them, in the
  ## rows that the planes hold.
  var coef: array[64, int32]
  for ci in 0 ..< d.ncomp:
    let c = d.comps[ci]
    let rows = c.resident.blocks
    if d.pquantSet[ci] and c.gridW * rows.count <= d.states[ci].len:
      for by in rows.first ..< min(c.bh, rows.first + rows.count):
        let slot = rows.slot(by)
        let states = slot * c.gridW
        let samples = slot * c.side * c.stride
        for bx in 0 ..< min(c.bw, c.gridW):
          let base = (by * c.gridW + bx) * 64
          if d.states[ci][states + bx] != missing and base + 64 <= d.coefs[ci].len:
            let acZero =
              dequantBlock(d.coefs[ci].toOpenArray(base, base + 63), d.pquant[ci], coef)
            let offset = samples + bx * c.side
            if c.side == 8:
              idct(coef, d.planes[ci], offset, c.stride, acZero)
            else:
              reducedIdct(coef, d.planes[ci], offset, c.stride, c.side)
