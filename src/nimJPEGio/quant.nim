## Quantisation of forward DCT coefficients into JPEG scan order.

from ./tables import Zigzag

{.push raises: [].}

type Quantiser* = object
  ## Precomputed rounding offsets and reciprocals for one natural-order table.
  bias, reciprocal: array[64, uint32]

const ReciprocalBits = 26

func initQuantiser*(table: array[64, byte]): Quantiser =
  ## Prepares a natural-order table of steps in 1..255 for use with `fdct`.
  const scale = 1'u32 shl ReciprocalBits
  for i, step in table:
    let divisor = 8 * uint32(step)
    result.bias[i] = divisor div 2
    result.reciprocal[i] = (scale + divisor - 1) div divisor

proc quantise*(q: Quantiser, coef: array[64, int32], dst: var array[64, int16]) =
  ## Divides natural-order `fdct` outputs by eight times each step, rounding
  ## ties away from zero. Writes the signed results in zigzag order.
  # Zigzag permutes 0..63. |coef| <= 8192, so the biased dividend is at most
  # 9212 and the reciprocal at most 2^23. Rounding the reciprocal up adds
  # less than 9212/2^26 to the quotient, below the smallest gap 1/2040 to
  # the next integer. The product fits uint64 and the result is within ±1024.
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
