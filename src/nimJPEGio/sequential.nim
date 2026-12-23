## `sequential` validates and decodes sequential scans. Imports `bitreader`, `blocks`,
## `idct`, `reducedidct`, and `types`.

import std/importutils
import ./[bitreader, blocks, idct, reducedidct, types]

{.push raises: [].}

privateAccess(JpegDecoder)
privateAccess(JpegTables)

type SequentialScan = object
  ns: int
  sc, dcSel, acSel: array[4, int]
  qt: array[4, array[64, uint16]]

proc parseSequentialScan(
    d: JpegDecoder, data: openArray[byte], scan: var SequentialScan
): JpegStatus =
  ## Validates the scan header and resolves its component and table selectors.
  let a = d.sosA
  let b = d.sosB
  if b - a < 1:
    return jsBadScan
  let ns = int(data[a])
  if ns < 1 or ns > d.ncomp or b - a != 1 + 2 * ns + 3:
    return jsBadScan
  var blocks = 0
  for i in 0 ..< ns:
    let id = int(data[a + 1 + 2 * i])
    var ci = -1
    for j in 0 ..< d.ncomp:
      if d.comps[j].id == id:
        ci = j
    for j in 0 ..< i:
      if scan.sc[j] == ci:
        ci = -1
    if ci < 0 or d.comps[ci].scanned:
      return jsBadScan # not in the frame, repeated here, or already scanned
    scan.sc[i] = ci
    scan.dcSel[i] = int(data[a + 2 + 2 * i]) shr 4
    scan.acSel[i] = int(data[a + 2 + 2 * i]) and 15
    if scan.dcSel[i] > 3 or scan.acSel[i] > 3:
      return jsBadScan
    blocks += d.comps[ci].h * d.comps[ci].v
  if ns > 1 and blocks > 10:
    return jsBadScan
  for i in 0 ..< ns:
    let c = d.comps[scan.sc[i]]
    if not d.tabs.hasQuant[c.tq] or not d.tabs.dc[scan.dcSel[i]].valid or
        not d.tabs.ac[scan.acSel[i]].valid:
      return jsMissingTable
    scan.qt[i] = d.tabs.quant[c.tq]
  scan.ns = ns
  result = jsOk

proc markSequentialMcu(
    d: var JpegDecoder, components: array[4, int], count, m: int, interleaved: bool
) =
  ## Marks the blocks only after the entire MCU decoded successfully.
  for i in 0 ..< count:
    let ci = components[i]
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
    let gridW = d.comps[ci].gridW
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

proc decodeSequentialScan(
    d: var JpegDecoder,
    data: openArray[byte],
    scan: SequentialScan,
    reduced: static bool,
): JpegStatus =
  ## Decodes the scan's MCUs into the component planes.
  privateAccess(JpegDecoder)
  privateAccess(JpegTables)
  let ns = scan.ns
  let sc = scan.sc
  let dcSel = scan.dcSel
  let acSel = scan.acSel
  let qt = scan.qt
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
        let gridW = d.comps[ci].gridW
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
              if k < 0 or X >= gridW or Y >= d.comps[ci].gridH:
                good = false
                for i in 0 ..< 64:
                  coef[i] = 0
              else:
                let stride = d.comps[ci].stride
                let side = d.comps[ci].side
                let base = (Y * stride + X) * side
                when reduced:
                  if side != 8:
                    reducedIdct(coef, d.planes[ci], base, stride, side)
                  else:
                    idct(coef, d.planes[ci], base, stride, k == 0)
                else:
                  idct(coef, d.planes[ci], base, stride, k == 0)
        inc si
      if r.cnt < r.fake:
        result = if r.ended or r.code == 0xD9: jsTruncated else: jsDamaged
      elif not good:
        result = jsDamaged
      else:
        markSequentialMcu(d, sc, ns, m, interleaved)
    inc m
  d.pos = min(r.pos, data.len)

proc runScan*(
    d: var JpegDecoder, data: openArray[byte], reduced: static bool
): JpegStatus =
  ## Parses the scan header at `d.sosA`..`d.sosB` and decodes the scan.
  privateAccess(JpegDecoder)
  var scan: SequentialScan
  result = parseSequentialScan(d, data, scan)
  if result != jsOk:
    return
  d.started = true
  for i in 0 ..< scan.ns:
    d.comps[scan.sc[i]].scanned = true
  result = decodeSequentialScan(d, data, scan, reduced)
