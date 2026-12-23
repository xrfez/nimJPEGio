## `progressive` validates scan scripts, assembles coefficient planes, and transforms
## the completed blocks. Imports `bitreader`, `blocks`, `idct`, `reducedidct`, `tables`, and `types`.

import std/importutils
import ./[bitreader, blocks, idct, reducedidct, tables, types]

{.push raises: [].}

privateAccess(JpegDecoder)
privateAccess(JpegTables)

type ProgressiveScan = object
  ns, ss, se, ah, al: int
  sc, dcSel, acSel: array[4, int]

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
    if ci < 0:
      return jsBadScan # not in the frame, or repeated in this scan
    scan.sc[i] = ci
    scan.dcSel[i] = int(data[a + 2 + 2 * i]) shr 4
    scan.acSel[i] = int(data[a + 2 + 2 * i]) and 15
    if scan.dcSel[i] > 3 or scan.acSel[i] > 3:
      return jsBadScan
    blocks += d.comps[ci].h * d.comps[ci].v
  if ns > 1 and blocks > 10:
    return jsBadScan
  let ss = int(data[a + 1 + 2 * ns])
  let se = int(data[a + 2 + 2 * ns])
  let ah = int(data[a + 3 + 2 * ns]) shr 4
  let al = int(data[a + 3 + 2 * ns]) and 15
  let isDc = ss == 0
  # T.81 G.1.1.1.1: a DC scan has Se = 0 and may have several components; an AC scan
  # has one; the refinement of a bit follows the scan of the next higher bit
  if d.scans >= d.opts.maxScans or ss > 63 or se > 63 or ss > se or (isDc and se != 0) or
      (not isDc and ns != 1) or ah > 13 or al > 13 or (ah != 0 and al != ah - 1):
    return jsBadScan
  for i in 0 ..< ns:
    for k in ss .. se:
      let have = int(d.coefAl[scan.sc[i]][k])
      if (ah == 0 and have != -1) or (ah != 0 and have != ah):
        return jsBadScan # sent before, or refined before it was sent, or a bit skipped
  for i in 0 ..< ns:
    let c = d.comps[scan.sc[i]]
    if (not d.pquantSet[scan.sc[i]] and not d.tabs.hasQuant[c.tq]) or
        (isDc and ah == 0 and not d.tabs.dc[scan.dcSel[i]].valid) or
        (not isDc and not d.tabs.ac[scan.acSel[i]].valid):
      return jsMissingTable
  scan.ns = ns
  scan.ss = ss
  scan.se = se
  scan.ah = ah
  scan.al = al
  result = jsOk

proc beginProgressiveScan(d: var JpegDecoder, scan: ProgressiveScan) =
  ## Records first-use tables and which coefficient bits the scan supplies.
  for i in 0 ..< scan.ns:
    let ci = scan.sc[i]
    if not d.pquantSet[ci]:
      d.pquantSet[ci] = true
      d.pquant[ci] = d.tabs.quant[d.comps[ci].tq]
    for k in scan.ss .. scan.se:
      d.coefAl[ci][k] = int8(scan.al)
  inc d.scans
  d.started = true

proc markDcBlocks(
    d: var JpegDecoder, scan: ProgressiveScan, m: int, interleaved: bool
) =
  ## A block counts once its DC is known.
  for si2 in 0 ..< scan.ns:
    let ci = scan.sc[si2]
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

proc decodeProgressiveScan(
    d: var JpegDecoder, data: openArray[byte], scan: ProgressiveScan
): JpegStatus =
  ## Decodes the scan's MCUs into the coefficient store.
  let ns = scan.ns
  let sc = scan.sc
  let dcSel = scan.dcSel
  let acSel = scan.acSel
  let ss = scan.ss
  let se = scan.se
  let ah = scan.ah
  let al = scan.al
  let isDc = ss == 0
  let interleaved = ns > 1
  let total =
    if interleaved:
      d.mcusX * d.mcusY
    else:
      d.comps[sc[0]].bw * d.comps[sc[0]].bh
  var r = BitReader(pos: d.sosB)
  var pred: array[4, int64]
  var eobrun = 0
  var rst = 0
  var m = 0
  result = jsOk
  while m < total and result == jsOk:
    if d.ri > 0 and m > 0 and m mod d.ri == 0:
      case syncRestart(r, data, rst)
      of rsOk:
        rst = (rst + 1) and 7
        pred = [0'i64, 0, 0, 0]
        eobrun = 0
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
              let base = (Y * gridW + X) * 64
              if X >= gridW or Y >= d.comps[ci].gridH or base < 0 or
                  base + 64 > d.coefs[ci].len:
                good = false
              elif isDc:
                if ah == 0:
                  good = decodeDcFirst(
                    r, data, d.tabs.dc[dcSel[si]], al, pred[si], d.coefs[ci], base
                  )
                else:
                  decodeDcRefine(r, data, al, d.coefs[ci], base)
              else:
                good = decodeAcBand(
                  r,
                  data,
                  d.tabs.ac[acSel[0]],
                  ss,
                  se,
                  ah,
                  al,
                  eobrun,
                  d.coefs[ci],
                  base,
                )
        inc si
      if r.cnt < r.fake:
        result = if r.ended or r.code == 0xD9: jsTruncated else: jsDamaged
      elif not good:
        result = jsDamaged
      elif isDc and ah == 0:
        markDcBlocks(d, scan, m, interleaved)
    inc m
  d.pos = min(r.pos, data.len)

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
  ## (natural order, limited to +-2^16); true when every AC coefficient is zero. The
  ## products are below 2^31 (a 16-bit value times a 16-bit one).
  const Lim = 1'i32 shl 16
  var any = 0'i16
  for k in 0 ..< 64:
    coef[int(Zigzag[k])] = min(max(int32(store[k]) * int32(q[k]), -Lim), Lim)
  for k in 1 ..< 64:
    any = any or store[k]
  result = any == 0

when not defined(jpegChecked):
  {.pop.}

proc finishProgressive*(d: var JpegDecoder, reduced: static bool) =
  ## The inverse transform of every block whose DC is known, from the coefficient
  ## store and the quantisation tables as the component's first scan used them.
  privateAccess(JpegDecoder)
  var coef: array[64, int32]
  for ci in 0 ..< d.ncomp:
    let c = d.comps[ci]
    if d.pquantSet[ci] and c.gridW * c.gridH <= d.done[ci].len:
      for by in 0 ..< min(c.bh, c.gridH):
        for bx in 0 ..< min(c.bw, c.gridW):
          let index = by * c.gridW + bx
          let base = index * 64
          if d.done[ci][index] and base + 64 <= d.coefs[ci].len:
            let acZero =
              dequantBlock(d.coefs[ci].toOpenArray(base, base + 63), d.pquant[ci], coef)
            let offset = (by * c.stride + bx) * c.side
            when reduced:
              if c.side != 8:
                reducedIdct(coef, d.planes[ci], offset, c.stride, c.side)
              else:
                idct(coef, d.planes[ci], offset, c.stride, acZero)
            else:
              idct(coef, d.planes[ci], offset, c.stride, acZero)
