## Entropy coding for the first transmission of progressive JPEG coefficients.

import ./[bitwriter, scanwriter]

{.push raises: [].}

const MaxEobRun = 0x7FFF

type FirstScan = object
  ss, se, al: int

proc flushEobRun[emit: static bool](
    pass: var ScanPass[emit], dst: var seq[byte], slot: int, eobRun: var int
): bool =
  result = true
  if eobRun != 0:
    let
      run = eobRun
      size = category(run) - 1
    eobRun = 0
    result = pass.putSymbol(dst, hcAc, slot, byte(size shl 4))
    when emit:
      # The symbol and up to 14 extra bits can exceed putBits' 27-bit limit.
      if result:
        pass.writer.putBits(dst, uint32(run), size)

proc codeDc[emit: static bool](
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

proc codeAc[emit: static bool](
    pass: var ScanPass[emit],
    dst: var seq[byte],
    blk: QuantizedBlock,
    scan: FirstScan,
    slot: int,
    eobRun: var int,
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
      if size > 10 or not pass.flushEobRun(dst, slot, eobRun):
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
    inc eobRun
    if eobRun == MaxEobRun:
      result = pass.flushEobRun(dst, slot, eobRun)

func validBand(scan: FirstScan, components: int): bool =
  scan.al in 0 .. 13 and (
    (scan.ss == 0 and scan.se == 0) or
    (components == 1 and scan.ss in 1 .. 63 and scan.se in scan.ss .. 63)
  )

proc walkScan[emit: static bool](
    pass: var ScanPass[emit],
    dst: var seq[byte],
    components: openArray[ScanComponent],
    width, height: int,
    restart: uint16,
    scan: FirstScan,
    frameHMax, frameVMax: int,
): bool =
  var grid: ScanGrid
  if scan.validBand(components.len):
    if planScan(components, width, height, grid, frameHMax, frameVMax):
      let
        isDc = scan.ss == 0
        acSlot = components[0].table
      var
        pred: array[4, int]
        eobRun, mcu, restartIndex: int
      for my in 0 ..< grid.rows:
        for mx in 0 ..< grid.cols:
          if restart != 0 and mcu != 0 and mcu mod int(restart) == 0:
            if not pass.flushEobRun(dst, acSlot, eobRun):
              return false
            when emit:
              pass.writer.writeRestart(dst, restartIndex)
            inc restartIndex
            pred = default(typeof(pred))
          for (i, offset) in grid.blocksInMcu(components, mx, my):
            when emit:
              # An AC block costs at most 63 * 26 bits. Even with two 30-bit
              # EOB runs, 7 carry bits and 7 pad bits, stuffing takes at most
              # 2 * ceil(1712 / 8) = 428 bytes, within the 512-byte reserve.
              pass.writer.reserveBlock(dst)
            if isDc:
              let slot = components[i].table
              if offset >= 0:
                if not pass.codeDc(
                  dst, components[i].blocks[offset][0], scan.al, pred[i], slot
                ):
                  return false
              elif not pass.putSymbol(dst, hcDc, slot, 0):
                # The dummy DC equals the component predictor.
                return false
            elif not pass.codeAc(
              dst, components[i].blocks[offset], scan, acSlot, eobRun
            ):
              return false
          inc mcu
      result = pass.flushEobRun(dst, acSlot, eobRun)

proc countFirstScan*(
    components: openArray[ScanComponent],
    width, height: int,
    restart: uint16,
    ss, se, al: int,
    counts: var ScanCounts,
    frameHMax = 0,
    frameVMax = 0,
): bool =
  ## Counts symbols of a first scan (Ah = 0), replacing counts on success.
  ## DC uses Ss = Se = 0. AC uses one component with 1 <= Ss <= Se <= 63.
  ## Al is 0..13. Width and height are frame dimensions in pixels.
  ## Supply the frame sampling maxima if the selected components do not give them.
  ## Returns false for invalid geometry, band, Al, or amplitude category.
  var
    pass: ScanPass[false]
    unused: seq[byte] = @[]
  if walkScan(
    pass,
    unused,
    components,
    width,
    height,
    restart,
    FirstScan(ss: ss, se: se, al: al),
    frameHMax,
    frameVMax,
  ):
    counts = pass.counts
    result = true

proc writeFirstScan*(
    dst: var seq[byte],
    components: openArray[ScanComponent],
    width, height: int,
    restart: uint16,
    ss, se, al: int,
    codes: ScanCodes,
    frameHMax = 0,
    frameVMax = 0,
): bool =
  ## Appends the entropy bytes and restart markers of a first DC or AC scan (Ah = 0).
  ## Returns false for invalid geometry, band, Al, amplitude category or missing codes,
  ## leaving dst unchanged. See countFirstScan for the band and geometry parameters.
  let start = dst.len
  var pass = ScanPass[true](codes: codes, writer: initBitWriter(dst))
  if walkScan(
    pass,
    dst,
    components,
    width,
    height,
    restart,
    FirstScan(ss: ss, se: se, al: al),
    frameHMax,
    frameVMax,
  ):
    pass.writer.finish(dst)
    result = true
  else:
    dst.setLen(start)
