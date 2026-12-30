# JPEGs inside a PDF

## Read an image stream

An image's `/DCTDecode` filter takes JPEG bytes. Apply any preceding filters
first, then pass the JPEG bytes to `decodeJpeg` with `uploadLimits` or limits
of your own. Compare the dictionary's `/Width`, `/Height` and colour-space
component count with `peekJpeg`. Decode in the stored orientation and let
the PDF place the image. Leave EXIF orientation unapplied.

### Colour transform and ink

ISO 32000's DCTDecode rules give the JPEG's Adobe APP14 transform precedence
over `/ColorTransform` in `/DecodeParms`. Set `JpegOptions.colour` explicitly
because, for three components, the library's default gives JFIF precedence over
APP14. For APP14 transform 0, use `jcRgb` or `jcCmyk`. For other APP14
transforms, use `jcYCbCr` or `jcYcck`. Without APP14, use the table for the PDF
value.

| Components | `/ColorTransform 0` | `/ColorTransform 1` | PDF default |
| --- | --- | --- | --- |
| 3 | `jcRgb` | `jcYCbCr` | 1 |
| 4 | `jcCmyk` | `jcYcck` | 0 |

With `output: joCmyk`, the decoder gives the stored CMYK samples, converting
YCCK to CMYK when needed. With default decode options, `picture.inverted`
reports the marker's ink convention. A standalone JPEG reader uses that flag
to tell whether a byte is ink or 255 minus ink. A PDF reader applies the
image's `/Decode` to the returned samples regardless of that flag. For
inverted CMYK, `/Decode [1 0 1 0 1 0 1 0]` reverses all four channels once.
Apply a CMYK `/Decode` only to `joCmyk` samples. Grey and RGB outputs from a
CMYK JPEG already interpret the ink using `JpegOptions.inverted`, which follows
the Adobe marker by default.

This program uses three extracted 2 × 1 streams, `grey.jpg`, `rgb.jpg` and
`cmyk.jpg`. It writes interleaved 8-bit samples. The grey and RGB dictionaries
use the default `/Decode`. The CMYK dictionary has the inverted array above.

```nim
import nimJPEGio

type PdfSpace = enum
  pdfGrey = 1
  pdfRgb = 3
  pdfCmyk = 4

proc samples(data: string, width, height: int, space: PdfSpace,
    colourTransform: int, reverseDecode = false): seq[byte] =
  let header = peekJpeg(data, uploadLimits)
  if not header.ok: quit describe(header)
  let info = header.info
  if (info.width, info.height, info.components) != (width, height, ord(space)):
    quit "PDF image dictionary disagrees with JPEG dimensions or component count"

  let transform =
    if info.adobe: info.adobeTransform != 0
    else: colourTransform == 1
  var opts = uploadLimits
  case space
  of pdfGrey:
    opts.output = joGrey
  of pdfRgb:
    opts.output = joRgb
    opts.colour = if transform: jcYCbCr else: jcRgb
  of pdfCmyk:
    opts.output = joCmyk
    opts.colour = if transform: jcYcck else: jcCmyk
  let picture = decodeJpeg(data, opts)
  if not picture.ok: quit describe(picture)

  result = picture.pixels
  if reverseDecode:
    for sample in result.mitems:
      sample = 255 - sample

writeFile("grey.raw", samples(readFile("grey.jpg"), 2, 1, pdfGrey, 0))
writeFile("rgb.raw", samples(readFile("rgb.jpg"), 2, 1, pdfRgb, 1))
# The stream's APP14 transform 0 wins over /ColorTransform 1.
writeFile("cmyk.raw", samples(readFile("cmyk.jpg"), 2, 1, pdfCmyk, 1, reverseDecode = true))
```

### Damaged streams

A `jsDamaged` or `jsTruncated` decode can leave a full-size pixel buffer with
missing or guessed areas. The status gives the first fault. When decoding
into your own buffer, `JpegResult.mcus` counts good MCUs out of `mcusTotal`,
even when scattered. A viewer can show partial pixels for a damaged preview.
For faithful rendering, require `jsOk` as the example does.
See [partial pictures](../limits.md#partial-pictures).

For TIFF images with a separate tables stream, see [Share tables across tiles](shared-tables.md).
`/JPXDecode` is JPEG 2000. Use a JPEG 2000 library for those streams.

## Write an image stream

Use `encodeJpeg` with `jlGrey`, `jlRgb` or `jlCmyk` pixels and check its
status. Put the JPEG bytes in the image stream with `/Filter /DCTDecode`.
Set `/Width` and `/Height` to the encoded dimensions, `/BitsPerComponent` to 8
and `/ColorSpace` to the PDF space that describes the samples, such as
`/DeviceGray`, `/DeviceRGB` or `/DeviceCMYK`.

For inverted CMYK, which the encoder writes by default in a complete CMYK
stream, set `/Decode [1 0 1 0 1 0 1 0]`. For non-inverted DeviceCMYK, such
as CMYK encoded with `inverted: jiNo`, omit `/Decode` or use `[0 1 0 1 0 1 0 1]`.

An existing four-component JPEG can be embedded unchanged, but the file cannot
prove how its ink is stored. Decide `/Decode` in this order. If the stream
comes from another PDF, keep that image's own `/Decode`. If this library wrote
it with `inverted: jiNo`, omit `/Decode`, although the Adobe marker is present.
Otherwise follow the convention: use the inverted array if
`peekJpeg(data).info.inverted` is true, and omit `/Decode` if it is false.

`stripMetadata` keeps a complete ICC profile and the EXIF turn. To drop the
profile too, use `replaceMetadata` with empty `segments`. The PDF supplies `/ColorSpace`.
