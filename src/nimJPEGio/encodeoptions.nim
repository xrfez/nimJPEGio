## Defines the input layout and options for encoding JPEG pictures.

import ./types

type
  JpegLayout* = enum ## Interleaved 8-bit samples, row after row.
    jlGrey ## one grey sample
    jlRgb ## red, green, blue
    jlRgba
      ## Discards alpha and ignores the background unless `alpha` enables compositing.
      ## Samples are red, green, blue, alpha.
    jlCmyk ## cyan, magenta, yellow, black ink amounts (0: no ink)
    jlBgr ## blue, green, red
    jlBgra
      ## Discards alpha and ignores the background unless `alpha` enables compositing.
      ## Samples are blue, green, red, alpha.

  JpegAlpha* = enum ## How to composite RGBA or BGRA input before encoding.
    jaDiscard ## Ignore the alpha sample.
    jaStraight
      ## The colour is stored as if the pixel were opaque, as in PNG:
      ## half-transparent red is 255, 0, 0, 128.
      ## Weight each colour by alpha before adding the uncovered background.
    jaPremultiplied
      ## The colour is already multiplied by its alpha, as in Pixie:
      ## half-transparent red is 128, 0, 0, 128.
      ## Add the uncovered background to the weighted colour, capped at 255.

  JpegSubsampling* = enum ## Chroma sampling of a written picture.
    jss420 ## half width and half height
    jss422 ## half width and full height
    jss444 ## full width and height

  JpegHuffman* = enum ## Choice of Huffman tables for baseline encoding.
    jhOptimised ## tables built from the picture's symbol counts
    jhStandard ## the standard tables from T.81 Annex K

  JpegEncodeOptions* {.requiresInit.} = object
    ## Encode settings. Start with `JpegEncodeOptions()` for RGB input at quality 75.
    layout*: JpegLayout = jlRgb ## the input sample layout
    stride*: int = 0
      ## bytes from one row to the next. 0: tightly packed, and the pixels must be
      ## exactly the picture. Otherwise a longer buffer is allowed
    quality*: int = 75
      ## libjpeg quality. Values below 0 count as 1 and values above 100 as 100.
      ## 0 is what options that were never set have (an element of a new array,
      ## say): every call that takes the options returns `jsBadQuality` for it.
    colour*: JpegColour = jcDefault
      ## With `jcDefault`, stores grey for `jlGrey`, YCbCr for RGB(A) and BGR(A),
      ## and CMYK for `jlCmyk`.
      ## `jcRgb` keeps RGB samples. Explicit `jcYcck` writes CMYK with subsampled
      ## colour for smaller files that print programs can read. For YCCK with
      ## `sharedTables`, set the reader's `JpegOptions.colour` to `jcYcck`.
      ## An incompatible model returns `jsBadColour`.
    subsampling*: JpegSubsampling = jss420
      ## Sampling of Cb and Cr in YCbCr or YCCK. Y and K stay full size.
      ## Grey, stored RGB and plain CMYK ignore this option.
    huffman*: JpegHuffman = jhOptimised
      ## Huffman table choice for baseline images and tables streams. Ignored
      ## when encoding a progressive image or supplying caller tables.
    progressive*: bool = false
      ## Write libjpeg's default progressive scans. Without caller tables,
      ## each coded scan defines its own Huffman tables, regardless of `huffman`.
      ## Annex K tables lack the symbols for end-of-band runs.
    restartInterval*: int = 0
      ## MCUs between restart markers, clamped to 0..65535 (0: none)
    sharedTables*: bool = false
      ## Omit APP markers, quantisation tables and any standard Huffman tables.
      ## Picture-specific Huffman tables stay in the image.
    inverted*: JpegInverted = jiAuto
      ## CMYK and YCCK storage. `jiYes` uses 255 minus ink, `jiNo` uses ink
      ## amounts, and `jiAuto` inverts only when writing the Adobe marker.
      ## With `jiNo` in a complete stream or `jiYes` with `sharedTables`, pass the
      ## same value in the reader's `JpegOptions.inverted` to interpret the inks.
      ## The markers cannot signal those choices. Grey, RGB(A) and BGR(A) input ignore it.
    density*: JpegDensity = JpegDensity(x: 1, y: 1, unit: juNone)
      ## JFIF density, rounded to whole numbers. Both sides must be finite and
      ## round to 1..65535, and the unit must be known. Stored RGB, CMYK, YCCK
      ## and `sharedTables` require the default (unitless 1 by 1).
      ## Store the density of RGB, CMYK and YCCK pictures in EXIF (`addExif`).
    segments*: seq[byte] = @[]
      ## Complete APPn and COM segments in file order. Build directly in
      ## `opts.segments` with `addSegment`, `addExif`, `addXmp`, `addIccProfile`
      ## or `addComment`, or copy them with `copySegments`. Malformed segments,
      ## JFIF and Adobe are refused.
      ## ICC segments here take precedence over `picture.profile` on picture writes.
      ## `sharedTables` requires an empty sequence.
    bottomUp*: bool = false
      ## The first row in the buffer is the bottom row of the picture, as in most
      ## Windows bitmaps. Works with every layout and `stride`. The calls that
      ## take a `JpegPicture` ignore it, as its rows run from the top down
    alpha*: JpegAlpha = jaDiscard
      ## Composite RGBA or BGRA over `background`, rounding to the nearest sample.
      ## Other layouts ignore this option.
    background*: array[3, byte] = [255'u8, 255, 255]
      ## Ignored unless `alpha` enables compositing. Red, green, blue for either layout.

func qualityStatus*(opts: JpegEncodeOptions): JpegStatus {.raises: [].} =
  ## `jsBadQuality` for options that were never set. Every writer asks this before
  ## its other checks.
  if opts.quality == 0: jsBadQuality else: jsOk
