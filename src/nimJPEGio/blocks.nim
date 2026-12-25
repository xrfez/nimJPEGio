## `blocks` reads sequential and progressive coefficients from the entropy stream.
## Imports `bitreader`, `tables`, and `types`.

import ./[bitreader, tables, types]

{.push raises: [].}

template limitedTo(v, bound: int64): int64 =
  ## `v` limited to +-`bound`. System's `clamp` does the same, but stays a call here.
  min(max(v, -bound), bound)

# `readCoefBlock` runs without the compiler's overflow and bounds checks. It asks
# for a refill when fewer than 32 bits remain, so 32 bits are held before each
# symbol, enough for the 17 of a bad code too; every index is tested (`k <= 63`); a
# predictor stays below 2^42 and its dequantised value below 2^58. `-d:jpegChecked`
# builds it with the checks on.
when not defined(jpegChecked):
  {.push overflowChecks: off, boundChecks: off.}

proc readCoefBlock*(
    r: var BitReader,
    data: openArray[byte],
    dcT, acT: Huff,
    q: array[64, uint16],
    pred: var int64,
    coef: var array[64, int32],
): int =
  ## Decodes one block's coefficients, dequantised, into `coef` (natural order).
  ## Returns the zigzag index of the last coefficient set (0: the DC only).
  ##
  ## Invalid data leaves its fault in `r` and gives the block libjpeg makes of it: a bad
  ## code counts as symbol 0, and a run past the block ends at coefficient 63. A DC
  ## symbol over 15, which libjpeg refuses with its table, counts as 0 as well.
  var t = decodeHuff(r, dcT, data)
  if t < 0:
    t = skipBadCode(r)
  elif t > 15:
    noteFault(r)
    t = 0
  if r.cnt < 32:
    refill(r, data)
  pred += int64(receiveExtend(r, t))
  const Lim = 1'i64 shl 16
  coef[0] = int32(limitedTo(pred * int64(q[0]), Lim))
  result = 0
  var k = 1
  while k < 64:
    if r.cnt < 32:
      refill(r, data)
    let fa = int(
      acT.fastAc[int((r.bits shr (r.cnt - FastBits)) and ((1'u64 shl FastBits) - 1))]
    )
    if fa != 0 and k + ((fa shr 4) and 15) <= 63:
      # the code and its value bits are in the lookahead; same coefficient as below
      k += (fa shr 4) and 15
      r.cnt -= fa and 15
      coef[int(Zigzag[k])] = int32(limitedTo(int64(fa shr 8) * int64(q[k]), Lim))
      result = k
      inc k
    else:
      var rs = decodeHuff(r, acT, data)
      if rs < 0:
        rs = skipBadCode(r)
      let s = rs and 15
      let run = rs shr 4
      if s == 0:
        if run == 15:
          k += 16
        else:
          k = 64
      else:
        k += run
        if k > 63:
          noteFault(r)
          k = 63
        if r.cnt < 16:
          refill(r, data)
        let v = receiveExtend(r, s)
        coef[int(Zigzag[k])] = int32(limitedTo(int64(v) * int64(q[k]), Lim))
        result = k
        inc k

when not defined(jpegChecked):
  {.pop.}

# ------------------------------------------------------------------ progressive blocks

# The progressive block decoders run without the compiler's checks, like `readCoefBlock`.
# Their caller has tested `base >= 0` and `base + 64 <= store.len`, every index is
# `base + k` with `k` in `ss..se` (`ss <= se <= 63`, tested in the scan header) or
# `base`, the shifts are by `al <= 13` of 64-bit values below 2^42 (a sum of at most
# 8195^2 differences below 2^15: the blocks of one component, padding included), and
# the bit reader holds at least 32 bits before a symbol and 16 after it, enough for the
# symbol's value bits (15), an end-of-band run's bits (14) or one correction bit.
when not defined(jpegChecked):
  {.push overflowChecks: off, boundChecks: off.}

func sat16(v: int64): int16 {.inline.} =
  ## A coefficient limited to +-32767 (hostile data cannot wrap it).
  int16(limitedTo(v, 32767))

proc decodeDcFirst*(
    r: var BitReader,
    data: openArray[byte],
    dcT: Huff,
    al: int,
    pred: var int64,
    store: var openArray[int16],
    base: int,
): bool =
  ## The first scan of a DC coefficient: the difference, shifted left by `al`.
  let t = decodeHuff(r, dcT, data)
  if t < 0 or t > 15:
    return false
  if r.cnt < 32:
    refill(r, data)
  pred += int64(receiveExtend(r, t))
  store[base] = sat16(pred shl al)
  result = true

proc decodeDcRefine*(
    r: var BitReader,
    data: openArray[byte],
    al: int,
    store: var openArray[int16],
    base: int,
) =
  ## A DC refinement scan: one more bit of the coefficient.
  if getBit(r, data) != 0:
    store[base] = sat16(int64(store[base]) or (1'i64 shl al))

proc decodeAcFirst*(
    r: var BitReader,
    data: openArray[byte],
    acT: Huff,
    ss, se, al: int,
    eobrun: var int,
    store: var openArray[int16],
    base: int,
): bool =
  ## The first scan of the band `ss..se` for one block (T.81 G.1.2.2): run/size
  ## symbols, a zero run (0xF0) or an end of band run, of which `eobrun` counts
  ## the blocks still to be skipped.
  result = true
  if eobrun > 0:
    dec eobrun
  else:
    var k = ss
    while k <= se and result:
      let rs = decodeHuff(r, acT, data)
      if rs < 0:
        result = false
      else:
        let s = rs and 15
        let run = rs shr 4
        if s != 0:
          k += run
          if k > se:
            result = false
          else:
            if r.cnt < 16:
              refill(r, data)
            let v = receiveExtend(r, s)
            store[base + k] = sat16(int64(v) shl al)
            inc k
        elif run == 15:
          k += 16
        else:
          if r.cnt < 16:
            refill(r, data)
          eobrun = (1 shl run) + getBits(r, run) - 1
          k = se + 1

proc refineCoef(
    r: var BitReader, data: openArray[byte], store: var openArray[int16], pos, p1: int
) {.inline.} =
  ## The correction bit of a coefficient that is already nonzero.
  if getBit(r, data) != 0:
    let v = int(store[pos])
    if (v and p1) == 0:
      store[pos] = sat16(
        int64(
          if v >= 0:
            v + p1
          else:
            v - p1
        )
      )

proc decodeAcRefine*(
    r: var BitReader,
    data: openArray[byte],
    acT: Huff,
    ss, se, al: int,
    eobrun: var int,
    store: var openArray[int16],
    base: int,
): bool =
  ## A refinement scan of the band `ss..se` for one block (T.81 G.1.2.3). Each
  ## symbol says how many zero coefficients to pass (the nonzero ones in between
  ## take a correction bit each) before a coefficient that becomes +-1 at this
  ## bit; the end of band run gives every remaining nonzero coefficient its bit.
  result = true
  let p1 = 1 shl al
  var k = ss
  if eobrun == 0:
    var inBand = true
    while k <= se and inBand and result:
      let rs = decodeHuff(r, acT, data)
      if rs < 0:
        result = false
      else:
        var run = rs shr 4
        let s = rs and 15
        var newVal = 0
        if s != 0:
          if s != 1:
            result = false
          else:
            newVal =
              if getBit(r, data) != 0:
                p1
              else:
                -p1
        elif run != 15:
          if r.cnt < 16:
            refill(r, data)
          eobrun = (1 shl run) + getBits(r, run)
          inBand = false
        if result and inBand:
          var found = false
          while k <= se and not found:
            let pos = base + k
            if store[pos] != 0:
              refineCoef(r, data, store, pos, p1)
              inc k
            elif run == 0:
              found = true
            else:
              dec run
              inc k
          if s != 0:
            if found:
              store[base + k] = int16(newVal)
            else:
              result = false
          inc k
  if result and eobrun > 0:
    while k <= se:
      let pos = base + k
      if store[pos] != 0:
        refineCoef(r, data, store, pos, p1)
      inc k
    dec eobrun

when not defined(jpegChecked):
  {.pop.}
