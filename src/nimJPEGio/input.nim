## Splits interleaved pixels into disjoint component rows. Each row repeats its
## last sample up to `padded`. Invalid dimensions or short buffers leave all rows intact.

import ./encodeoptions

{.push raises: [].}

func fits(w, padded, pixels, capacity: int): bool =
  w > 0 and w <= padded and w <= pixels and padded <= capacity

func opaque(src: openArray[byte], w: int): bool =
  # rgbRow checks w <= src.len div 4 before either RGBA kernel runs.
  when not defined(jpegChecked):
    {.push boundChecks: off, overflowChecks: off.}
  var alphas = 255'u8
  for x in 0 ..< w:
    alphas = alphas and src[4 * x + 3]
  result = alphas == 255
  when not defined(jpegChecked):
    {.pop.}

proc splitBlended(
    src: openArray[byte],
    a, b, c: var openArray[byte],
    w: int,
    background: array[3, byte],
    premultiplied: static bool,
) =
  template div255(value: uint16): uint16 =
    # The numerator is at most 255 * 255, so both sums fit in 16 bits.
    let biased = value + 128
    (biased + (biased shr 8)) shr 8

  # rgbRow also checks each destination can hold at least w samples.
  when not defined(jpegChecked):
    {.push boundChecks: off, overflowChecks: off.}
  for x in 0 ..< w:
    let
      at = 4 * x
      alpha = uint16(src[at + 3])
      uncovered = 255'u16 - alpha
      # A fully transparent pixel takes the background even with nonzero colour.
      weight =
        when premultiplied:
          uint16(alpha != 0)
        else:
          alpha
    template channel(i: static int): byte =
      let
        colour = uint16(src[at + i]) * weight
        behind = uint16(background[i]) * uncovered
      when premultiplied:
        byte(min(255'u16, colour + div255(behind)))
      else:
        byte(div255(colour + behind))

    a[x] = channel(0)
    b[x] = channel(1)
    c[x] = channel(2)
  when not defined(jpegChecked):
    {.pop.}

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

proc rgbToYcc(a, b, c: var openArray[byte], w: int) =
  ## Turns the first `w` samples of the rows R, G, B into Y, Cb, Cr in place.
  ##
  ## The weights and the rounding are libjpeg's, in 16-bit fixed point:
  ##   Y  = 0.5   + ( 19595 R + 38470 G +  7471 B) / 65536
  ##   Cb = 128.5 + (-11059 R - 21709 G + 32768 B) / 65536, ties down
  ##   Cr = 128.5 + ( 32768 R - 27439 G -  5329 B) / 65536, ties down
  ## 38470 and 32768 are too large for a signed 16-bit factor. The Y weights sum to
  ## 65536 and the chroma weights to 0, so each sum is also one of two differences
  ## with the smaller weights: 38470 G = 65536 G - 19595 G - 7471 G, and so on.
  ## The sums are equal, not close, and SSE2 has the products as packed instructions.
  template high16(sum: int32): int16 =
    int16(sum shr 16)

  # The callers' `fits` holds w to the length of every row. A difference is at most
  # 255 in size and the two weights at most 32768 together, so a sum stays below
  # 2^23, its high half within -128..127 and each result within 0..255.
  when not defined(jpegChecked):
    {.push boundChecks: off, overflowChecks: off, rangeChecks: off.}
  for x in 0 ..< w:
    let
      green = int16(b[x])
      redGreen = int16(a[x]) - green
      blueGreen = int16(c[x]) - green
      blueRed = int16(c[x]) - int16(a[x])
      luma = 19595 * int32(redGreen) + 7471 * int32(blueGreen)
      blueness = 11059 * int32(blueRed) + 21709 * int32(blueGreen)
      redness = 27439 * int32(redGreen) - 5329 * int32(blueRed)
    a[x] = byte(green + high16(luma + 32768))
    b[x] = byte(128 + high16(blueness + 32767))
    c[x] = byte(128 + high16(redness + 32767))
  when not defined(jpegChecked):
    {.pop.}

proc splitRgb(
    src: openArray[byte], a, b, c: var openArray[byte], w: int, stride: static int
) =
  for x in 0 ..< w:
    a[x] = src[stride * x]
    b[x] = src[stride * x + 1]
    c[x] = src[stride * x + 2]

proc rgbRow*(
    src: openArray[byte],
    a, b, c: var openArray[byte],
    w, padded: int,
    alpha, ycc: bool,
    bgr = false,
    blend = jaDiscard,
    background: array[3, byte] = [255'u8, 255, 255],
) =
  ## Splits `w` pixels into Y, Cb, Cr when `ycc`, otherwise R, G, B.
  ## Reads blue first when `bgr`. With alpha present and `blend` enabled,
  ## composites over the RGB background before conversion and edge extension.
  let stride = if alpha: 4 else: 3
  if fits(w, padded, src.len div stride, min(a.len, min(b.len, c.len))):
    template split(step: static int) =
      if bgr:
        splitRgb(src, c, b, a, w, step)
      else:
        splitRgb(src, a, b, c, w, step)

    if alpha:
      if blend != jaDiscard and not opaque(src, w):
        template composite(premultiplied: static bool) =
          if bgr:
            splitBlended(
              src,
              c,
              b,
              a,
              w,
              [background[2], background[1], background[0]],
              premultiplied,
            )
          else:
            splitBlended(src, a, b, c, w, background, premultiplied)

        if blend == jaPremultiplied:
          composite(true)
        else:
          composite(false)
      else:
        split(4)
    else:
      split(3)
    if ycc:
      rgbToYcc(a, b, c, w)
    extend(a, w, padded)
    extend(b, w, padded)
    extend(c, w, padded)

proc splitCmyk(
    src: openArray[byte],
    a, b, c, k: var openArray[byte],
    w, padded: int,
    invert, ycc: bool,
) =
  let capacity = min(min(a.len, b.len), min(c.len, k.len))
  if fits(w, padded, src.len div 4, capacity):
    let
      keyMask = if invert: 255'u8 else: 0'u8
      # R, G, B are 255 - C, M, Y. With `invert` as well the two cancel out.
      inkMask = if invert != ycc: 255'u8 else: 0'u8
    for x in 0 ..< w:
      a[x] = src[4 * x] xor inkMask
      b[x] = src[4 * x + 1] xor inkMask
      c[x] = src[4 * x + 2] xor inkMask
      k[x] = src[4 * x + 3] xor keyMask
    if ycc:
      rgbToYcc(a, b, c, w)
    extend(a, w, padded)
    extend(b, w, padded)
    extend(c, w, padded)
    extend(k, w, padded)

proc cmykRow*(
    src: openArray[byte], c, m, y, k: var openArray[byte], w, padded: int, invert: bool
) =
  ## Splits `w` CMYK pixels, replacing each sample v with 255 - v when `invert`.
  splitCmyk(src, c, m, y, k, w, padded, invert, false)

proc ycckRow*(
    src: openArray[byte],
    y, cb, cr, k: var openArray[byte],
    w, padded: int,
    invert: bool,
) =
  ## Applies the CMYK storage polarity, then converts the complement of CMY to YCbCr.
  ## Keeps K in that polarity and extends the right edge of all four rows.
  splitCmyk(src, y, cb, cr, k, w, padded, invert, true)

when not defined(jpegChecked):
  {.pop.}
