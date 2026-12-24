## Sequential JPEG entropy coding and shared scan geometry and symbol output.

import std/[bitops, endians]
import ./[bitwriter, huffcode]

{.push raises: [].}

type
  QuantizedBlock* = array[64, int16] ## One quantized 8x8 block in zigzag order.

  ScanComponent* = object
    ## One scan component, in scan order. Stores are padded to whole frame MCUs,
    ## in block-row order. Only the visible blocks need initialized coefficients.
    hSamp*, vSamp*: int
    table*: int ## DC and AC table slot, 0 for luma or 1 for chroma.
    blocks*: seq[QuantizedBlock]

  HuffClass* = enum
    ## The two classes of JPEG Huffman symbols.
    hcDc
    hcAc

  ScanCodes* = array[HuffClass, array[2, HuffCodes]] ## Code tables by class and slot.

  ScanCounts* = array[HuffClass, array[2, array[257, int64]]]
    ## Symbol frequencies by class and slot, with entry 256 reserved.

  ScanFrame* = object
    ## Frame dimensions in pixels and the sampling maxima over all frame components.
    width*, height*, hMax*, vMax*: int

  ComponentGrid = object
    width, height, stride: int

  ScanGrid* = object
    ## Validated scan geometry, including each selected component's padded stride.
    cols*, rows*: int ## Scan MCUs, one block per MCU for a single component.
    planes: array[4, ComponentGrid]

  ScanPass*[emit: static bool] = object
    ## The state for counting or emitting Huffman symbols, selected at compile time.
    when emit:
      codes*: ScanCodes
      writer*: BitWriter
    else:
      counts*: ScanCounts

func ceilDiv(n, d: int): int {.inline.} =
  1 + (n - 1) div d

func planScanImpl(
    components: openArray[ScanComponent],
    frame: ScanFrame,
    grid: var ScanGrid,
    exact: static bool,
): bool =
  let (width, height, hMax, vMax) = (frame.width, frame.height, frame.hMax, frame.vMax)
  if components.len in 1 .. 4 and width in 1 .. 65535 and height in 1 .. 65535 and
      hMax in 1 .. 4 and vMax in 1 .. 4:
    var mcuBlocks = 0
    for c in components:
      if c.hSamp notin 1 .. hMax or c.vSamp notin 1 .. vMax or c.table notin 0 .. 1:
        return false
      mcuBlocks += c.hSamp * c.vSamp
    # T.81 B.2.3: an interleaved MCU holds at most 10 blocks.
    if components.len > 1 and mcuBlocks > 10:
      return false
    let frameCols = ceilDiv(width, 8 * hMax)
    let frameRows = ceilDiv(height, 8 * vMax)
    for i in 0 ..< components.len:
      # pairs yields by value and copies the block seq.
      template c(): untyped =
        components[i]

      # Both padded component axes are at most 8195 blocks, including rounding.
      let stride = frameCols * c.hSamp
      let spare = c.blocks.len - stride * frameRows * c.vSamp
      if spare < 0 or (exact and spare > 0):
        return false
      grid.planes[i] = ComponentGrid(
        width: ceilDiv(width * c.hSamp, 8 * hMax),
        height: ceilDiv(height * c.vSamp, 8 * vMax),
        stride: stride,
      )
    if components.len == 1:
      grid.cols = grid.planes[0].width
      grid.rows = grid.planes[0].height
    else:
      grid.cols = frameCols
      grid.rows = frameRows
    result = true

func planScan*(
    components: openArray[ScanComponent], frame: ScanFrame, grid: var ScanGrid
): bool =
  ## Validates the selected components against the full frame and plans their scan.
  ## Both sampling maxima are required in 1..4. Stores must be exactly MCU-padded.
  result = planScanImpl(components, frame, grid, exact = true)

iterator blocksInMcu*(
    grid: ScanGrid, components: openArray[ScanComponent], mx, my: int
): tuple[component, offset: int] =
  ## Yields component indices and store offsets in MCU order. A dummy block
  ## has offset -1. Use the components that were passed to planScan.
  let interleaved = components.len > 1
  for i in 0 ..< components.len:
    let
      plane = grid.planes[i]
      h =
        if interleaved:
          components[i].hSamp
        else:
          1
      v =
        if interleaved:
          components[i].vSamp
        else:
          1
    for y in my * v ..< (my + 1) * v:
      for x in mx * h ..< (mx + 1) * h:
        let offset =
          if x < plane.width and y < plane.height:
            y * plane.stride + x
          else:
            -1
        yield (i, offset)

func category*(value: int): int {.inline.} =
  ## Returns the magnitude bit count for a quantized coefficient or DC difference.
  if value == 0:
    0
  else:
    fastLog2(uint32(abs(value))) + 1

proc putSymbol*(
    pass: var ScanPass[false],
    dst: var seq[byte],
    kind: HuffClass,
    slot: int,
    symbol: byte,
    value = 0,
    size = 0,
): bool {.inline.} =
  ## Counts one Huffman symbol in the selected table.
  inc pass.counts[kind][slot][symbol]
  result = true

proc putSymbol*(
    pass: var ScanPass[true],
    dst: var seq[byte],
    kind: HuffClass,
    slot: int,
    symbol: byte,
    value = 0,
    size = 0,
): bool {.inline.} =
  ## Writes one Huffman symbol and up to 11 amplitude bits into reserved space.
  ## Returns false if the symbol has no code.
  let code = pass.codes[kind][slot][symbol]
  if code.length != 0:
    # A negative amplitude uses the one's complement of its magnitude bits.
    let amplitude = (value - ord(value < 0)) and ((1 shl size) - 1)
    let bits = (uint32(code.bits) shl size) or uint32(amplitude)
    pass.writer.putBits(dst, bits, int(code.length) + size)
    result = true

func nonzeroMask(blk: QuantizedBlock): uint64 {.inline.} =
  var flags: array[64, byte]
  for k, value in blk:
    flags[k] = byte(value != 0)
  for k in 0 .. 7:
    var group: uint64
    littleEndian64(addr group, addr flags[8 * k])
    # Gather bit 0 of each byte into the high byte in coefficient order.
    let packed = (group * 0x0102040810204080'u64) shr 56
    result = result or (packed shl (8 * k))

iterator nonzeroPositions*(mask: uint64): int =
  ## Yields the set bit positions in ascending order, starting at bit zero.
  var rest = mask
  while rest != 0:
    yield countTrailingZeroBits(rest)
    rest = rest and (rest - 1)

# The block has exactly 64 coefficients. The difference of two int16 DCs fits
# in int32 and the run is at most 63. The 8-bit DC range is -1024..1016,
# so a difference is at most 2040. An AC basis has zero mean and unit L2 norm,
# so its L1 norm is at most 8 and its response to 8-bit samples is at most
# 127.5 * 8 = 1020 before the sub-unit transform error. Quantization by at
# least one preserves the JPEG limits. Keep the category guards in both passes
# for callers that supply their own blocks.
when not defined(jpegChecked):
  {.push boundChecks: off, overflowChecks: off.}

proc codeBlock[emit: static bool](
    pass: var ScanPass[emit],
    dst: var seq[byte],
    blk: QuantizedBlock,
    pred: var int16,
    slot: int,
): bool =
  let diff = int(blk[0]) - int(pred)
  let dcSize = category(diff)
  if dcSize <= 11 and pass.putSymbol(dst, hcDc, slot, byte(dcSize), diff, dcSize):
    pred = blk[0]
    var next = 1
    for k in nonzeroPositions(nonzeroMask(blk) and not 1'u64):
      let value = int(blk[k])
      let size = category(value)
      if size > 10:
        return false
      var run = k - next
      while run >= 16:
        if not pass.putSymbol(dst, hcAc, slot, 0xF0):
          return false
        run -= 16
      if not pass.putSymbol(dst, hcAc, slot, byte((run shl 4) or size), value, size):
        return false
      next = k + 1
    result = next == 64 or pass.putSymbol(dst, hcAc, slot, 0)

when not defined(jpegChecked):
  {.pop.}

proc walkScan[emit: static bool](
    pass: var ScanPass[emit],
    dst: var seq[byte],
    components: openArray[ScanComponent],
    width, height: int,
    restart: uint16,
): bool =
  var grid: ScanGrid
  var frame = ScanFrame(width: width, height: height, hMax: 1, vMax: 1)
  for c in components:
    frame.hMax = max(frame.hMax, c.hSamp)
    frame.vMax = max(frame.vMax, c.vSamp)
  if planScanImpl(components, frame, grid, exact = false):
    var
      pred: array[4, int16]
      dummy: QuantizedBlock
      mcu, restartIndex: int
    for my in 0 ..< grid.rows:
      for mx in 0 ..< grid.cols:
        if restart != 0 and mcu != 0 and mcu mod int(restart) == 0:
          when emit:
            pass.writer.writeRestart(dst, restartIndex)
          inc restartIndex
          pred = default(typeof(pred))
        for (i, offset) in grid.blocksInMcu(components, mx, my):
          when emit:
            pass.writer.reserveBlock(dst)
          let slot = components[i].table
          let ok =
            if offset >= 0:
              pass.codeBlock(dst, components[i].blocks[offset], pred[i], slot)
            else:
              dummy[0] = pred[i]
              pass.codeBlock(dst, dummy, pred[i], slot)
          if not ok:
            return false
        inc mcu
    result = true

proc countScan*(
    components: openArray[ScanComponent],
    width, height: int,
    restart: uint16,
    counts: var ScanCounts,
): bool =
  ## Counts the DC and AC symbols in a sequential scan. Returns false for invalid
  ## geometry or coefficients and leaves counts unchanged on failure. An interleaved
  ## MCU of more than 10 blocks is invalid geometry.
  var
    pass: ScanPass[false]
    unused: seq[byte] = @[]
  if walkScan(pass, unused, components, width, height, restart):
    counts = pass.counts
    result = true

proc writeScan*(
    dst: var seq[byte],
    components: openArray[ScanComponent],
    width, height: int,
    restart: uint16,
    codes: ScanCodes,
): bool =
  ## Appends a sequential scan's entropy bytes and restart markers. Returns false
  ## for invalid geometry or coefficients, or for missing codes, and retains dst.
  ## An interleaved MCU of more than 10 blocks is invalid geometry.
  let start = dst.len
  var pass = ScanPass[true](codes: codes, writer: initBitWriter(dst))
  if walkScan(pass, dst, components, width, height, restart):
    pass.writer.finish(dst)
    result = true
  else:
    dst.setLen(start)
