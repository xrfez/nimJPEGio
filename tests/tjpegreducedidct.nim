## Reduced inverse DCT against the cosine sums and a direct two-pass reference.
## Include the module to check its private Q13 weights before sample rounding.
##
## Failures seen with 20995 changed to 20994, the odd sum added at both ends,
## the column shift raised by one, the DC bias lowered by one and rows reversed.
## A 32-bit even product overflowed on a random block with `-d:jpegChecked`.
## Ignoring base or stride and removing the clamp, either transform branch,
## each layout check or coefficient clearing separately also failed.
## Removing the overflow and bounds push failed this file at compile time
## (`overflow checks still on`).

import std/[assertions, math, random]
import nimJPEGio/idct
include nimJPEGio/reducedidct

type
  Block = array[64, int32]
  Square = array[16, byte]

func weight(side, position, k: int): int64 =
  let width = 8 div side
  if k == 0:
    result = int64(width * 8192)
  else:
    var sum = 0.0
    for x in position * width ..< (position + 1) * width:
      sum += sqrt(2.0) * cos(float((2 * x + 1) * k) * PI / 16.0)
    result = int64(round(sum * 8192.0))

proc checkWeights[N: static int](weights: array[N, Weights]) =
  for k in 0 ..< 8:
    var impulse: array[8, int32]
    impulse[k] = 1 shl 12
    let line = reducedLine(impulse, 0, 1, weights, 12)
    for i, w in weights:
      doAssert w[k] == weight(2 * N, i, k), "Q13 weight differs"
      let sign = if k mod 2 == 0: 1 else: -1
      doAssert line[line.high - i] == sign * line[i], "mirror sign differs"

func reference(coef: Block, side: int): Square =
  if side == 1:
    result[0] = byte(clamp(128 + ((coef[0] + 4) shr 3), 0, 255))
  else:
    var matrix: array[4, array[8, int64]]
    for i in 0 ..< side:
      for k in 0 ..< 8:
        matrix[i][k] = weight(side, i, k)
    let first = if side == 4: 12 else: 13
    let second = if side == 4: 19 else: 20
    var tmp: array[4, array[8, int64]]
    for y in 0 ..< side:
      for x in 0 ..< 8:
        var sum = 0'i64
        for k in 0 ..< 8:
          sum += matrix[y][k] * coef[k * 8 + x]
        tmp[y][x] = (sum + (1'i64 shl (first - 1))) shr first
    for y in 0 ..< side:
      for x in 0 ..< side:
        var sum = 0'i64
        for k in 0 ..< 8:
          sum += matrix[x][k] * tmp[y][k]
        let v = (sum + (1'i64 shl (second - 1))) shr second
        result[y * side + x] = byte(clamp(v + 128, 0, 255))

proc reduced(input: Block, side: int): Square =
  var coef = input
  reducedIdct(coef, result, 0, side, side)

proc checkSingles() =
  for k in 0 ..< 64:
    for value in [1'i32, -1, 1000, -1000]:
      var coef: Block
      coef[k] = value
      for side in [4, 2, 1]:
        doAssert reduced(coef, side) == reference(coef, side),
          "single coefficient " & $k & " at " & $value & ", side " & $side

proc checkRandom() =
  var rng = initRand(7531)
  # Small blocks exercise rounding even when large blocks saturate.
  for limit in [64, 65536]:
    for trial in 0 ..< 512:
      var coef: Block
      for c in coef.mitems:
        c = int32(rng.rand(-limit .. limit))
      coef[trial mod 64] = int32(limit)
      coef[(trial + 1) mod 64] = int32(-limit)
      for side in [4, 2, 1]:
        doAssert reduced(coef, side) == reference(coef, side),
          "random block " & $trial & " at limit " & $limit & ", side " & $side

proc checkDc() =
  for dc in [-65536'i32, -1028, -1024, -12, -5, -4, 0, 3, 4, 12, 1019, 1020, 65536]:
    var coef: Block
    coef[0] = dc
    let flat = reduced(coef, 1)[0]
    doAssert flat == reference(coef, 1)[0], "DC rounding or clamp differs"
    for side in [4, 2]:
      let square = reduced(coef, side)
      for i in 0 ..< side * side:
        doAssert square[i] == flat, "DC differs from side 1"

proc checkAverages() =
  var coef: Block
  coef[0] = 80
  coef[1] = -180
  coef[8] = 123
  coef[9] = 49
  coef[16] = -34
  var copy = coef
  var full: array[64, byte]
  idct(copy, full, 0, 8, false)
  for side in [4, 2]:
    let square = reduced(coef, side)
    let width = 8 div side
    let area = width * width
    for y in 0 ..< side:
      for x in 0 ..< side:
        var sum = 0
        for dy in 0 ..< width:
          for dx in 0 ..< width:
            sum += int(full[(y * width + dy) * 8 + x * width + dx])
        let average = (sum + area div 2) div area
        doAssert abs(int(square[y * side + x]) - average) <= 2,
          "full IDCT average differs"

proc checkLayout() =
  const
    Base = 11
    Stride = 9
  for side in [4, 2, 1]:
    var coef: Block
    for i in 0 ..< 64:
      coef[i] = int32(i + 1)
    let square = reference(coef, side)
    var dst: array[54, byte]
    for b in dst.mitems:
      b = 173
    var expected = dst
    for y in 0 ..< side:
      for x in 0 ..< side:
        expected[Base + y * Stride + x] = square[y * side + x]
    reducedIdct(coef, dst, Base, Stride, side)
    doAssert dst == expected, "strided square or neighbour changed"
    doAssert coef == default(Block), "coefficients not cleared"

proc checkRejected(base, stride, side: int) =
  var coef: Block
  coef[0] = 16
  let original = coef
  var dst: Square
  reducedIdct(coef, dst, base, stride, side)
  doAssert dst == default(Square) and coef == original, "invalid layout changed buffers"

proc main*() =
  checkWeights(Weights4)
  checkWeights(Weights2)
  checkSingles()
  checkRandom()
  checkDc()
  checkAverages()
  checkLayout()
  checkRejected(0, 3, 3)
  checkRejected(-1, 4, 4)
  checkRejected(12, -4, 4)
  checkRejected(16, 1, 1)
  checkRejected(1, 4, 4)
  checkRejected(0, high(int), 2)

when isMainModule:
  main()
