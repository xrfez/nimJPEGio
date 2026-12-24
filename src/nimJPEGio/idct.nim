## `idct` transforms dequantised blocks into samples. Imports `dctconsts`.

import ./dctconsts

{.push raises: [].}

func out8(v: int64): byte {.inline.} =
  ## A level-shifted sample: `v + 128` limited to 0..255.
  if v < -128:
    0'u8
  elif v > 127:
    255'u8
  else:
    byte(v + 128)

const Pass1 = 2

# The fast transform. The two passes of the transform below on 32-bit lanes: `V8` holds
# one value for each of 8 columns (or rows), every statement is a loop over its 8 lanes,
# and the compiler turns each loop into one vector operation. The result is that of the
# 64-bit code below, bit for bit, as long as no intermediate leaves 32 bits. Every
# intermediate is a sum of the 8 inputs times constants whose absolute values add up to at
# most 61214 (the sum of the absolute weights of each of them, found by following the
# weights through the steps), so with inputs of at most `FastIdctLimit` = 1173 the first
# pass stays below 2^27 and its results (at most (61214 * 1173 + 1024) shr 11 = 35061 in
# absolute value) are the inputs of the second, whose intermediates stay below
# 35061 * 61214 + 2^17 < 2^31. A block with a larger coefficient (damaged data, or the
# extremes of a very coarse table) takes the 64-bit code. Built with the checks on, the
# adds and multiplies here are checked, which is the test of this argument.
const FastIdctLimit* = 1173'i32
  ## A coefficient beyond this absolute value must not go through `idctFast`.

type V8 = array[8, int32]

when not defined(jpegChecked):
  {.push boundChecks: off, overflowChecks: off.}

template lane*[W: static int, T](r: var array[W, T], e: untyped) =
  ## Sets every lane `c` of `r` to `e`.
  for c {.inject.} in 0 ..< W:
    r[c] = e

proc core8(i: array[8, V8], o: var array[8, V8], sh: static int) {.inline.} =
  const
    A0298 = int32(F0298)
    A0390 = int32(F0390)
    A0541 = int32(F0541)
    A0765 = int32(F0765)
    A0899 = int32(F0899)
    A1175 = int32(F1175)
    A1501 = int32(F1501)
    A1847 = int32(F1847)
    A1961 = int32(F1961)
    A2053 = int32(F2053)
    A2562 = int32(F2562)
    A3072 = int32(F3072)
    Rnd = 1'i32 shl (sh - 1)
  var z1, z2, z3, z4, z5, tmp0, tmp1, tmp2, tmp3, t10, t11, t12, t13: V8
  lane(z1, (i[2][c] + i[6][c]) * A0541)
  lane(tmp2, z1[c] - i[6][c] * A1847)
  lane(tmp3, z1[c] + i[2][c] * A0765)
  lane(tmp0, (i[0][c] + i[4][c]) shl 13)
  lane(tmp1, (i[0][c] - i[4][c]) shl 13)
  lane(t10, tmp0[c] + tmp3[c])
  lane(t13, tmp0[c] - tmp3[c])
  lane(t11, tmp1[c] + tmp2[c])
  lane(t12, tmp1[c] - tmp2[c])
  lane(z1, i[7][c] + i[1][c])
  lane(z2, i[5][c] + i[3][c])
  lane(z3, i[7][c] + i[3][c])
  lane(z4, i[5][c] + i[1][c])
  lane(z5, (z3[c] + z4[c]) * A1175)
  lane(tmp0, i[7][c] * A0298)
  lane(tmp1, i[5][c] * A2053)
  lane(tmp2, i[3][c] * A3072)
  lane(tmp3, i[1][c] * A1501)
  lane(z1, z1[c] * -A0899)
  lane(z2, z2[c] * -A2562)
  lane(z3, z3[c] * -A1961 + z5[c])
  lane(z4, z4[c] * -A0390 + z5[c])
  lane(tmp0, tmp0[c] + z1[c] + z3[c])
  lane(tmp1, tmp1[c] + z2[c] + z4[c])
  lane(tmp2, tmp2[c] + z2[c] + z3[c])
  lane(tmp3, tmp3[c] + z1[c] + z4[c])
  lane(o[0], (t10[c] + tmp3[c] + Rnd) shr sh)
  lane(o[7], (t10[c] - tmp3[c] + Rnd) shr sh)
  lane(o[1], (t11[c] + tmp2[c] + Rnd) shr sh)
  lane(o[6], (t11[c] - tmp2[c] + Rnd) shr sh)
  lane(o[2], (t12[c] + tmp1[c] + Rnd) shr sh)
  lane(o[5], (t12[c] - tmp1[c] + Rnd) shr sh)
  lane(o[3], (t13[c] + tmp0[c] + Rnd) shr sh)
  lane(o[4], (t13[c] - tmp0[c] + Rnd) shr sh)

when not defined(jpegChecked):
  {.pop.}

proc idctFast*(
    coef: var array[64, int32], dst: var openArray[byte], base, stride: int
) =
  ## Transforms coefficients within `FastIdctLimit` and clears `coef`. The caller
  ## checks the coefficients and that all eight rows fit at nonnegative `base` and `stride`.
  when not defined(jpegChecked):
    {.push boundChecks: off, overflowChecks: off.}
  var a, b: array[8, V8]
  for k in 0 ..< 8:
    for c in 0 ..< 8:
      a[k][c] = coef[k * 8 + c]
  core8(a, b, 11)
  # `b[r][c]` is row `r`, column `c`; the second pass has the 8 rows as its lanes
  for r in 0 ..< 8:
    for c in 0 ..< 8:
      a[c][r] = b[r][c]
  core8(a, b, 18)
  # `b[x]` holds column `x`. Limiting to 0..255 along these lanes is packed arithmetic; the
  # transpose below then only moves bytes. After the shift by 18 a value is below 2^13 in
  # absolute value, so adding 128 cannot overflow.
  var pixels: array[8, array[8, byte]]
  for x in 0 ..< 8:
    for r in 0 ..< 8:
      pixels[x][r] = byte(min(max(b[x][r] + 128, 0), 255))
  for r in 0 ..< 8:
    var row: array[8, byte]
    for x in 0 ..< 8:
      row[x] = pixels[x][r]
    copyMem(addr dst[base + r * stride], addr row, 8)
  for i in 0 ..< 64:
    coef[i] = 0
  when not defined(jpegChecked):
    {.pop.}

proc wideColumns(coef: array[64, int32], ws: var array[64, int64]) {.inline.} =
  ## Transforms columns into the intermediate workspace. unchecked: see `idctWide` for the bounds
  when not defined(jpegChecked):
    {.push overflowChecks: off, boundChecks: off.}
  for c in 0 ..< 8:
    if coef[c + 8] == 0 and coef[c + 16] == 0 and coef[c + 24] == 0 and coef[c + 32] == 0 and
        coef[c + 40] == 0 and coef[c + 48] == 0 and coef[c + 56] == 0:
      let dc = int64(coef[c]) shl Pass1
      for r in 0 ..< 8:
        ws[c + 8 * r] = dc
    else:
      var z2 = int64(coef[c + 16])
      var z3 = int64(coef[c + 48])
      var z1 = (z2 + z3) * F0541
      var tmp2 = z1 - z3 * F1847
      var tmp3 = z1 + z2 * F0765
      z2 = int64(coef[c])
      z3 = int64(coef[c + 32])
      var tmp0 = (z2 + z3) shl 13
      var tmp1 = (z2 - z3) shl 13
      let tmp10 = tmp0 + tmp3
      let tmp13 = tmp0 - tmp3
      let tmp11 = tmp1 + tmp2
      let tmp12 = tmp1 - tmp2
      tmp0 = int64(coef[c + 56])
      tmp1 = int64(coef[c + 40])
      tmp2 = int64(coef[c + 24])
      tmp3 = int64(coef[c + 8])
      z1 = tmp0 + tmp3
      z2 = tmp1 + tmp2
      z3 = tmp0 + tmp2
      var z4 = tmp1 + tmp3
      let z5 = (z3 + z4) * F1175
      tmp0 *= F0298
      tmp1 *= F2053
      tmp2 *= F3072
      tmp3 *= F1501
      z1 *= -F0899
      z2 *= -F2562
      z3 = z3 * -F1961 + z5
      z4 = z4 * -F0390 + z5
      tmp0 += z1 + z3
      tmp1 += z2 + z4
      tmp2 += z2 + z3
      tmp3 += z1 + z4
      const Sh = 13 - Pass1
      const Rnd = 1 shl (Sh - 1)
      ws[c] = (tmp10 + tmp3 + Rnd) shr Sh
      ws[c + 56] = (tmp10 - tmp3 + Rnd) shr Sh
      ws[c + 8] = (tmp11 + tmp2 + Rnd) shr Sh
      ws[c + 48] = (tmp11 - tmp2 + Rnd) shr Sh
      ws[c + 16] = (tmp12 + tmp1 + Rnd) shr Sh
      ws[c + 40] = (tmp12 - tmp1 + Rnd) shr Sh
      ws[c + 24] = (tmp13 + tmp0 + Rnd) shr Sh
      ws[c + 32] = (tmp13 - tmp0 + Rnd) shr Sh
  when not defined(jpegChecked):
    {.pop.}

proc wideRows(
    ws: array[64, int64], dst: var openArray[byte], base, stride: int
) {.inline.} =
  ## Transforms rows and applies the final level shift. unchecked: see `idctWide` for the bounds
  when not defined(jpegChecked):
    {.push overflowChecks: off, boundChecks: off.}
  for r in 0 ..< 8:
    let w = 8 * r
    let o = base + r * stride
    const Sh2 = 13 + Pass1 + 3
    const Rnd2 = 1 shl (Sh2 - 1)
    if ws[w + 1] == 0 and ws[w + 2] == 0 and ws[w + 3] == 0 and ws[w + 4] == 0 and
        ws[w + 5] == 0 and ws[w + 6] == 0 and ws[w + 7] == 0:
      let v = out8((ws[w] + (1 shl (Pass1 + 2))) shr (Pass1 + 3))
      for x in 0 ..< 8:
        dst[o + x] = v
    else:
      var z2 = ws[w + 2]
      var z3 = ws[w + 6]
      var z1 = (z2 + z3) * F0541
      var tmp2 = z1 - z3 * F1847
      var tmp3 = z1 + z2 * F0765
      var tmp0 = (ws[w] + ws[w + 4]) shl 13
      var tmp1 = (ws[w] - ws[w + 4]) shl 13
      let tmp10 = tmp0 + tmp3
      let tmp13 = tmp0 - tmp3
      let tmp11 = tmp1 + tmp2
      let tmp12 = tmp1 - tmp2
      tmp0 = ws[w + 7]
      tmp1 = ws[w + 5]
      tmp2 = ws[w + 3]
      tmp3 = ws[w + 1]
      z1 = tmp0 + tmp3
      z2 = tmp1 + tmp2
      z3 = tmp0 + tmp2
      var z4 = tmp1 + tmp3
      let z5 = (z3 + z4) * F1175
      tmp0 *= F0298
      tmp1 *= F2053
      tmp2 *= F3072
      tmp3 *= F1501
      z1 *= -F0899
      z2 *= -F2562
      z3 = z3 * -F1961 + z5
      z4 = z4 * -F0390 + z5
      tmp0 += z1 + z3
      tmp1 += z2 + z4
      tmp2 += z2 + z3
      tmp3 += z1 + z4
      dst[o] = out8((tmp10 + tmp3 + Rnd2) shr Sh2)
      dst[o + 7] = out8((tmp10 - tmp3 + Rnd2) shr Sh2)
      dst[o + 1] = out8((tmp11 + tmp2 + Rnd2) shr Sh2)
      dst[o + 6] = out8((tmp11 - tmp2 + Rnd2) shr Sh2)
      dst[o + 2] = out8((tmp12 + tmp1 + Rnd2) shr Sh2)
      dst[o + 5] = out8((tmp12 - tmp1 + Rnd2) shr Sh2)
      dst[o + 3] = out8((tmp13 + tmp0 + Rnd2) shr Sh2)
      dst[o + 4] = out8((tmp13 - tmp0 + Rnd2) shr Sh2)
  when not defined(jpegChecked):
    {.pop.}

proc idctWide*(
    coef: var array[64, int32], dst: var openArray[byte], base, stride: int
) =
  ## The transform of `idct` on 64-bit values, for any coefficients clamped to +-2^16 (the
  ## arithmetic stays below 2^50, so nothing overflows); the caller has tested `base` and
  ## `stride`. It runs unchecked for speed. `coef` is zeroed.
  var ws: array[64, int64]
  wideColumns(coef, ws)
  wideRows(ws, dst, base, stride)
  for i in 0 ..< 64:
    coef[i] = 0

func fastIdctOk*(coef: array[64, int32], limit = FastIdctLimit): bool =
  ## Whether every coefficient is within `limit`. Within `FastIdctLimit` `idctFast` is exact.
  # The smallest and the largest, not the largest `abs`: that overflows for low(int32), and
  # its check would keep this loop from being vectorised.
  var lo, hi = 0'i32
  for c in coef:
    lo = min(lo, c)
    hi = max(hi, c)
  result = lo >= -limit and hi <= limit

proc idct*(
    coef: var array[64, int32],
    dst: var openArray[byte],
    base, stride: int,
    dcOnly: bool,
) =
  ## The 8x8 inverse DCT of dequantised, natural-order coefficients into the
  ## plane at `base`, rows `stride` apart, with the +128 level shift and
  ## clamping. The coefficients were clamped to +-2^16. Within `FastIdctLimit` the 32-bit
  ## lanes of `idctFast` are used (see the proof above it), beyond it the 64-bit code of
  ## `idctWide`; both give the same bytes. `dcOnly`: all other coefficients are zero.
  ## Clears `coef` after writing. Leaves both buffers intact if the destination cannot
  ## hold the block or if `base` or `stride` is negative.
  # The last row must start at `lastStart` or before: base + 7 * stride <= lastStart, written
  # so that no `base` or `stride` can overflow it. All the code below relies on this test.
  let lastStart = dst.len - 8
  if base < 0 or stride < 0 or base > lastStart or stride > (lastStart - base) div 7:
    return
  if dcOnly:
    # the column and row shortcuts of `idctWide` give (dc + 4) shr 3 for every sample
    let v = out8((int64(coef[0]) + 4) shr 3)
    # unchecked: base and stride are not negative, so every index lies between `base` and
    # base + 7 * stride + 7, which the test above keeps at dst.len - 1 or below
    when not defined(jpegChecked):
      {.push boundChecks: off, overflowChecks: off.}
    for r in 0 ..< 8:
      for x in 0 ..< 8:
        dst[base + r * stride + x] = v
    when not defined(jpegChecked):
      {.pop.}
    coef[0] = 0
  elif fastIdctOk(coef):
    idctFast(coef, dst, base, stride)
  else:
    idctWide(coef, dst, base, stride)
