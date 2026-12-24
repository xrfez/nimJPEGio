## Annex K quality scaling and quantisation of forward DCT coefficients in scan order.

from ./tables import Zigzag

{.push raises: [].}

type Quantiser* = object
  ## Precomputed rounding offsets and reciprocals for one natural-order table.
  bias, reciprocal: array[64, uint32]

const
  ReciprocalBits = 28
  # The AAN scale products in natural order, multiplied by 2^14 and rounded.
  AanScale = [
    16384'u32, 22725, 21407, 19266, 16384, 12873, 8867, 4520, 22725, 31521, 29692,
    26722, 22725, 17855, 12299, 6270, 21407, 29692, 27969, 25172, 21407, 16819, 11585,
    5906, 19266, 26722, 25172, 22654, 19266, 15137, 10426, 5315, 16384, 22725, 21407,
    19266, 16384, 12873, 8867, 4520, 12873, 17855, 16819, 15137, 12873, 10114, 6967,
    3552, 8867, 12299, 11585, 10426, 8867, 6967, 4799, 2446, 4520, 6270, 5906, 5315,
    4520, 3552, 2446, 1247,
  ]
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

func initQuantiser*(table: array[64, byte], fastDct = false): Quantiser =
  ## Prepares natural-order steps in 1..255, for `fdctFast` when `fastDct`
  ## is set and for `fdct` otherwise.
  const scale = 1'u32 shl ReciprocalBits
  for i, step in table:
    let divisor =
      if fastDct:
        # Remove the AAN scale and the common factor of eight in one division.
        (uint32(step) * AanScale[i] + 1024) shr 11
      else:
        8 * uint32(step)
    result.bias[i] = divisor div 2
    result.reciprocal[i] = (scale + divisor - 1) div divisor

proc quantise*(q: Quantiser, coef: array[64, int32], dst: var array[64, int16]) =
  ## Divides natural-order DCT outputs by the prepared divisors, rounding
  ## ties away from zero. Writes signed results in zigzag order.
  # The largest divisor is 3925 and |coef| <= 24000 for either DCT.
  # The biased dividend is below 26000, so rounding the reciprocal up adds
  # less than 26000/2^28, below the smallest gap 1/3925 to the next integer.
  when not defined(jpegChecked):
    {.push boundChecks: off, overflowChecks: off.}
  for k, i in Zigzag:
    let
      c = coef[i]
      dividend = uint32(abs(c)) + q.bias[i]
      magnitude = int16((uint64(dividend) * uint64(q.reciprocal[i])) shr ReciprocalBits)
    dst[k] =
      if c < 0:
        -magnitude
      else:
        magnitude
  when not defined(jpegChecked):
    {.pop.}
