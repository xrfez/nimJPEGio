## Entropy coding for first and refinement scans of progressive JPEG coefficients.

import ./[bitwriter, scanwriter]

{.push raises: [].}

const
  MaxEobRun = 0x7FFF
  CorrectionCapacity = 1000
  # libjpeg's correction-bit threshold leaves room for a full band.
  CorrectionLimit = CorrectionCapacity - 64 + 1

type
  ProgressiveBand = object
    ss, se, ah, al: int

  EobState = object
    run, pending: int
    corrections: array[CorrectionCapacity, byte]

proc putCorrections[emit: static bool](
    pass: var ScanPass[emit], dst: var seq[byte], eob: EobState, first, last: int
) =
  when emit:
    for i in first ..< last:
      pass.writer.putBits(dst, uint32(eob.corrections[i]), 1)

proc flushEobRun[emit: static bool](
    pass: var ScanPass[emit], dst: var seq[byte], slot: int, eob: var EobState
): bool =
  result = true
  if eob.run != 0:
    let size = category(eob.run) - 1
    result = pass.putSymbol(dst, hcAc, slot, byte(size shl 4))
    when emit:
      # The symbol and up to 14 extra bits can exceed putBits' 27-bit limit.
      if result:
        pass.writer.putBits(dst, uint32(eob.run), size)
        pass.putCorrections(dst, eob, 0, eob.pending)
    eob.run = 0
    eob.pending = 0

proc codeFirstDc[emit: static bool](
    pass: var ScanPass[emit],
    dst: var seq[byte],
    dc: int16,
    al: int,
    pred: var int,
    slot: int,
): bool =
  let
    value = int(dc) shr al
    diff = value - pred
    size = category(diff)
  if size <= 11:
    result = pass.putSymbol(dst, hcDc, slot, byte(size), diff, size)
    pred = value

proc codeFirstAc[emit: static bool](
    pass: var ScanPass[emit],
    dst: var seq[byte],
    blk: QuantizedBlock,
    scan: ProgressiveBand,
    slot: int,
    eob: var EobState,
): bool =
  var zeros = 0
  for k in scan.ss .. scan.se:
    let
      coef = int(blk[k])
      magnitude = abs(coef) shr scan.al
    if magnitude == 0:
      inc zeros
    else:
      let size = category(magnitude)
      if size > 10 or not pass.flushEobRun(dst, slot, eob):
        return false
      while zeros >= 16:
        if not pass.putSymbol(dst, hcAc, slot, 0xF0):
          return false
        zeros -= 16
      let value =
        if coef < 0:
          -magnitude
        else:
          magnitude
      if not pass.putSymbol(dst, hcAc, slot, byte((zeros shl 4) or size), value, size):
        return false
      zeros = 0
  result = true
  if zeros != 0:
    inc eob.run
    if eob.run == MaxEobRun:
      result = pass.flushEobRun(dst, slot, eob)

proc codeDcBlock[emit: static bool](
    pass: var ScanPass[emit],
    dst: var seq[byte],
    component: ScanComponent,
    offset: int,
    scan: ProgressiveBand,
    pred: var int,
): bool =
  if scan.ah != 0:
    when emit:
      # A dummy repeats the preceding DC bit of its component.
      if offset >= 0:
        pred = (int(component.blocks[offset][0]) shr scan.al) and 1
      pass.writer.putBits(dst, uint32(pred), 1)
    result = true
  elif offset >= 0:
    result =
      pass.codeFirstDc(dst, component.blocks[offset][0], scan.al, pred, component.table)
  else:
    # The dummy DC equals the component predictor.
    result = pass.putSymbol(dst, hcDc, component.table, 0)

proc putRefinementSymbol[emit: static bool](
    pass: var ScanPass[emit],
    dst: var seq[byte],
    slot: int,
    eob: var EobState,
    symbol: byte,
    correctionEnd: var int,
    sign = 0,
    size = 0,
): bool =
  # Bits below pending belong to earlier blocks. Flush them behind the EOB
  # symbol, then send this block's corrections behind its own symbol.
  let first = eob.pending
  if pass.flushEobRun(dst, slot, eob) and
      pass.putSymbol(dst, hcAc, slot, symbol, sign, size):
    pass.putCorrections(dst, eob, first, correctionEnd)
    correctionEnd = 0
    result = true

func lastNewCoefficient(blk: QuantizedBlock, scan: ProgressiveBand): int =
  result = scan.ss - 1
  for k in countdown(scan.se, scan.ss):
    if abs(int(blk[k])) shr scan.al == 1:
      return k

proc codeRefinedAc[emit: static bool](
    pass: var ScanPass[emit],
    dst: var seq[byte],
    blk: QuantizedBlock,
    scan: ProgressiveBand,
    slot: int,
    eob: var EobState,
): bool =
  let lastNew = lastNewCoefficient(blk, scan)
  var
    zeros = 0
    correctionEnd = eob.pending
  for k in scan.ss .. scan.se:
    let
      coef = int(blk[k])
      magnitude = abs(coef) shr scan.al
    if magnitude == 0:
      inc zeros
    else:
      while zeros >= 16 and k <= lastNew:
        if not pass.putRefinementSymbol(dst, slot, eob, 0xF0, correctionEnd):
          return false
        zeros -= 16
      if magnitude == 1:
        let symbol = byte((zeros shl 4) or 1)
        if not pass.putRefinementSymbol(
          dst, slot, eob, symbol, correctionEnd, ord(coef >= 0), 1
        ):
          return false
        zeros = 0
      else:
        when emit:
          eob.corrections[correctionEnd] = byte(magnitude and 1)
        inc correctionEnd
  result = true
  if zeros != 0 or correctionEnd > eob.pending:
    inc eob.run
    eob.pending = correctionEnd
    if eob.run == MaxEobRun or eob.pending > CorrectionLimit:
      result = pass.flushEobRun(dst, slot, eob)

func validBand(scan: ProgressiveBand, components: int): bool =
  scan.al in 0 .. 13 and (scan.ah == 0 or (scan.ah == scan.al + 1 and scan.ah <= 13)) and
  (
    (scan.ss == 0 and scan.se == 0) or
    (components == 1 and scan.ss in 1 .. 63 and scan.se in scan.ss .. 63)
  )

# First AC needs at most 63 * 26 bits, two 30-bit EOB headers and 7 carry
# bits, or 2 * ceil(1705 / 8) = 428 bytes with padding and stuffing.
# Refined AC can flush 937 pending correction bits and a 30-bit EOB header.
# Budget 17 bits for each of the 63 coefficients. A second EOB can only
# cover a trailing run of one block after a new coefficient. Its 16-bit
# symbol plus one correction bit fits the budget of one trailing position.
# With 7 carry bits, padding and stuffing take at most 2 * ceil(2045 / 8) =
# 512 bytes, including an EOB and padding at a restart or scan end.
proc walkScan[emit: static bool](
    pass: var ScanPass[emit],
    dst: var seq[byte],
    components: openArray[ScanComponent],
    frame: ScanFrame,
    restart: uint16,
    scan: ProgressiveBand,
): bool =
  var grid: ScanGrid
  if scan.validBand(components.len):
    if planScan(components, frame, grid):
      let
        isDc = scan.ss == 0
        acSlot = components[0].table # The EOB run stays zero in DC scans.
      var
        pred: array[4, int]
        eob: EobState
        mcu, restartIndex: int
      for my in 0 ..< grid.rows:
        for mx in 0 ..< grid.cols:
          if restart != 0 and mcu != 0 and mcu mod int(restart) == 0:
            if not pass.flushEobRun(dst, acSlot, eob):
              return false
            when emit:
              pass.writer.writeRestart(dst, restartIndex)
            inc restartIndex
            pred = default(typeof(pred))
          for (i, offset) in grid.blocksInMcu(components, mx, my):
            when emit:
              pass.writer.reserveBlock(dst)
            let ok =
              if isDc:
                pass.codeDcBlock(dst, components[i], offset, scan, pred[i])
              elif scan.ah == 0:
                pass.codeFirstAc(dst, components[i].blocks[offset], scan, acSlot, eob)
              else:
                pass.codeRefinedAc(dst, components[i].blocks[offset], scan, acSlot, eob)
            if not ok:
              return false
          inc mcu
      result = pass.flushEobRun(dst, acSlot, eob)

proc countProgressiveScan*(
    components: openArray[ScanComponent],
    frame: ScanFrame,
    restart: uint16,
    ss, se, ah, al: int,
    counts: var ScanCounts,
): bool =
  ## Counts Huffman symbols of a progressive scan, replacing counts on success.
  ## DC refinement uses raw bits and produces zero symbol counts.
  ## DC uses Ss = Se = 0. AC uses one component with 1 <= Ss <= Se <= 63.
  ## Ah and Al are 0..13. Ah is zero for a first scan and Al + 1 for refinement.
  ## Supply the full frame dimensions and sampling maxima.
  ## Each component store must have exactly the frame's MCU-padded block count.
  ## Returns false for invalid geometry, band, approximation or first-scan
  ## amplitude category, leaving counts unchanged.
  var
    pass: ScanPass[false]
    unused: seq[byte] = @[]
  if walkScan(
    pass,
    unused,
    components,
    frame,
    restart,
    ProgressiveBand(ss: ss, se: se, ah: ah, al: al),
  ):
    counts = pass.counts
    result = true

proc writeProgressiveScan*(
    dst: var seq[byte],
    components: openArray[ScanComponent],
    frame: ScanFrame,
    restart: uint16,
    ss, se, ah, al: int,
    codes: ScanCodes,
): bool =
  ## Appends the entropy bytes and restart markers of a progressive DC or AC scan.
  ## DC refinement needs no Huffman codes. See countProgressiveScan for validation.
  ## Returns false on invalid input or a missing Huffman code, leaving dst unchanged.
  let start = dst.len
  var pass = ScanPass[true](codes: codes, writer: initBitWriter(dst))
  if walkScan(
    pass,
    dst,
    components,
    frame,
    restart,
    ProgressiveBand(ss: ss, se: se, ah: ah, al: al),
  ):
    pass.writer.finish(dst)
    result = true
  else:
    dst.setLen(start)
