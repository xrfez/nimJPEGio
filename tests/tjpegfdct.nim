## Changing F0298's input to 298831336 broke the literal check. A 14-bit column
## shift exceeded the scaled range. Multiplying the DC intermediate by 16
## before dividing it back out overflowed with -d:jpegChecked. Dropping the
## sign broke the DC bound and swapping adjacent outputs broke the AC bound.
## Replacing F1501 with F1175 failed the cosine comparison. Columns first
## changed the impulse rounding. Rounding the reciprocal down failed at Q=6,
## c=-8184. Removing the checked coefficient assertion accepted -8193.
## Duplicating Zigzag's last index failed the compile-time permutation check.
## With that check removed, the duplicate broke the first round-trip sample.
## Reading coefficients in scan order broke the first round-trip sample.
## Without the assertions check, the bounds test expected a defect in a danger build.

import std/[algorithm, assertions, math, random]
import nimJPEGio/[dctconsts, fdct, idct, quant]
from nimJPEGio/tables import Zigzag

type Block = array[64, int32]

func unitTable(): array[64, byte] =
  result.fill(1)

proc checkExtremes() =
  let q = initQuantiser(unitTable())
  var
    data: Block
    coded: array[64, int16]
  for rows in 0 .. 255:
    for cols in 0 .. 255:
      for y in 0 ..< 8:
        for x in 0 ..< 8:
          let sign = ((rows shr y) xor (cols shr x)) and 1
          data[8 * y + x] = int32(255 * sign - 128)
      fdct(data)
      for c in data:
        doAssert abs(c) <= 8192, "scaled DCT range"
      q.quantise(data, coded)
      doAssert coded[0] in -1024 .. 1016, "DC range"
      for k in 1 ..< 64:
        doAssert abs(coded[k]) <= 1023, "AC range"

func basis(): array[8, array[8, float64]] =
  for k in 0 ..< 8:
    let scale =
      if k == 0:
        sqrt(0.125)
      else:
        0.5
    for x in 0 ..< 8:
      result[k][x] = scale * cos(PI * float64((2 * x + 1) * k) / 16)

proc checkDct(samples: Block) =
  let weights = basis()
  var data = samples
  fdct(data)
  for v in 0 ..< 8:
    for u in 0 ..< 8:
      var expected = 0.0
      for y in 0 ..< 8:
        for x in 0 ..< 8:
          expected += float64(samples[8 * y + x]) * weights[v][y] * weights[u][x]
      let i = 8 * v + u
      doAssert abs(float64(data[i]) / 8 - expected) < 0.25, "DCT error at " & $i

proc randomBlock(rng: var Rand): Block =
  for sample in result.mitems:
    sample = int32(rng.rand(-128 .. 127))

proc checkAccuracy() =
  var flat, edge, checker: Block
  for level in -128 .. 127:
    flat.fill(int32(level))
    checkDct(flat)
  for i in 0 ..< 64:
    let (x, y) = (i mod 8, i div 8)
    edge[i] = if x < 3: -128 else: 127
    checker[i] = if (x + y) mod 2 == 0: -128 else: 127
  checkDct(edge)
  checkDct(checker)
  var rng = initRand(8432)
  for trial in 0 ..< 1024:
    checkDct(randomBlock(rng))

  # A unit impulse rounds to 6 in the first horizontal AC slot, then to
  # 2 on division by four. The vertical AC sees the exact row DC of 4.
  var impulse: Block
  impulse[0] = 1
  fdct(impulse)
  doAssert impulse[1] == 2 and impulse[8] == 1, "row pass rounding"

proc checkDivision() =
  # Each slot visits the full coefficient range. Vary both the step and the
  # coefficient across slots to catch a permutation at either input.
  const limit = 8192
  var
    table: array[64, byte]
    data: Block
    coded: array[64, int16]
  for first in countup(1, 255, 64):
    for i in 0 ..< 64:
      table[i] = byte(min(first + i, 255))
    let q = initQuantiser(table)
    for start in 0 .. 2 * limit:
      for i in 0 ..< data.len:
        data[i] = int32((start + i) mod (2 * limit + 1) - limit)
      q.quantise(data, coded)
      for k, i in Zigzag:
        let
          c = int(data[i])
          step = int(table[i])
          expected = (c + sgn(c) * 4 * step) div (8 * step)
        doAssert coded[k] == expected, "division at Q=" & $step & ", c=" & $c

proc checkRoundTrip() =
  let q = initQuantiser(unitTable())
  var rng = initRand(1764)
  for trial in 0 ..< 1024:
    let samples = randomBlock(rng)
    var
      data = samples
      coded: array[64, int16]
      pixels: array[64, byte]
    fdct(data)
    q.quantise(data, coded)
    for k, i in Zigzag:
      data[i] = int32(coded[k]) # Dequantisation by one only undoes the scan order.
    idct(data, pixels, 0, 8, false)
    for i, pixel in pixels:
      doAssert abs(int32(pixel) - 128 - samples[i]) <= 1, "round trip at sample " & $i

proc main*() =
  block constants:
    const expected =
      [2446'i64, 3196, 4433, 6270, 7373, 9633, 12299, 15137, 16069, 16819, 20995, 25172]
    doAssert [
      F0298, F0390, F0541, F0765, F0899, F1175, F1501, F1847, F1961, F2053, F2562, F3072
    ] == expected, "13-bit DCT constants"

  checkExtremes()
  checkAccuracy()
  checkDivision()
  when defined(jpegChecked) and compileOption("assertions"):
    block coefficientBounds:
      let q = initQuantiser(unitTable())
      var
        data: Block
        coded: array[64, int16]
      for c in [-8193'i32, 8193'i32, low(int32), high(int32)]:
        data[Zigzag[^1]] = c
        doAssertRaises(AssertionDefect):
          q.quantise(data, coded)
  checkRoundTrip()

when isMainModule:
  main()
