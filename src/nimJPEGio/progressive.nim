## `progressive` validates scan scripts, assembles coefficient planes, and transforms
## the completed blocks. Imports `bitreader`, `blocks`, `decoderstate`, `idct`,
## `reducedidct`, `scanheader`, `tables`, and `types`.

import std/importutils
import ./[bitreader, blocks, decoderstate, idct, reducedidct, scanheader, tables, types]

{.push raises: [].}

privateAccess(JpegDecoder)
privateAccess(JpegTables)

type ProgressiveScan = object
  sel: ScanSelectors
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
  d.started = true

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
  let sel = scan.sel
  let ss = scan.ss
  let se = scan.se
  let ah = scan.ah
  let al = scan.al
  let isDc = ss == 0
  let total = mcuCount(d, sel)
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
      while si < sel.ns and good:
        let ci = sel.sc[si]
        let gridW = d.comps[ci].gridW
        let at = mcuBlocks(d, sel, si, m)
        for y in at.y ..< at.y + at.h:
          for x in at.x ..< at.x + at.w:
            if good:
              let base = (y * gridW + x) * 64
              if x >= gridW or y >= d.comps[ci].gridH or base < 0 or
                  base + 64 > d.coefs[ci].len:
                good = false
              elif isDc:
                if ah == 0:
                  good = decodeDcFirst(
                    r, data, d.tabs.dc[sel.dcSel[si]], al, pred[si], d.coefs[ci], base
                  )
                else:
                  decodeDcRefine(r, data, al, d.coefs[ci], base)
              else:
                good = decodeAcBand(
                  r,
                  data,
                  d.tabs.ac[sel.acSel[0]],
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
        markMcu(d, sel, m) # a block counts once its DC is known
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

proc finishProgressive*(d: var JpegDecoder) =
  ## The inverse transform of every block whose DC is known, from the coefficient
  ## store and the quantisation tables as the component's first scan used them.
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
            if c.side == 8:
              idct(coef, d.planes[ci], offset, c.stride, acZero)
            else:
              reducedIdct(coef, d.planes[ci], offset, c.stride, c.side)
