## `sequential` validates and decodes sequential scans. Imports `bitreader`, `blocks`,
## `decoderstate`, `idct`, `reducedidct`, `scanheader`, `tables`, and `types`.

import std/importutils
import ./[bitreader, blocks, decoderstate, idct, reducedidct, scanheader, tables, types]

{.push raises: [].}

privateAccess(JpegDecoder)
privateAccess(JpegTables)

type
  SequentialScan* = object ## An accepted scan header.
    sel*: ScanSelectors ## its components, for how many of its MCUs lie in a row
    qt: array[4, array[64, uint16]]

  ScanCursor* = object
    ## Where the decode of a scan stands: always between two MCUs, with the restart
    ## marker between them already passed.
    scan: SequentialScan
    total, interval: int ## MCUs in the scan and between restart markers
    r: BitReader
    pred: array[4, int64]
    m: int ## the next MCU, at or past `total` once the scan has ended
    due: int ## the first MCU of the next interval
    fault*: JpegStatus ## the scan's first fault

proc parseSequentialScan*(
    d: var JpegDecoder, data: openArray[byte], scan: var SequentialScan
): JpegStatus =
  ## Validates the scan header at `d.sosA ..< d.sosB` and resolves its component and table
  ## selectors. It needs no planes or states, and reading a header again gives the same.
  result = readSelectors(d, data, scan.sel)
  if result != jsOk:
    return
  for i in 0 ..< scan.sel.ns:
    if d.comps[scan.sel.sc[i]].scanned:
      return jsBadScan
  for i in 0 ..< scan.sel.ns:
    let c = d.comps[scan.sel.sc[i]]
    if not d.tabs.hasQuant[c.tq] or
        not resolveSequentialHuff(d.tabs, scan.sel.dcSel[i], scan.sel.acSel[i]):
      return jsMissingTable
    scan.qt[i] = d.tabs.quant[c.tq]

proc decodeMcu(
    d: var JpegDecoder,
    data: openArray[byte],
    scan: SequentialScan,
    row: ScanRow,
    m: int,
    r: var BitReader,
    pred: var array[4, int64],
    coef: var array[64, int32],
): BlockState {.inline.} =
  ## Decodes MCU `m` of `row`, which the store holds, into the component planes and marks
  ## its blocks. If the data ends inside it, the blocks stay missing, as they were, though
  ## the planes may hold samples of them. Behind a bad code everything up to the next
  ## restart marker is a guess, marked `leftOut` if `opts.fillGuesses` asks for that. The
  ## result is `guess` then too, so the scan is read the same way. The reader has the
  ## fault. `coef` is all zeros before and after.
  for si in 0 ..< scan.sel.ns:
    let ci = scan.sel.sc[si]
    let at = mcuBlocks(d, scan.sel, row, si, m)
    for y in row.slot[si] ..< row.slot[si] + at.h:
      for x in at.x ..< at.x + at.w:
        let k = readCoefBlock(
          r,
          data,
          d.tabs.dc[scan.sel.dcSel[si]],
          d.tabs.ac[scan.sel.acSel[si]],
          scan.qt[si],
          pred[si],
          coef,
        )
        let stride = d.comps[ci].stride
        let side = d.comps[ci].side
        let base = (y * stride + x) * side
        if side == 8:
          idct(coef, d.planes[ci], base, stride, k == 0)
        else:
          reducedIdct(coef, d.planes[ci], base, stride, side)
  if r.overrun:
    noteFault(r)
    result = missing
  else:
    result = if r.fault == jsOk: good else: guess
    let state = if result == guess and d.opts.fillGuesses: leftOut else: result
    markMcu(d, scan.sel, row, m, state) # only once the whole MCU decoded

proc startScan*(d: var JpegDecoder, scan: SequentialScan): ScanCursor =
  ## Marks the accepted scan's components as sent and stands before its first MCU.
  for i in 0 ..< scan.sel.ns:
    d.comps[scan.sel.sc[i]].scanned = true
  let total = mcuCount(d, scan.sel)
  let interval = if d.ri > 0: d.ri else: total
  result = ScanCursor(
    scan: scan,
    total: total,
    interval: interval,
    r: BitReader(pos: d.sosB),
    due: interval,
    fault: jsOk,
  )

proc decodeUntil*(
    d: var JpegDecoder, data: openArray[byte], cursor: var ScanCursor, limit: int
): bool =
  ## Decodes the scan's MCUs before `limit` into the component planes and returns whether
  ## the scan has ended. `data` is the same in every call for one cursor. It stops too
  ## before a row of MCUs that the store does not hold.
  ##
  ## It goes on after a bad code, and where the data of an interval ends too soon at the
  ## next restart marker. That can lie past `limit`: the cursor then stays there, and a
  ## call with a limit it has reached decodes nothing. `d.pos` moves when the scan ends.
  let stop = min(limit, cursor.total)
  if cursor.m < stop:
    let count = (cursor.total + cursor.interval - 1) div cursor.interval
    # The reader, the predictors and the place are copies: 0.5% fewer instructions than
    # through `cursor`. Only `m` can stay in a register, because the block reader takes the
    # address of the others. `due`, `fault` and `total` are read through the cursor.
    var r = cursor.r
    var pred = cursor.pred
    var m = cursor.m
    var row = scanRow(d, cursor.scan.sel, m)
    var coef: array[64, int32]
    while m < stop:
      if m >= row.stop: # by one, or by an interval that was lost
        row = scanRow(d, cursor.scan.sel, m)
      if not row.held:
        break # its slot holds the samples of another row
      if decodeMcu(d, data, cursor.scan, row, m, r, pred, coef) == missing:
        m = cursor.due # the rest of the interval is lost
      else:
        inc m
      if cursor.fault == jsOk:
        cursor.fault = r.fault
      if m == cursor.due and m < cursor.total:
        m =
          nextInterval(r, data, m div cursor.interval, count, cursor.fault) *
          cursor.interval
        cursor.due = m + cursor.interval
        pred = [0'i64, 0, 0, 0]
    cursor.r = r
    cursor.pred = pred
    cursor.m = m
    if m >= cursor.total:
      d.pos = min(r.pos, data.len)
  result = cursor.m >= cursor.total

proc runScan*(d: var JpegDecoder, data: openArray[byte]): JpegStatus =
  ## Parses the scan header at `d.sosA ..< d.sosB` and decodes the scan, for which the
  ## store holds every row. The result is why the header was refused, or the scan's first
  ## fault.
  var scan: SequentialScan
  result = parseSequentialScan(d, data, scan)
  if result == jsOk:
    var cursor = startScan(d, scan)
    discard decodeUntil(d, data, cursor, cursor.total)
    result = cursor.fault
