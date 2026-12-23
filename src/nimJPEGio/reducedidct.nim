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

func reducedLine[N: static int](
    src: openArray[int32],
    start, step: int,
    weights: array[N, Weights],
    shift: static int,
): array[2 * N, int32] =
  # Eight weights of magnitude at most 2^15 and inputs up to 2^16 give at
  # most 2^34 before rounding. Shifting by at least 12 leaves at most 2^22
  # for the row pass, whose sum is at most 2^40 before rounding.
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

proc reducedIdct*(
    coef: var array[64, int32], dst: var openArray[byte], base, stride, side: int
) {.raises: [].} =
  ## Writes a square of side 4, 2 or 1 at `base` with rows `stride` bytes apart.
  ## Takes dequantised coefficients in natural order clamped to +-2^16 and
  ## clears them after writing. Samples are level-shifted by 128 and clamped
  ## to 0..255. An invalid side, negative offset or stride, or insufficient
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
