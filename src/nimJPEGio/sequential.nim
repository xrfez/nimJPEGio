## `sequential` validates and decodes sequential scans. Imports `bitreader`, `blocks`,
## `decoderstate`, `idct`, `reducedidct`, `scanheader`, `tables`, and `types`.

import std/importutils
import ./[bitreader, blocks, decoderstate, idct, reducedidct, scanheader, tables, types]

{.push raises: [].}

privateAccess(JpegDecoder)
privateAccess(JpegTables)

type SequentialScan = object
  sel: ScanSelectors
  qt: array[4, array[64, uint16]]

proc parseSequentialScan(
    d: var JpegDecoder, data: openArray[byte], scan: var SequentialScan
): JpegStatus =
  ## Validates the scan header and resolves its component and table selectors.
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
    m: int,
    r: var BitReader,
    pred: var array[4, int64],
    coef: var array[64, int32],
): JpegStatus {.inline.} =
  ## Decodes MCU `m` into the component planes and marks its blocks. An MCU that fails
  ## is not marked. `coef` is all zeros before and after.
  var good = true
  var si = 0
  while si < scan.sel.ns and good:
    let ci = scan.sel.sc[si]
    let at = mcuBlocks(d, scan.sel, si, m)
    for y in at.y ..< at.y + at.h:
      for x in at.x ..< at.x + at.w:
        if good:
          let k = readCoefBlock(
            r,
            data,
            d.tabs.dc[scan.sel.dcSel[si]],
            d.tabs.ac[scan.sel.acSel[si]],
            scan.qt[si],
            pred[si],
            coef,
          )
          if k < 0 or x >= d.comps[ci].gridW or y >= d.comps[ci].gridH:
            good = false
            for i in 0 ..< 64:
              coef[i] = 0
          else:
            let stride = d.comps[ci].stride
            let side = d.comps[ci].side
            let base = (y * stride + x) * side
            if side == 8:
              idct(coef, d.planes[ci], base, stride, k == 0)
            else:
              reducedIdct(coef, d.planes[ci], base, stride, side)
    inc si
  if r.cnt < r.fake:
    result = if r.ended or r.code == 0xD9: jsTruncated else: jsDamaged
  elif not good:
    result = jsDamaged
  else:
    result = jsOk
    markMcu(d, scan.sel, m) # only once the whole MCU decoded

proc decodeSequentialScan(
    d: var JpegDecoder, data: openArray[byte], scan: SequentialScan
): JpegStatus =
  ## Decodes the scan's MCUs into the component planes. After damage it goes on at the
  ## next restart marker; the result is the first fault.
  let total = mcuCount(d, scan.sel)
  let interval = if d.ri > 0: d.ri else: total
  let count = (total + interval - 1) div interval
  var r = BitReader(pos: d.sosB)
  var pred: array[4, int64]
  var coef: array[64, int32]
  var m = 0
  var due = interval # the first MCU of the next interval
  result = jsOk
  while m < total:
    let status = decodeMcu(d, data, scan, m, r, pred, coef)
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
  d.pos = min(r.pos, data.len)

proc runScan*(d: var JpegDecoder, data: openArray[byte]): JpegStatus =
  ## Parses the scan header at `d.sosA ..< d.sosB` and decodes the scan.
  var scan: SequentialScan
  result = parseSequentialScan(d, data, scan)
  if result != jsOk:
    return
  d.started = true
  for i in 0 ..< scan.sel.ns:
    d.comps[scan.sel.sc[i]].scanned = true
  result = decodeSequentialScan(d, data, scan)
