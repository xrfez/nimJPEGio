## Inverse DCT of an 8x8 block directly to 4x4, 2x2 or 1x1 samples.
## Imports `idct`.

import ./idct

type
  Weights = array[8, int32]
  Lanes[W: static int] = array[W, int32] ## one value for each of `W` columns or rows

# Q13 sums of the basis functions over two or four consecutive samples.
# Reflections share the even terms and reverse the sign of the odd terms.
const
  Weights4: array[2, Weights] = [
    [16384'i32, 20995, 15137, 7373, 0, -4926, -6270, -4176],
    [16384'i32, 8697, -15137, -17799, 0, 11893, 6270, -1730],
  ]
  Weights2: array[1, Weights] = [[32768'i32, 29692, 0, -10426, 0, 6967, 0, -5906]]

# The kernels between the push and the pop run without overflow and bounds checks.
# `reducedIdct` has tested `dst`, `base` and `stride`: `side` is 1, 2 or 4, the
# offset and stride are not negative, and the square fits. Coefficients are within
# +-2^16. The absolute weights of a line sum to at most 77910 for side 4 and 85759
# for side 2, so a column pass leaves at most 77910 * 2^16 shr 12 = 1246560 (side 2:
# 686072) and a row pass 1246560 * 77910 shr 19 = 185241 (side 2: 56111) before the
# level shift. Both fit in int32 and every sum of `transformWide` in int64.
# `-d:jpegChecked` builds the kernels with the checks on.
#
# `transformFast` does the same sums in int32, each step a loop over 8 columns (then
# over the rows of the square) that the compiler turns into vector operations. By the
# weights above, with coefficients of at most `ReducedIdctLimit` = 1448 its sums stay
# within these bounds, rounding included:
#   side 4: columns 77910 * 1448 + 2^11 < 2^27, which leaves at most 27542;
#           rows    27542 * 77910 + 2^18 = 2146059364 < 2^31
#   side 2: columns 85759 * 1448 + 2^12 < 2^27, which leaves at most 15159;
#           rows    15159 * 85759 + 2^19 < 2^31
# At 1449 the rows of side 4 can reach 2147539654, beyond int32.
const ReducedIdctLimit = 1448'i32
  ## A coefficient beyond this absolute value must not go through `transformFast`.

when not defined(jpegChecked):
  {.push overflowChecks: off, boundChecks: off.}
  static:
    doAssert not compileOption("overflowChecks"), "overflow checks still on"
    doAssert not compileOption("boundChecks"), "bounds checks still on"

func reducedLine[N: static int](
    src: openArray[int32],
    start, step: int,
    weights: array[N, Weights],
    shift: static int,
): array[2 * N, int32] =
  for i, w in weights:
    var even = 1'i64 shl (shift - 1)
    var odd = 0'i64
    for k in countup(0, 6, 2):
      even += int64(w[k]) * src[start + k * step]
      odd += int64(w[k + 1]) * src[start + (k + 1) * step]
    result[i] = int32((even + odd) shr shift)
    result[result.high - i] = int32((even - odd) shr shift)

func sample(v: int32): byte {.inline.} =
  # `min` and `max`, not `clamp`: its early returns keep a loop over it scalar.
  byte(min(max(v + 128, 0), 255))

proc transformWide[N: static int](
    coef: array[64, int32],
    dst: var openArray[byte],
    base, stride: int,
    weights: array[N, Weights],
    columnShift, rowShift: static int,
) =
  var workspace: array[2 * N * 8, int32]
  for x in 0 ..< 8:
    let column = reducedLine(coef, x, 8, weights, columnShift)
    for y, value in column:
      workspace[y * 8 + x] = value
  for y in 0 ..< 2 * N:
    let row = reducedLine(workspace, y * 8, 1, weights, rowShift)
    for x, value in row:
      dst[base + y * stride + x] = sample(value)

proc mirroredLines[W: static int](
    src: array[8, Lanes[W]],
    w: static Weights,
    shift: static int,
    line, mirror: var Lanes[W],
) {.inline.} =
  ## The line of weights `w` in every lane, and its reflection. One step a loop: the
  ## compiler sees the constant weight and picks the cheapest vector multiplication.
  const Rounding = 1'i32 shl (shift - 1)
  var even, odd: Lanes[W]
  lane(even, src[0][c] * w[0] + Rounding)
  lane(even, even[c] + src[2][c] * w[2])
  lane(even, even[c] + src[4][c] * w[4])
  lane(even, even[c] + src[6][c] * w[6])
  lane(odd, src[1][c] * w[1])
  lane(odd, odd[c] + src[3][c] * w[3])
  lane(odd, odd[c] + src[5][c] * w[5])
  lane(odd, odd[c] + src[7][c] * w[7])
  lane(line, (even[c] + odd[c]) shr shift)
  lane(mirror, (even[c] - odd[c]) shr shift)

proc reducedLanes[N, W: static int](
    src: array[8, Lanes[W]],
    weights: static array[N, Weights],
    shift: static int,
    dst: var array[2 * N, Lanes[W]],
) {.inline.} =
  ## `reducedLine` in every lane: 8 inputs to `2 * N` outputs.
  mirroredLines(src, weights[0], shift, dst[0], dst[2 * N - 1])
  when N == 2:
    mirroredLines(src, weights[1], shift, dst[1], dst[2])

proc transformFast[N: static int](
    coef: array[64, int32],
    dst: var openArray[byte],
    base, stride: int,
    weights: static array[N, Weights],
    columnShift, rowShift: static int,
) =
  ## `transformWide` for coefficients within `ReducedIdctLimit`.
  const Side = 2 * N
  var columns: array[8, Lanes[8]]
  for k in 0 ..< 8:
    lane(columns[k], coef[k * 8 + c])
  var reduced: array[Side, Lanes[8]]
  reducedLanes(columns, weights, columnShift, reduced)
  # The second pass has the rows of the square as its lanes.
  var rows: array[8, Lanes[Side]]
  for x in 0 ..< 8:
    lane(rows[x], reduced[c][x])
  var samples: array[Side, Lanes[Side]]
  reducedLanes(rows, weights, rowShift, samples)
  # `samples[x]` holds column `x`. Limiting along these lanes is packed arithmetic; the
  # copy below then only moves bytes.
  var pixels: array[Side, array[Side, byte]]
  for x in 0 ..< Side:
    lane(pixels[x], sample(samples[x][c]))
  for y in 0 ..< Side:
    for x in 0 ..< Side:
      dst[base + y * stride + x] = pixels[x][y]

proc transform[N: static int](
    coef: array[64, int32],
    dst: var openArray[byte],
    base, stride: int,
    weights: static array[N, Weights],
    columnShift, rowShift: static int,
) =
  ## Both transforms give the same bytes.
  if fastIdctOk(coef, ReducedIdctLimit):
    transformFast(coef, dst, base, stride, weights, columnShift, rowShift)
  else:
    transformWide(coef, dst, base, stride, weights, columnShift, rowShift)

when not defined(jpegChecked):
  {.pop.}

proc reducedIdct*(
    coef: var array[64, int32], dst: var openArray[byte], base, stride, side: int
) {.raises: [].} =
  ## Writes a square of side 4, 2 or 1 at `base` with rows `stride` bytes apart.
  ## Takes dequantised coefficients in natural order clamped to +-2^16 and
  ## clears them after writing. Samples are level-shifted by 128 and clamped
  ## to 0..255. The transform runs with overflow and bounds checks off within
  ## those bounds. An invalid side, negative offset or stride, or insufficient
  ## space leaves both buffers unchanged.
  # Check the last row without overflowing on a large stride.
  if side in [1, 2, 4] and base >= 0 and stride >= 0 and base <= dst.len - side and
      (side == 1 or stride <= (dst.len - side - base) div (side - 1)):
    case side
    of 4:
      transform(coef, dst, base, stride, Weights4, 12, 19)
    of 2:
      transform(coef, dst, base, stride, Weights2, 13, 20)
    else:
      dst[base] = sample((coef[0] + 4) shr 3)
    coef = default(typeof(coef))
