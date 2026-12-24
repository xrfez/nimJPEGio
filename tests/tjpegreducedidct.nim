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
##
## `transformFast` and `transformWide` give the same bytes for every block within
## `ReducedIdctLimit`, whose proof is the comment above it: at the limit in every product
## of a row and a column sign pattern, which holds the signs that make each sum largest,
## and in random blocks. Run it also with `-d:jpegChecked`: the 32-bit sums are then
## checked for overflow, and one past the limit has to overflow.
##
## Seen to fail: the limit raised to 1449: an overflow in the checked build, "fast and wide
## differ" in the others; lowered to 1447: the overflow one past it is missing. The choice in
## `transform` made always the 32-bit form: "random block 0 at limit 65536"; made with the
## limit plus 1: "32-bit form used beyond its limit". In `fastIdctOk`, either half of the
## comparison removed: "DC differs from side 1"; `limit` ignored for `FastIdctLimit`, or `<`
## for `<=`: "limit rejected". In the 32-bit form the rounding or a weight's step dropped, a
## weight exchanged, the reflection's sign, lines 1 and 2 swapped, the last transpose left
## out and the `max` of `sample` removed: "single coefficient".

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

proc checkForms(coef: Block, what: string) =
  ## The 32-bit form, and the one `reducedIdct` picks, against the 64-bit form.
  template compare(side: int, weights: untyped, columnShift, rowShift: int) =
    var fast, wide: Square
    transformFast(coef, fast, 0, side, weights, columnShift, rowShift)
    transformWide(coef, wide, 0, side, weights, columnShift, rowShift)
    doAssert fast == wide, "fast and wide differ at side " & $side & ": " & what
    doAssert reduced(coef, side) == wide, "picked form differs: " & what

  compare(4, Weights4, 12, 19)
  compare(2, Weights2, 13, 20)

proc checkSigns() =
  ## Every product of a row sign pattern and a column sign pattern, at the limit.
  for rowSigns in 0 ..< 256:
    for columnSigns in 0 ..< 256:
      var coef: Block
      for y in 0 ..< 8:
        for x in 0 ..< 8:
          let negative = (((rowSigns shr y) xor (columnSigns shr x)) and 1) == 1
          coef[y * 8 + x] =
            if negative:
              -ReducedIdctLimit
            else:
              ReducedIdctLimit
      checkForms(coef, "signs " & $rowSigns & " " & $columnSigns)

proc checkWithinLimit() =
  ## Dense and sparse random blocks within the limit, and blocks of 0 and +-limit.
  var rng = initRand(2468)
  for trial in 0 ..< 6000:
    var coef: Block
    for c in coef.mitems:
      c =
        case trial mod 3
        of 0:
          int32(rng.rand(-ReducedIdctLimit .. ReducedIdctLimit))
        of 1:
          (if rng.rand(7) == 0: int32(rng.rand(-200 .. 200)) else: 0)
        else:
          int32(rng.rand(-1 .. 1)) * ReducedIdctLimit
    checkForms(coef, "random block " & $trial)

proc checkLimitTest() =
  ## Both edges of the limit, one beyond each and the extremes of int32, in every place.
  const Limit = ReducedIdctLimit
  for i in 0 ..< 64:
    var coef: Block
    for v in [-Limit, Limit]:
      coef[i] = v
      doAssert fastIdctOk(coef, Limit), "limit rejected: " & $v & " at " & $i
    for v in [-Limit - 1, Limit + 1, low(int32), high(int32)]:
      coef[i] = v
      doAssert not fastIdctOk(coef, Limit),
        "out-of-range coefficient accepted: " & $v & " at " & $i

proc checkBeyondLimit() =
  ## One past the limit, with the signs of the heaviest line, a sum leaves 32 bits.
  func signOf(weight: int32): int32 =
    if weight < 0: -1 else: 1

  const Heaviest = Weights4[1]
  var coef: Block
  for y in 0 ..< 8:
    for x in 0 ..< 8:
      coef[y * 8 + x] =
        signOf(Heaviest[y]) * signOf(Heaviest[x]) * (ReducedIdctLimit + 1)
  doAssert reduced(coef, 4) == reference(coef, 4), "32-bit form used beyond its limit"
  when defined(jpegChecked) and compileOption("overflowChecks"):
    var square: Square
    doAssertRaises(OverflowDefect):
      transformFast(coef, square, 0, 4, Weights4, 12, 19)

proc main*() =
  checkWeights(Weights4)
  checkWeights(Weights2)
  checkSingles()
  checkRandom()
  checkDc()
  checkAverages()
  checkLayout()
  checkSigns()
  checkWithinLimit()
  checkLimitTest()
  checkBeyondLimit()
  checkRejected(0, 3, 3)
  checkRejected(-1, 4, 4)
  checkRejected(12, -4, 4)
  checkRejected(16, 1, 1)
  checkRejected(1, 4, 4)
  checkRejected(0, high(int), 2)

when isMainModule:
  main()
