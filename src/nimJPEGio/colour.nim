## `colour` converts rows between colour models. It has no decoder imports.

{.push raises: [].}

func div255(x: int): int {.inline.} =
  let t = x + 128
  (t + (t shr 8)) shr 8

template sat8(v: int32): int32 =
  ## `v` limited to 0..255 (min and max, which the vectoriser turns into packed ones).
  min(max(v, 0'i32), 255'i32)

proc yccToRgb*(r0, r1, r2: var openArray[byte], w: int, invert: bool) =
  ## YCbCr rows to RGB in place (`invert`: to 255 - RGB, the CMY of YCCK).
  ## The arithmetic is the JFIF equations in 16-bit fixed point on 32-bit values
  ## (the products are below 2^24, so nothing overflows), written as one loop over
  ## the row for the compiler's vectoriser. The rounding is that of libjpeg's tables
  ## (`(k * c + 32768) shr 16`, the green terms added before the shift).
  if w > r0.len or w > r1.len or w > r2.len:
    return
  when not defined(jpegChecked):
    {.push boundChecks: off, overflowChecks: off.}
  if invert:
    for x in 0 ..< w:
      let y = int32(r0[x])
      let cb = int32(r1[x]) - 128
      let cr = int32(r2[x]) - 128
      r0[x] = byte(255 - sat8(y + ((91881'i32 * cr + 32768) shr 16)))
      r1[x] = byte(255 - sat8(y + ((-22554'i32 * cb + 32768 - 46802'i32 * cr) shr 16)))
      r2[x] = byte(255 - sat8(y + ((116130'i32 * cb + 32768) shr 16)))
  else:
    for x in 0 ..< w:
      let y = int32(r0[x])
      let cb = int32(r1[x]) - 128
      let cr = int32(r2[x]) - 128
      r0[x] = byte(sat8(y + ((91881'i32 * cr + 32768) shr 16)))
      r1[x] = byte(sat8(y + ((-22554'i32 * cb + 32768 - 46802'i32 * cr) shr 16)))
      r2[x] = byte(sat8(y + ((116130'i32 * cb + 32768) shr 16)))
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
