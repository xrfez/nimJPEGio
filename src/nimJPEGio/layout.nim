## Plans scaled JPEG planes and buffer sizes without allocating memory.

import ./types

{.push raises: [].}

const
  DefaultMaxSourceBlocks* = 1 shl 22 ## Padded source blocks allowed on a reduced decode.
  MaxFrameAxis = 65535
  PlaneSlack = 4'i64 shl 20
  CoefficientSlack = 8'i64 shl 20

type
  JpegScale* = enum
    ## Reduction of each output axis.
    jscFull
    jscHalf
    jscQuarter
    jscEighth

  PlaneLayout* = object ## Geometry of one component, in blocks or samples.
    gridW*, gridH*: int ## Padded block grid for interleaved scans.
    bw*, bh*: int ## Visible block grid for non-interleaved scans.
    side*: int ## Side of a transformed block in samples.
    width*, height*: int ## Visible samples.
    stride*, rows*: int ## Padded samples.

  JpegLayout* = object ## Geometry and buffer sizes, valid when status is jsOk.
    status*: JpegStatus
    width*, height*: int ## Output dimensions.
    hmax*, vmax*: int ## Largest source sampling factors.
    mcusX*, mcusY*, mcusTotal*: int ## Source MCU grid and validity flags.
    planes*: array[4, PlaneLayout]
    sourceSamples*: int ## Output area times the source component count.
    outputBytes*: int ## Output area times the output channel count.
    sourceBlocks*: int ## Padded source blocks and block validity flags.
    planeBytes*, coefficientBytes*: int ## Total plane and dense coefficient bytes.
    rowBytes*, mapEntries*: int ## Capacity per component for upsampling.
    workspaceBytes*: int
      ## Decoder payload bound in bytes, excluding the caller's output.

func divisor*(scale: JpegScale): int {.inline.} =
  ## Divisor of an output axis at this scale.
  case scale
  of jscFull: 1
  of jscHalf: 2
  of jscQuarter: 4
  of jscEighth: 8

func ceilDiv(n, d: int64): int64 {.inline.} =
  1 + (n - 1) div d

func scaledAxis*(n: int, scale: JpegScale): int {.inline.} =
  ## Scales a positive axis with upward rounding. Returns zero for nonpositive axes.
  if n > 0:
    int(ceilDiv(int64(n), int64(scale.divisor)))
  else:
    0

func planeAxis(
    n, samp, maxSamp, mcus, side: int64
): tuple[grid, blocks, visible: int64] =
  let span = 8 * maxSamp
  (mcus * samp, ceilDiv(n * samp, span), ceilDiv(n * samp * side, span))

func planeLayout(
    info: JpegInfo, i: int, hmax, vmax, mcusX, mcusY, baseSide: int64
): PlaneLayout =
  let
    h = int64(info.hSamp[i])
    v = int64(info.vSamp[i])
    # Components sampled at exactly half on both axes can fill the reduced grid directly.
    side =
      if baseSide < 8 and 2 * h == hmax and 2 * v == vmax:
        2 * baseSide
      else:
        baseSide
    x = planeAxis(int64(info.width), h, hmax, mcusX, side)
    y = planeAxis(int64(info.height), v, vmax, mcusY, side)
  PlaneLayout(
    gridW: int(x.grid),
    gridH: int(y.grid),
    bw: int(x.blocks),
    bh: int(y.blocks),
    side: int(side),
    width: int(x.visible),
    height: int(y.visible),
    stride: int(x.grid * side),
    rows: int(y.grid * side),
  )

func reducedBudgetsFit(
    sourceBlocks, planeBytes, coefficientBytes, maxSamples, maxSourceBlocks: int64
): bool =
  # Invert the byte caps so even high(int) never overflows when scaled.
  sourceBlocks <= maxSourceBlocks and (planeBytes - PlaneSlack + 1) div 2 <= maxSamples and
    (coefficientBytes - CoefficientSlack + 3) div 4 <= maxSamples

func planFrame(
    info: JpegInfo, channels: int, scale: JpegScale, maxSamples, maxSourceBlocks: int
): JpegLayout =
  var hmax, vmax: int64
  for i in 0 ..< info.components:
    let h = info.hSamp[i]
    let v = info.vSamp[i]
    if h notin 1 .. 4 or v notin 1 .. 4:
      return JpegLayout(status: jsBadSampling)
    hmax = max(hmax, int64(h))
    vmax = max(vmax, int64(v))

  # The guarded JPEG ranges bound padded axes to 65544 samples, across at most
  # four components. Even the total dense store and workspace fit in int64.
  let
    width = scaledAxis(info.width, scale)
    height = scaledAxis(info.height, scale)
    area = int64(width) * int64(height)
    sourceSamples = area * int64(info.components)
    outputBytes = area * int64(channels)
  if max(sourceSamples, outputBytes) > int64(maxSamples):
    result = JpegLayout(status: jsTooLarge)
  else:
    let
      mcusX = ceilDiv(int64(info.width), 8 * hmax)
      mcusY = ceilDiv(int64(info.height), 8 * vmax)
      mcusTotal = mcusX * mcusY
      baseSide = 8 div int64(scale.divisor)
    var sourceBlocks, planeBytes: int64
    for i in 0 ..< info.components:
      let p = planeLayout(info, i, hmax, vmax, mcusX, mcusY, baseSide)
      result.planes[i] = p
      sourceBlocks += int64(p.gridW) * int64(p.gridH)
      planeBytes += int64(p.stride) * int64(p.rows)
    let
      coefficientBytes =
        if info.progressive:
          128 * sourceBlocks
        else:
          0
      rowBytes = int64(width) + 8
      mapBytes = int64(width) * sizeof(int32)
      flagBytes = sourceBlocks + mcusTotal + mcusY
      workspaceBytes =
        planeBytes + coefficientBytes + flagBytes +
        int64(info.components) * (rowBytes + mapBytes)
    # Source and output counts already fit in maxSamples, a native int.
    if workspaceBytes > int64(high(int)) or (
      scale != jscFull and
      not reducedBudgetsFit(
        sourceBlocks,
        planeBytes,
        coefficientBytes,
        int64(maxSamples),
        int64(maxSourceBlocks),
      )
    ):
      result = JpegLayout(status: jsTooLarge)
    else:
      result.width = width
      result.height = height
      result.hmax = int(hmax)
      result.vmax = int(vmax)
      result.mcusX = int(mcusX)
      result.mcusY = int(mcusY)
      result.mcusTotal = int(mcusTotal)
      result.sourceSamples = int(sourceSamples)
      result.outputBytes = int(outputBytes)
      result.sourceBlocks = int(sourceBlocks)
      result.planeBytes = int(planeBytes)
      result.coefficientBytes = int(coefficientBytes)
      result.rowBytes = int(rowBytes)
      result.mapEntries = width
      result.workspaceBytes = int(workspaceBytes)

func planLayout*(
    info: JpegInfo,
    channels: int,
    scale: JpegScale,
    opts: JpegOptions,
    maxSourceBlocks = DefaultMaxSourceBlocks,
): JpegLayout =
  ## Sizes the buffers for the frame and the resolved output channel count.
  ## Returns jsTooLarge for invalid axes, exceeded limits or unrepresentable sizes.
  ## The block and byte caps apply only to reduced scales. A full-scale plan
  ## supplies geometry under the axis and sample limits.
  if info.width notin 1 .. MaxFrameAxis or info.height notin 1 .. MaxFrameAxis or
      info.width > opts.maxWidth or info.height > opts.maxHeight:
    result = JpegLayout(status: jsTooLarge)
  elif info.components notin {1, 3, 4}:
    result = JpegLayout(status: jsComponents)
  elif channels notin {1, 3, 4}:
    result = JpegLayout(status: jsBadColour)
  else:
    result = planFrame(info, channels, scale, opts.maxSamples, maxSourceBlocks)
