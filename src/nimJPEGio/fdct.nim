## Scalar forward DCT for level-shifted 8-bit samples.

import ./dctconsts

{.push raises: [].}

# Each line spans indices 8*r + 0..7 or c + 8*(0..7), with r and c in 0..7.
# Expanding the eight outputs gives absolute weight sums at most 65536 before
# the shift. Inputs of magnitude 128 therefore give rows bounded by 4096 and
# columns by 8192. Even before cancellation the largest odd sum is bounded by
# (2*25172 + 4*20995 + 4*16069 + 8*9633) * 4096, below 2^31 with rounding.
when not defined(jpegChecked):
  {.push boundChecks: off, overflowChecks: off.}

func descale(x: int32, shift: static int): int32 {.inline.} =
  (x + (1'i32 shl (shift - 1))) shr shift

proc transformLine(
    data: var array[64, int32], start: int, stride, shift: static int
) {.inline.} =
  # Mirrored pairs feed the even frequencies through their sums and the odd
  # frequencies through their differences. Read the whole line before writing.
  let
    s0 = data[start] + data[start + 7 * stride]
    s1 = data[start + stride] + data[start + 6 * stride]
    s2 = data[start + 2 * stride] + data[start + 5 * stride]
    s3 = data[start + 3 * stride] + data[start + 4 * stride]
    d0 = data[start] - data[start + 7 * stride]
    d1 = data[start + stride] - data[start + 6 * stride]
    d2 = data[start + 2 * stride] - data[start + 5 * stride]
    d3 = data[start + 3 * stride] - data[start + 4 * stride]

  let
    t10 = s0 + s3
    t11 = s1 + s2
    t12 = s1 - s2
    t13 = s0 - s3
    even = (t12 + t13) * int32(F0541)
  data[start] = descale((t10 + t11) * 8192, shift)
  data[start + 4 * stride] = descale((t10 - t11) * 8192, shift)
  data[start + 2 * stride] = descale(even + t13 * int32(F0765), shift)
  data[start + 6 * stride] = descale(even - t12 * int32(F1847), shift)

  let
    pair3 = d3 + d1
    pair4 = d2 + d0
    common = (pair3 + pair4) * int32(F1175)
    z1 = (d3 + d0) * -int32(F0899)
    z2 = (d2 + d1) * -int32(F2562)
    z3 = common - pair3 * int32(F1961)
    z4 = common - pair4 * int32(F0390)
  data[start + stride] = descale(d0 * int32(F1501) + z1 + z4, shift)
  data[start + 3 * stride] = descale(d1 * int32(F3072) + z2 + z3, shift)
  data[start + 5 * stride] = descale(d2 * int32(F2053) + z2 + z4, shift)
  data[start + 7 * stride] = descale(d3 * int32(F0298) + z1 + z3, shift)

proc fdct*(data: var array[64, int32]) =
  ## Replaces an 8x8 row-major block in -128..127 with natural-order DCT
  ## coefficients scaled by eight. The row pass retains two fractional bits.
  ## The caller ensures the range: beyond it the result can wrap.
  for r in 0 ..< 8:
    transformLine(data, r * 8, 1, 13 - 2)
  for c in 0 ..< 8:
    transformLine(data, c, 8, 13 + 2)

func fastMultiply(value, weight: int32): int32 {.inline.} =
  # libjpeg's fast integer DCT truncates after each multiplication.
  (value * weight) shr 8

proc transformFastLine(
    data: var array[64, int32], start: int, stride: static int
) {.inline.} =
  # The Arai, Agui and Nakajima transform leaves a scale per frequency.
  let
    s0 = data[start] + data[start + 7 * stride]
    s1 = data[start + stride] + data[start + 6 * stride]
    s2 = data[start + 2 * stride] + data[start + 5 * stride]
    s3 = data[start + 3 * stride] + data[start + 4 * stride]
    d0 = data[start] - data[start + 7 * stride]
    d1 = data[start + stride] - data[start + 6 * stride]
    d2 = data[start + 2 * stride] - data[start + 5 * stride]
    d3 = data[start + 3 * stride] - data[start + 4 * stride]
    sum03 = s0 + s3
    sum12 = s1 + s2
    diff03 = s0 - s3
    diff12 = s1 - s2
    even = fastMultiply(diff12 + diff03, 181)
  data[start] = sum03 + sum12
  data[start + 4 * stride] = sum03 - sum12
  data[start + 2 * stride] = diff03 + even
  data[start + 6 * stride] = diff03 - even

  let
    near = d3 + d2
    middle = d2 + d1
    far = d1 + d0
    common = fastMultiply(near - far, 98)
    low = fastMultiply(near, 139) + common
    high = fastMultiply(far, 334) + common
    mid = fastMultiply(middle, 181)
    sum = d0 + mid
    diff = d0 - mid
  data[start + stride] = sum + high
  data[start + 3 * stride] = diff - low
  data[start + 5 * stride] = diff + low
  data[start + 7 * stride] = sum - high

proc fdctFast*(data: var array[64, int32]) =
  ## Transforms an 8x8 block of level-shifted 8-bit samples as libjpeg's
  ## fast integer DCT, in natural order. Quantisation must absorb the AAN scales.
  # Each row result has magnitude at most 1700, and each final coefficient
  # at most 24000. The largest product before shifting is below 2^23.
  for r in 0 ..< 8:
    transformFastLine(data, r * 8, 1)
  for c in 0 ..< 8:
    transformFastLine(data, c, 8)

when not defined(jpegChecked):
  {.pop.}
