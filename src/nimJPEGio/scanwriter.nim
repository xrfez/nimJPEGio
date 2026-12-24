## Sequential JPEG entropy coding, shared by the count and emit passes.

import std/bitops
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
    ## The two classes of sequential Huffman symbols.
    hcDc
    hcAc

  ScanCodes* = array[HuffClass, array[2, HuffCodes]] ## Code tables by class and slot.

  ScanCounts* = array[HuffClass, array[2, array[257, int64]]]
    ## Symbol frequencies by class and slot, with entry 256 reserved.

  ComponentGrid = object
    width, height, stride: int

  ScanGrid = object
    cols, rows: int ## Scan MCUs, one block per MCU for a single component.
    planes: array[4, ComponentGrid]

  ScanPass[emit: static bool] = object
    when emit:
      codes: ScanCodes
      writer: BitWriter
    else:
      counts: ScanCounts

func ceilDiv(n, d: int): int {.inline.} =
  1 + (n - 1) div d

func planScan(
    components: openArray[ScanComponent], width, height: int, grid: var ScanGrid
): bool =
  if components.len in 1 .. 4 and width in 1 .. 65535 and height in 1 .. 65535:
    var
      hMax, vMax = 1
      mcuBlocks = 0
    for c in components:
      if c.hSamp notin 1 .. 4 or c.vSamp notin 1 .. 4 or c.table notin 0 .. 1:
        return false
      hMax = max(hMax, c.hSamp)
      vMax = max(vMax, c.vSamp)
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
      if c.blocks.len < stride * frameRows * c.vSamp:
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

func category(value: int): int {.inline.} =
  if value == 0:
    0
  else:
    fastLog2(uint32(abs(value))) + 1

proc putSymbol(
    pass: var ScanPass[false],
    dst: var seq[byte],
    kind: HuffClass,
    slot: int,
    symbol: byte,
    value = 0,
    size = 0,
): bool {.inline.} =
  inc pass.counts[kind][slot][symbol]
  result = true

proc putSymbol(
    pass: var ScanPass[true],
    dst: var seq[byte],
    kind: HuffClass,
    slot: int,
    symbol: byte,
    value = 0,
    size = 0,
): bool {.inline.} =
  let code = pass.codes[kind][slot][symbol]
  if code.length != 0:
    # A negative amplitude uses the one's complement of its magnitude bits.
    let amplitude = (value - ord(value < 0)) and ((1 shl size) - 1)
    let bits = (uint32(code.bits) shl size) or uint32(amplitude)
    pass.writer.putBits(dst, bits, int(code.length) + size)
    result = true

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
    var run = 0
    for k in 1 .. 63:
      let value = int(blk[k])
      if value == 0:
        inc run
      else:
        let size = category(value)
        if size > 10:
          return false
        while run >= 16:
          if not pass.putSymbol(dst, hcAc, slot, 0xF0):
            return false
          run -= 16
        if not pass.putSymbol(dst, hcAc, slot, byte((run shl 4) or size), value, size):
          return false
        run = 0
    result = run == 0 or pass.putSymbol(dst, hcAc, slot, 0)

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
  if planScan(components, width, height, grid):
    let interleaved = components.len > 1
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
        for i in 0 ..< components.len:
          # A let copies the component's block seq, so this stays a template.
          template c(): untyped =
            components[i]

          let
            plane = grid.planes[i]
            h = if interleaved: c.hSamp else: 1
            v = if interleaved: c.vSamp else: 1
          for y in my * v ..< (my + 1) * v:
            for x in mx * h ..< (mx + 1) * h:
              when emit:
                pass.writer.reserveBlock(dst)
              let ok =
                if x < plane.width and y < plane.height:
                  pass.codeBlock(dst, c.blocks[y * plane.stride + x], pred[i], c.table)
                else:
                  dummy[0] = pred[i]
                  pass.codeBlock(dst, dummy, pred[i], c.table)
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
