## `colour` converts rows between colour models. It has no decoder imports.

{.push raises: [].}

func div255(x: int): int {.inline.} =
  let t = x + 128
  (t + (t shr 8)) shr 8

# With Cb and Cr less 128, `yccToRgb` is the JFIF equations in 16-bit fixed point, rounded
# as libjpeg's tables are (the green terms added before the shift):
#   R = Y + (91881 Cr + 32768) shr 16
#   G = Y + (-22554 Cb - 46802 Cr + 32768) shr 16
#   B = Y + (116130 Cb + 32768) shr 16
# Three of the constants do not fit a signed 16-bit factor. Each is a multiple of 65536 and
# a rest that does fit:
#   91881 = 65536 + 26345,  -46802 = -65536 + 18734,  116130 = 2 * 65536 - 14942
# A multiple of 65536 has no bits below the shift, so it leaves as whole samples (Cr, -Cr
# and 2 Cb) and neither the floor nor the rounding of the rest changes: the split is exact.
# So the compiler can use 16-bit lanes, multiplying 16 by 16 bits.
#
# The ranges, for every Y in 0..255 and every Cb and Cr in -128..127:
#   the sums before the shift are within 32768 +- 128 * (22554 + 18734), below 2^23
#   the shifted rests are within -51..51 (R), -80..80 (G) and -29..29 (B)
#   adding the extremes of the terms, R is within -179..433, G within -207..463 and B
#   within -285..538, and so is every partial sum
# So the products fit in 32 bits and all else in 16. The limit to 0..255 makes the
# conversion to a byte exact, and there `xor 255` is 255 minus the sample.
# `-d:jpegChecked` builds the loop with the checks on.

template sat8(v: int16): int16 =
  ## `v` limited to 0..255 (min and max, which the vectoriser turns into packed ones).
  min(max(v, 0'i16), 255'i16)

proc yccToRgb*(r0, r1, r2: var openArray[byte], w: int, invert: bool) =
  ## YCbCr rows to RGB in place (`invert`: to 255 - RGB, the CMY of YCCK). A row shorter
  ## than `w` leaves all three as they are.
  if w > r0.len or w > r1.len or w > r2.len:
    return
  let flip = if invert: 255'i16 else: 0'i16
  when not defined(jpegChecked):
    {.push boundChecks: off, overflowChecks: off, rangeChecks: off.}
  for x in 0 ..< w:
    let y = int16(r0[x])
    let cb = int16(r1[x]) - 128
    let cr = int16(r2[x]) - 128
    let r = y + cr + int16((26345 * int32(cr) + 32768) shr 16)
    let g = y - cr + int16((-22554 * int32(cb) + 18734 * int32(cr) + 32768) shr 16)
    let b = y + 2 * cb + int16((-14942 * int32(cb) + 32768) shr 16)
    r0[x] = byte(sat8(r) xor flip)
    r1[x] = byte(sat8(g) xor flip)
    r2[x] = byte(sat8(b) xor flip)
  when not defined(jpegChecked):
    {.pop.}

proc cmykToRgb*(r0, r1, r2, r3: var openArray[byte], w: int, inverted: bool) =
  ## CMYK rows to RGB in place: `R = (1 - C)(1 - K)`, approximate. `inverted`:
  ## the samples are already 255 minus the ink.
  if w > r0.len or w > r1.len or w > r2.len or w > r3.len:
    return
  let flip = if inverted: 0 else: 255
  when not defined(jpegChecked):
    {.push boundChecks: off.}
  for x in 0 ..< w:
    let k = abs(flip - int(r3[x]))
    r0[x] = byte(div255(abs(flip - int(r0[x])) * k))
    r1[x] = byte(div255(abs(flip - int(r1[x])) * k))
    r2[x] = byte(div255(abs(flip - int(r2[x])) * k))
  when not defined(jpegChecked):
    {.pop.}
