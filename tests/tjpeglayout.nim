## Checks scaled geometry, full-size decoder parity and the limits before allocation.
## The assertions catch changed scale divisors, axis rounding, block grids, chroma
## promotion, dense-store sizing, and removal of the geometry and budget checks.

import std/[assertions, importutils, os]
import nimJPEGio
import nimJPEGio/layout {.all.}

privateAccess(JpegDecoder)

const
  Fixtures = currentSourcePath().parentDir / "data" / "jpeg"
  Unlimited = JpegOptions(maxSamples: high(int))

func ycc420(w, h: int, progressive = false): JpegInfo =
  JpegInfo(
    width: w,
    height: h,
    components: 3,
    hSamp: [2, 1, 1, 0],
    vSamp: [2, 1, 1, 0],
    progressive: progressive,
  )

block scaleAxes:
  for (scale, d) in [(jscFull, 1), (jscHalf, 2), (jscQuarter, 4), (jscEighth, 8)]:
    doAssert divisor(scale) == d, "scale divisor"
    doAssert scaledAxis(high(int), scale) == high(int) div d + ord(d > 1),
      "rounding the largest axis"
    doAssert scaledAxis(0, scale) == 0, "zero axis"
    doAssert scaledAxis(-1, scale) == 0, "negative axis"
    doAssert scaledAxis(low(int), scale) == 0, "minimum axis"

proc checkFullSize(name: string) =
  let file = readFile(Fixtures / name & ".jpg")
  var data = newSeq[byte](file.len)
  for i, c in file:
    data[i] = byte(c)

  let header = peekJpeg(data)
  doAssert header.ok, name
  var
    dst = newSeq[byte](outputSize(header.info, joStored))
    decoder: JpegDecoder
  let decoded = decoder.decodeJpeg(data, dst)
  doAssert decoded.ok, name
  let plan = planLayout(decoded.info, decoded.info.components, jscFull, Unlimited)
  doAssert plan.status == jsOk, name
  doAssert (plan.width, plan.height, plan.outputBytes) ==
    (decoded.info.width, decoded.info.height, decoded.written),
    "fixture output: " & name
  doAssert (plan.mcusX, plan.mcusY, plan.mcusTotal) ==
    (decoder.mcusX, decoder.mcusY, decoded.mcusTotal), "fixture MCU grid: " & name
  var blocks, planes, coefficients: int
  for i in 0 ..< decoded.info.components:
    let
      p = plan.planes[i]
      c = decoder.comps[i]
    doAssert (p.width, p.height, p.bw, p.bh) == (c.cw, c.ch, c.bw, c.bh),
      "fixture visible geometry: " & name
    doAssert (p.stride, p.rows, p.side) == (c.stride, c.rows, 8),
      "fixture padding: " & name
    doAssert (p.gridW, p.gridH) == (c.stride div 8, c.rows div 8),
      "fixture block grid: " & name
    blocks += decoder.done[i].len
    planes += decoder.planes[i].len
    coefficients += decoder.coefs[i].len * sizeof(int16)
  doAssert (plan.sourceBlocks, plan.planeBytes, plan.coefficientBytes) ==
    (blocks, planes, coefficients), "fixture buffer sizes: " & name

block fullSizeFixtures:
  for name in [
    "ycc444_1x1_q75", "ycc422_7x5_q75", "enc_420_inter_35x19",
    "enc_prog_default_420_35x19", "enc_h4_sampling_41x9", "enc_v4_sampling_9x41",
    "enc_odd_sampling_40x27", "grey_7x5_q75", "enc_grey_h2v2_20x20",
    "enc_four_comp_24x16",
  ]:
    checkFullSize(name)

func rounded(n, d: int64): int64 =
  (n + d - 1) div d

proc checkGeometry(
    w, h: int, scale: JpegScale, hs, vs: array[4, int], promoted: array[3, bool]
) =
  let
    info = JpegInfo(width: w, height: h, components: 3, hSamp: hs, vSamp: vs)
    plan = planLayout(info, 4, scale, Unlimited, high(int))
    d = int64(1 shl ord(scale))
    width = rounded(int64(w), d)
    height = rounded(int64(h), d)
    hmax = int64(max(hs[0], max(hs[1], hs[2])))
    vmax = int64(max(vs[0], max(vs[1], vs[2])))
    mcusX = rounded(int64(w), 8 * hmax)
    mcusY = rounded(int64(h), 8 * vmax)
  var expectedBlocks, expectedPlanes: int64
  for i in 0 .. 2:
    let side =
      if d > 1 and promoted[i]:
        16 div d
      else:
        8 div d
    let gx = mcusX * int64(hs[i])
    let gy = mcusY * int64(vs[i])
    expectedBlocks += gx * gy
    expectedPlanes += gx * gy * side * side
  let expectedWorkspace =
    expectedPlanes + expectedBlocks + mcusX * mcusY + mcusY + 3 * (5 * width + 8)
  if 4 * width * height > int64(high(int)) or expectedWorkspace > int64(high(int)):
    doAssert plan.status == jsTooLarge, "native capacity"
  else:
    doAssert plan.status == jsOk, "supported dimensions and sampling"
    doAssert (int64(plan.width), int64(plan.height)) == (width, height),
      "scaled frame axes"
    doAssert (int64(plan.hmax), int64(plan.vmax)) == (hmax, vmax), "sampling maxima"
    doAssert (int64(plan.mcusX), int64(plan.mcusY)) == (mcusX, mcusY), "source MCU axes"
    doAssert int64(plan.mcusTotal) == mcusX * mcusY, "MCU flags"
    doAssert int64(plan.sourceSamples) == width * height * 3, "source sample count"
    doAssert int64(plan.outputBytes) == width * height * 4,
      "output depends on requested channels"
    doAssert int64(plan.sourceBlocks) == expectedBlocks, "padded block count"
    doAssert int64(plan.planeBytes) == expectedPlanes, "plane byte count"
    doAssert int64(plan.rowBytes) == width + 8 and int64(plan.mapEntries) == width,
      "row and map capacities"
    doAssert int64(plan.workspaceBytes) == expectedWorkspace, "total baseline workspace"
    for i in 0 .. 2:
      let
        p = plan.planes[i]
        side =
          if d > 1 and promoted[i]:
            16 div d
          else:
            8 div d
        x = int64(w) * int64(hs[i])
        y = int64(h) * int64(vs[i])
      doAssert int64(p.side) == side, "component transform side"
      doAssert int64(p.gridW) == mcusX * int64(hs[i]), "horizontal padded block grid"
      doAssert int64(p.gridH) == mcusY * int64(vs[i]), "vertical padded block grid"
      doAssert int64(p.bw) == rounded(x, 8 * hmax), "horizontal visible block grid"
      doAssert int64(p.bh) == rounded(y, 8 * vmax), "vertical visible block grid"
      doAssert p.stride == p.gridW * p.side and p.rows == p.gridH * p.side,
        "plane padding"
      doAssert int64(p.width) == rounded(x * side, 8 * hmax),
        "visible width rounds once"
      doAssert int64(p.height) == rounded(y * side, 8 * vmax),
        "visible height rounds once"
      doAssert p.stride >= p.width and p.rows >= p.height,
        "planes cover the visible area"

block geometry:
  const
    One = [1, 1, 1, 0]
    Two = [2, 1, 1, 0]
    Four = [4, 1, 1, 0]
    Three = [3, 1, 2, 0]
    SmallLuma = [1, 2, 2, 0]
    None = [false, false, false]
  for (w, h) in [(1, 1), (7, 5), (35, 19), (65535, 1), (1, 65535), (65535, 65535)]:
    for scale in JpegScale:
      checkGeometry(w, h, scale, One, One, None) # 4:4:4
      checkGeometry(w, h, scale, Two, One, None) # 4:2:2
      checkGeometry(w, h, scale, Two, Two, [false, true, true]) # 4:2:0
      checkGeometry(w, h, scale, One, Two, None) # 4:4:0
      checkGeometry(w, h, scale, Four, One, None) # 4:1:1
      checkGeometry(w, h, scale, Three, Three, None)
      checkGeometry(w, h, scale, SmallLuma, SmallLuma, [true, false, false])

block frameLimits:
  let info = ycc420(35, 19)
  var opts = JpegOptions(maxWidth: 35, maxHeight: 19, maxSamples: 18 * 10 * 3)
  doAssert planLayout(info, 1, jscHalf, opts).status == jsOk,
    "exact axis and source sample caps"
  dec opts.maxWidth
  doAssert planLayout(info, 1, jscHalf, opts).status == jsTooLarge,
    "one pixel over width cap"
  inc opts.maxWidth
  dec opts.maxHeight
  doAssert planLayout(info, 1, jscHalf, opts).status == jsTooLarge,
    "one pixel over height cap"
  inc opts.maxHeight
  dec opts.maxSamples
  doAssert planLayout(info, 1, jscHalf, opts).status == jsTooLarge,
    "one sample over source cap"
  opts.maxSamples = 18 * 10 * 4
  doAssert planLayout(info, 4, jscHalf, opts).status == jsOk, "exact output sample cap"
  dec opts.maxSamples
  doAssert planLayout(info, 4, jscHalf, opts).status == jsTooLarge,
    "one sample over output cap"

  for limit in [0, -1]:
    doAssert planLayout(info, 1, jscEighth, JpegOptions(maxWidth: limit)).status ==
      jsTooLarge
    doAssert planLayout(info, 1, jscEighth, JpegOptions(maxHeight: limit)).status ==
      jsTooLarge
    doAssert planLayout(info, 1, jscEighth, JpegOptions(maxSamples: limit)).status ==
      jsTooLarge
    doAssert planLayout(info, 1, jscEighth, Unlimited, limit).status == jsTooLarge,
      "nonpositive padded block cap"

block invalidGeometry:
  let unrestricted =
    JpegOptions(maxWidth: high(int), maxHeight: high(int), maxSamples: high(int))
  doAssert planLayout(ycc420(65536, 1), 1, jscEighth, unrestricted).status == jsTooLarge,
    "one pixel over JPEG's axis range"
  doAssert planLayout(ycc420(0, 1), 1, jscEighth, unrestricted).status == jsTooLarge,
    "zero source width"
  doAssert planLayout(ycc420(1, -1), 1, jscEighth, unrestricted).status == jsTooLarge,
    "negative source height"
  let info = ycc420(7, 5)
  doAssert planLayout(info, 2, jscEighth, Unlimited).status == jsBadColour,
    "invalid output"
  var invalid = info
  invalid.components = 2
  doAssert planLayout(invalid, 1, jscEighth, Unlimited).status == jsComponents,
    "invalid component count"
  invalid = info
  invalid.hSamp[0] = 5
  doAssert planLayout(invalid, 1, jscEighth, Unlimited).status == jsBadSampling,
    "invalid horizontal sampling"
  invalid = info
  invalid.vSamp[0] = 0
  doAssert planLayout(invalid, 1, jscEighth, Unlimited).status == jsBadSampling,
    "invalid vertical sampling"

block reducedByteCaps:
  # Synthetic byte totals exercise the exact thresholds despite block granularity.
  const
    Samples = 17'i64
    Blocks = 3'i64
    PlaneCap = 2 * Samples + (4 shl 20)
    DenseCap = 4 * Samples + (8 shl 20)
  doAssert reducedBudgetsFit(Blocks, PlaneCap, DenseCap, Samples, Blocks),
    "exact reduced caps"
  doAssert not reducedBudgetsFit(Blocks + 1, PlaneCap, DenseCap, Samples, Blocks),
    "one block over reduced cap"
  doAssert not reducedBudgetsFit(Blocks, PlaneCap + 1, DenseCap, Samples, Blocks),
    "one plane byte over cap"
  doAssert not reducedBudgetsFit(Blocks, PlaneCap, DenseCap + 1, Samples, Blocks),
    "one coefficient byte over cap"
  doAssert reducedBudgetsFit(
    Blocks, PlaneCap, DenseCap, int64(high(int)), int64(high(int))
  ), "native maximum limits"

block large420:
  const
    Samples = 1 shl 24
    Blocks = 2_250_000
    DenseBytes = 288_000_000
    DenseSamples = (DenseBytes - (8 shl 20)) div 4
  let info = ycc420(12000, 8000)
  let opts = JpegOptions(maxSamples: Samples)
  let plan = planLayout(info, 3, jscEighth, opts)
  doAssert plan.status == jsOk, "large baseline thumbnail"
  doAssert plan.sourceBlocks == Blocks, "large thumbnail block count"
  doAssert plan.outputBytes == 4_500_000 and plan.planeBytes == 4_500_000,
    "large thumbnail output and plane bytes"
  doAssert plan.coefficientBytes == 0 and plan.workspaceBytes == 7_148_024,
    "large baseline workspace"
  doAssert JpegOptions().maxSourceBlocks == 1 shl 22, "default padded block cap"
  doAssert planLayout(info, 3, jscEighth, opts, Blocks).status == jsOk,
    "exact block cap"
  doAssert planLayout(info, 3, jscEighth, opts, Blocks - 1).status == jsTooLarge,
    "one padded block over cap"
  doAssert planLayout(ycc420(16000, 12000), 3, jscEighth, opts).status == jsTooLarge,
    "default padded block cap enforced"

  let progressive = ycc420(12000, 8000, true)
  doAssert planLayout(progressive, 3, jscEighth, opts).status == jsTooLarge,
    "dense coefficient budget applies at eighth scale"
  let dense =
    planLayout(progressive, 3, jscEighth, JpegOptions(maxSamples: DenseSamples))
  doAssert dense.status == jsOk and dense.coefficientBytes == DenseBytes,
    "exact dense progressive cap"
  doAssert dense.workspaceBytes == plan.workspaceBytes + DenseBytes,
    "total progressive workspace"
  doAssert planLayout(
    progressive, 3, jscEighth, JpegOptions(maxSamples: DenseSamples - 1)
  ).status == jsTooLarge, "one sample below the dense cap"
  doAssert planLayout(progressive, 3, jscFull, Unlimited, 1).status == jsOk,
    "full scale skips reduced caps"

when sizeof(int) == 4:
  static:
    let below = ycc420(26240, 26560, true)
    let above = ycc420(26240, 26624, true)
    doAssert planLayout(below, 3, jscEighth, Unlimited, high(int)).status == jsOk,
      "dense workspace fits native capacity"
    # The total crosses the native limit while the dense store alone still fits.
    doAssert planLayout(above, 3, jscEighth, Unlimited, high(int)).status == jsTooLarge,
      "dense workspace exceeds native capacity"
