## Inverse DCT of an 8x8 block directly to 4x4, 2x2 or 1x1 samples.

type Weights = array[8, int64]

# Q13 sums of the basis functions over two or four consecutive samples.
# Reflections share the even terms and reverse the sign of the odd terms.
const
  Weights4: array[2, Weights] = [
    [16384'i64, 20995, 15137, 7373, 0, -4926, -6270, -4176],
    [16384'i64, 8697, -15137, -17799, 0, 11893, 6270, -1730],
  ]
  Weights2: array[1, Weights] = [[32768'i64, 29692, 0, -10426, 0, 6967, 0, -5906]]

# `reducedLine`, `sample` and `transform` run without overflow and bounds checks.
# `reducedIdct` has tested `dst`, `base` and `stride`: `side` is 1, 2 or 4, the
# offset and stride are not negative, and the square fits. Coefficients are within
# +-2^16. The absolute weights of a line sum to at most 77910 for side 4 and 85759
# for side 2, so a column pass leaves at most 77910 * 2^16 shr 12 = 1246560 (side 2:
# 686072) and a row pass 1246560 * 77910 shr 19 = 185241 (side 2: 56111) before the
# level shift. Both fit in int32 and every sum in int64. `-d:jpegChecked` builds these
# three with the checks on.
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
      even += w[k] * src[start + k * step]
      odd += w[k + 1] * src[start + (k + 1) * step]
    result[i] = int32((even + odd) shr shift)
    result[result.high - i] = int32((even - odd) shr shift)

func sample(v: int32): byte {.inline.} =
  byte(clamp(v + 128, 0, 255))

proc transform[N: static int](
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
