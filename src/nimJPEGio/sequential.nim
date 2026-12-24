## `sequential` validates and decodes sequential scans. Imports `bitreader`, `blocks`,
## `decoderstate`, `idct`, `reducedidct`, `scanheader`, and `types`.

import std/importutils
import ./[bitreader, blocks, decoderstate, idct, reducedidct, scanheader, types]

{.push raises: [].}

privateAccess(JpegDecoder)
privateAccess(JpegTables)

type SequentialScan = object
  sel: ScanSelectors
  qt: array[4, array[64, uint16]]

proc parseSequentialScan(
    d: JpegDecoder, data: openArray[byte], scan: var SequentialScan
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
    if not d.tabs.hasQuant[c.tq] or not d.tabs.dc[scan.sel.dcSel[i]].valid or
        not d.tabs.ac[scan.sel.acSel[i]].valid:
      return jsMissingTable
    scan.qt[i] = d.tabs.quant[c.tq]

proc decodeSequentialScan(
    d: var JpegDecoder, data: openArray[byte], scan: SequentialScan
): JpegStatus =
  ## Decodes the scan's MCUs into the component planes.
  let sel = scan.sel
  let qt = scan.qt
  let total = mcuCount(d, sel)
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
      while si < sel.ns and good:
        let ci = sel.sc[si]
        let at = mcuBlocks(d, sel, si, m)
        for y in at.y ..< at.y + at.h:
          for x in at.x ..< at.x + at.w:
            if good:
              let k = readCoefBlock(
                r,
                data,
                d.tabs.dc[sel.dcSel[si]],
                d.tabs.ac[sel.acSel[si]],
                qt[si],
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
        markMcu(d, sel, m) # only once the whole MCU decoded
    inc m
  d.pos = min(r.pos, data.len)

proc runScan*(d: var JpegDecoder, data: openArray[byte]): JpegStatus =
  ## Parses the scan header at `d.sosA`..`d.sosB` and decodes the scan.
  var scan: SequentialScan
  result = parseSequentialScan(d, data, scan)
  if result != jsOk:
    return
  d.started = true
  for i in 0 ..< scan.sel.ns:
    d.comps[scan.sel.sc[i]].scanned = true
  result = decodeSequentialScan(d, data, scan)
