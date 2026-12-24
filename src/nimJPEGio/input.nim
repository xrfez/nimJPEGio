## Splits interleaved pixels into disjoint component rows. Each row repeats its
## last sample up to `padded`. Invalid dimensions or short buffers leave all rows intact.

{.push raises: [].}

func fits(w, padded, pixels, capacity: int): bool =
  w > 0 and w <= padded and w <= pixels and padded <= capacity

# Callers divide the input length by the stride before comparing, so even
# the last byte index fits in int. Each output holds padded >= w > 0 bytes.
when not defined(jpegChecked):
  {.push boundChecks: off, overflowChecks: off.}

proc extend(row: var openArray[byte], w, padded: int) =
  let edge = row[w - 1]
  for x in w ..< padded:
    row[x] = edge

proc greyRow*(src: openArray[byte], grey: var openArray[byte], w, padded: int) =
  ## Copies `w` grey samples and extends the right edge.
  if fits(w, padded, src.len, grey.len):
    for x in 0 ..< w:
      grey[x] = src[x]
    extend(grey, w, padded)

proc splitRgb(
    src: openArray[byte],
    a, b, c: var openArray[byte],
    w: int,
    stride: static int,
    ycc: bool,
) =
  if ycc:
    # The JFIF equations use libjpeg's weights and rounding in 16-bit fixed
    # point. Changing either can change the output bytes. The Y weights sum
    # to 65536. Each chroma difference is at most 255 * 32768 in magnitude.
    # Rounding chroma ties down keeps the largest biased sum at 2^24 - 1.
    const Offset = (128'i32 shl 16) + 32767
    for x in 0 ..< w:
      let r = int32(src[stride * x])
      let g = int32(src[stride * x + 1])
      let blue = int32(src[stride * x + 2])
      a[x] = byte((19595 * r + 38470 * g + 7471 * blue + 32768) shr 16)
      b[x] = byte((Offset - 11059 * r - 21709 * g + 32768 * blue) shr 16)
      c[x] = byte((Offset + 32768 * r - 27439 * g - 5329 * blue) shr 16)
  else:
    for x in 0 ..< w:
      a[x] = src[stride * x]
      b[x] = src[stride * x + 1]
      c[x] = src[stride * x + 2]

proc rgbRow*(
    src: openArray[byte], a, b, c: var openArray[byte], w, padded: int, rgba, ycc: bool
) =
  ## Splits `w` RGB or RGBA pixels into Y, Cb, Cr when `ycc`, otherwise R, G, B.
  ## Ignores alpha and extends each right edge after conversion.
  let stride = if rgba: 4 else: 3
  if fits(w, padded, src.len div stride, min(a.len, min(b.len, c.len))):
    if rgba:
      splitRgb(src, a, b, c, w, 4, ycc)
    else:
      splitRgb(src, a, b, c, w, 3, ycc)
    extend(a, w, padded)
    extend(b, w, padded)
    extend(c, w, padded)

proc cmykRow*(
    src: openArray[byte], c, m, y, k: var openArray[byte], w, padded: int, invert: bool
) =
  ## Splits `w` CMYK pixels, replacing each sample v with 255 - v when `invert`.
  let capacity = min(min(c.len, m.len), min(y.len, k.len))
  if fits(w, padded, src.len div 4, capacity):
    let mask = if invert: 255'u8 else: 0'u8
    for x in 0 ..< w:
      c[x] = src[4 * x] xor mask
      m[x] = src[4 * x + 1] xor mask
      y[x] = src[4 * x + 2] xor mask
      k[x] = src[4 * x + 3] xor mask
    extend(c, w, padded)
    extend(m, w, padded)
    extend(y, w, padded)
    extend(k, w, padded)

when not defined(jpegChecked):
  {.pop.}
