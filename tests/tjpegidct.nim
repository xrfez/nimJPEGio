## The two inverse transforms of the JPEG decoder: the 32-bit lanes
## (`idctFast`) and the 64-bit code (`idctWide`) give the same bytes for every block whose
## coefficients are within `FastIdctLimit`, and `idct` takes the fast one exactly there.
## The proof that the 32-bit sums cannot overflow is the comment above `FastIdctLimit`;
## this is its boundary test: blocks of coefficients at exactly +-`FastIdctLimit` in every
## sign pattern that is a product of a row pattern and a column pattern (the signs that
## make the weights of a one-dimensional pass add up, which is how an intermediate reaches
## its worst case), all with the same sign, and random mixes. Run it also with
## `-d:jpegChecked`: the 32-bit arithmetic is then checked for
## overflow at the limit.
##
## It imports the internal IDCT module directly.
##
## Seen to fail: `FastIdctLimit` raised to 1174 (and to 1400): the checked build stops with
## an overflow in the 32-bit pass, so the limit is tight; one constant of the 32-bit pass
## changed by one: "fast and wide differ". In `fastIdctOk`, either half of the comparison
## removed, or the magnitude taken as `-lo`: "out-of-range coefficient accepted" and an
## overflow at low(int32); `<` for `<=`: "limit rejected". Either limit of `idctFast` or
## that of the flat fill replaced by a wrap: "DC samples differ". Each of the four conditions
## of the destination test in `idct` removed: "destination changed"; the last row's end
## computed as a sum again: an overflow.

import nimJPEGio/idct

proc checkBlock(c: array[64, int32], what: string) =
  var a = c
  var b = c
  var da = newSeq[byte](64)
  var db = newSeq[byte](64)
  idctFast(a, da, 0, 8)
  idctWide(b, db, 0, 8)
  doAssert da == db, "fast and wide differ: " & what
  for i in 0 ..< 64:
    doAssert a[i] == 0 and b[i] == 0, "coef not zeroed: " & what
  # through the dispatcher, with a stride and an offset
  var d = c
  var dd = newSeq[byte](5 + 7 * 20 + 8)
  idct(d, dd, 5, 20, false)
  for r in 0 ..< 8:
    for x in 0 ..< 8:
      doAssert dd[5 + r * 20 + x] == db[r * 8 + x], "dispatcher differs: " & what

proc checkFastLimit() =
  ## Both edges of the limit, one beyond each and the extremes of int32, in every place.
  const M = FastIdctLimit
  for i in 0 ..< 64:
    var coef: array[64, int32]
    for v in [-M, M]:
      coef[i] = v
      doAssert fastIdctOk(coef), "limit rejected: " & $v & " at " & $i
    for v in [-M - 1, M + 1, low(int32), high(int32)]:
      coef[i] = v
      doAssert not fastIdctOk(coef),
        "out-of-range coefficient accepted: " & $v & " at " & $i

proc checkDc(dc: int32) =
  ## The flat fill and the full transform of a lone DC value against `idctWide`, in a
  ## destination that ends with the block; the bytes between the rows stay 0.
  const
    Base = 3
    Stride = 12
    Size = Base + 7 * Stride + 8
  var coef: array[64, int32]
  var expected: array[Size, byte]
  coef[0] = dc
  idctWide(coef, expected, Base, Stride)
  for dcOnly in [true, false]:
    var dst: array[Size, byte]
    coef[0] = dc
    idct(coef, dst, Base, Stride, dcOnly)
    doAssert dst == expected, "DC samples differ for " & $dc & " with dcOnly=" & $dcOnly
    doAssert coef == default(typeof(coef)), "DC coefficient not cleared: " & $dc

proc checkDestination() =
  ## A block that does not fit changes nothing, whichever transform it would take.
  for (base, stride, what) in [
    (-1, 8, "negative base"),
    (56, -8, "negative stride"),
    (64, 0, "first row does not fit"),
    (1, 9, "last row does not fit"),
    (high(int), 8, "maximal base"),
    (0, high(int), "maximal stride"),
  ]:
    for (dc, dcOnly) in [(8'i32, true), (8'i32, false), (FastIdctLimit + 1, false)]:
      var dst: array[96, byte]
      var coef: array[64, int32]
      coef[0] = dc
      # The view leaves room on both sides, where a stray write is seen.
      idct(coef, dst.toOpenArray(1, 71), base, stride, dcOnly)
      let at = what & " with DC " & $dc & ", dcOnly=" & $dcOnly
      doAssert dst == default(typeof(dst)), "destination changed: " & at
      doAssert coef[0] == dc, "coefficient cleared: " & at

proc main*() =
  const M = FastIdctLimit
  checkFastLimit()
  checkDestination()
  for dc in -1200'i32 .. 1200'i32:
    checkDc(dc)
  checkDc(-65536)
  checkDc(65536)
  var tested = 0
  # every product of a row sign pattern and a column sign pattern, at the limit
  for rowSigns in 0 ..< 256:
    for colSigns in 0 ..< 256:
      var c: array[64, int32]
      for y in 0 ..< 8:
        for x in 0 ..< 8:
          let neg = ((rowSigns shr y) xor (colSigns shr x)) and 1
          c[y * 8 + x] =
            if neg == 1:
              -M
            else:
              M
      checkBlock(c, "signs " & $rowSigns & " " & $colSigns)
      inc tested
  # random mixes of 0 and +-limit, and of values up to the limit
  var s = 12345'u64
  proc rnd(n: int): int =
    s = s * 6364136223846793005'u64 + 1442695040888963407'u64
    int((s shr 33) mod uint64(n))

  for t in 0 ..< 20000:
    var c: array[64, int32]
    for i in 0 ..< 64:
      c[i] =
        case t mod 3
        of 0:
          [0'i32, M, -M][rnd 3]
        of 1:
          int32(rnd(2 * int(M) + 1)) - M
        else:
          (if rnd(4) == 0: [M, -M][rnd 2] else: 0'i32)
    checkBlock(c, "random " & $t)
    inc tested
  # The dispatcher uses the 64-bit code outside the fast limit.
  for v in [M + 1, -M - 1, 65536'i32, -65536'i32]:
    var w: array[64, int32]
    for i in 0 ..< 64:
      w[i] =
        if i mod 2 == 0:
          v
        else:
          -v
    var a = w
    var b = w
    var da = newSeq[byte](64)
    var db = newSeq[byte](64)
    idct(a, da, 0, 8, false)
    idctWide(b, db, 0, 8)
    doAssert da == db, "above the limit: " & $v
  echo "tjpegidct: ok (", tested, " blocks)"

when isMainModule:
  main()
