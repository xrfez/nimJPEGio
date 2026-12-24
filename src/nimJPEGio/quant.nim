## Annex K quality scaling and quantisation of forward DCT coefficients in scan order.

from ./tables import Zigzag

{.push raises: [].}

type Quantiser* = object
  ## Precomputed rounding offsets, reciprocals and scales for one natural-order table.
  bias, reciprocal, scale: array[64, uint16]

type WideQuantiser* = array[64, uint16] ## Natural-order, positive DQT steps.

const
  AnnexKLumaQuant* = [
    16'u8, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16, 24,
    40, 57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62, 18, 22, 37, 56, 68, 109, 103, 77,
    24, 35, 55, 64, 81, 104, 113, 92, 49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95,
    98, 112, 100, 103, 99,
  ] ## T.81 Table K.1, in natural order.
  AnnexKChromaQuant* = [
    17'u8, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56, 99,
    99, 99, 99, 99, 47, 66, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
    99, 99,
  ] ## T.81 Table K.2, in natural order.

func scaleQuantTable*(base: array[64, byte], quality: int): array[64, byte] =
  ## Scales a natural-order table using libjpeg quality (clamped to 1..100).
  ## Baseline JPEG steps are rounded and clamped to 1..255.
  let
    q = clamp(quality, 1, 100)
    scale =
      if q < 50:
        5000 div q
      else:
        200 - 2 * q
  for i, step in base:
    result[i] = byte(clamp((int(step) * scale + 50) div 100, 1, 255))

func initQuantiser*(table: array[64, byte]): Quantiser =
  ## Prepares a natural-order table of steps in 1..255 for use with `fdct`.
  for i, step in table:
    let divisor = 8 * uint32(step)
    # Choose the least shift with divisor <= 2^(shift + 1). It is in 2..10.
    # The divisor is at least 2^shift + 1, so the ratio is at most
    # 2^(16 + shift) / (2^shift + 1) <= 65535. The upper divisor bound gives
    # a ratio of at least 32768. Rounding up keeps both bounds.
    var shift = 2
    while (1'u32 shl (shift + 1)) < divisor:
      inc shift
    let numerator = 1'u32 shl (16 + shift)
    result.bias[i] = uint16(divisor div 2)
    result.reciprocal[i] = uint16((numerator + divisor - 1) div divisor)
    result.scale[i] = uint16(1'u32 shl (16 - shift))

static:
  var indices: set[uint8]
  for i in Zigzag:
    indices.incl i
  doAssert Zigzag.len == 64 and indices == {0'u8 .. 63'u8},
    "Zigzag must permute the 64 coefficient indices"

proc quantise*(q: Quantiser, coef: array[64, int32], dst: var array[64, int16]) =
  ## Divides natural-order `fdct` outputs by eight times each step, rounding
  ## ties away from zero. Writes the signed results in zigzag order.
  ## The caller guarantees every coefficient is in -8192..8192, as produced
  ## by `fdct` on level-shifted 8-bit samples.
  when defined(jpegChecked):
    for c in coef:
      assert c in -8192'i32 .. 8192'i32, "quantise requires coefficients in -8192..8192"

  # fdct bounds the magnitude at 8192, so the signed conversion and absolute
  # value fit. With divisor d in 8..2040, the biased dividend x is at most 9212.
  # The second multiply-high drops exactly shift bits, since scale = 2^(16-shift).
  # Flooring twice gives the floor of x times the reciprocal divided by 2^(16+shift).
  # Rounding the reciprocal up adds less than 9212/2^(16+shift) to x/d.
  # The gap to the next integer is at least 1/d >= 1/2^(shift+1), which is
  # larger since 9212 < 32768. The exact quotient is at most 1024.
  # Each product of two uint16 lanes fits uint32, and its high half fits
  # uint16. All arrays have 64 lanes and Zigzag permutes 0..63.
  var
    natural: array[64, int16]
    magnitude: array[64, uint16]
  when not defined(jpegChecked):
    {.push boundChecks: off, overflowChecks: off, rangeChecks: off.}
  # One loop per step. GCC emits a packed multiply-high for `(a * b) shr 16`
  # when the result goes straight back into 16 bits.
  for i in 0 ..< 64:
    natural[i] = int16(coef[i])
  for i in 0 ..< 64:
    magnitude[i] = uint16(abs(natural[i])) + q.bias[i]
  for i in 0 ..< 64:
    magnitude[i] = uint16((uint32(magnitude[i]) * uint32(q.reciprocal[i])) shr 16)
  for i in 0 ..< 64:
    magnitude[i] = uint16((uint32(magnitude[i]) * uint32(q.scale[i])) shr 16)
  for i in 0 ..< 64:
    natural[i] = (if natural[i] < 0: -int16(magnitude[i])
    else: int16(magnitude[i]))
  for k, i in Zigzag:
    dst[k] = natural[i]
  when not defined(jpegChecked):
    {.pop.}

proc quantise*(q: WideQuantiser, coef: array[64, int32], dst: var array[64, int16]) =
  ## Uses exact division for a table that can include 16-bit DQT steps.
  for k, i in Zigzag:
    let
      divisor = 8 * int32(q[i])
      magnitude = (abs(coef[i]) + divisor div 2) div divisor
    dst[k] = int16(
      if coef[i] < 0:
        -magnitude
      else:
        magnitude
    )
