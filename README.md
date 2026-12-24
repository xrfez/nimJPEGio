# nimJPEGio

Reads and writes JPEG images in plain Nim using only the standard library.
It decodes baseline and progressive JPEG into a buffer you own and writes
both formats from grey, RGB, RGBA or CMYK pixels. JPEG 2000 is unsupported.

## Install

Nim 2.4.2 or later. No dependencies.

```
nimble install https://github.com/xrfez/nimJPEGio
```

For a package that uses it, the line for its nimble file:

```
requires "https://github.com/xrfez/nimJPEGio"
```

```nim
import nimJPEGio

let picture = readJpeg("picture.jpg")
if picture.status != jsOk:
  quit describe(picture.status)
# For a sound 7 by 5 picture this prints: 7 x 5: no problem
echo picture.width, " x ", picture.height, ": ", describe(picture.status)
```

`readJpeg` defaults to RGB and raises `IOError` on a file access failure. A damaged
or cut JPEG can still return pixels alongside its status. Call `upright(picture)`
to apply any EXIF orientation. The input byte limit is `maxBytes` (256 MiB by
default). A file exceeding it or a negative limit returns `jsTooLarge`.

Use `decodeJpeg` to read from memory into your own buffer. Its `written` field
reports the picture bytes produced and `mcus` counts the blocks (MCUs) decoded
without a fault.

## Density and orientation

`peekJpeg` and `decodeJpeg` report the density from JFIF and EXIF separately in
`info.density` and `info.exifDensity`. `pixelsPerInch(info)` prefers JFIF when both
axes have a value and the unit is inches or centimetres. It falls back to EXIF,
converts pixels per centimetre to pixels per inch and returns zero density when
neither source qualifies.

`info.orientation` is the EXIF value 1–8, or zero if unavailable. Decoding writes
the pixels in stored order. Use `orientPixels` with a separate output buffer or
`upright` with a `JpegPicture` to turn the pixels for display. Orientations 0 and 1
preserve pixel order. Orientations 5–8 swap width and height. Density stays on
the stored axes, so exchange its x and y values when displaying a turned image
in orientations 5–8. The last complete JFIF header and the first EXIF segment
before the first scan count. `info.exif` distinguishes absent, read and damaged
EXIF. Damage inside metadata leaves the decoded pixels and JPEG status unaffected.
`info.icc` and `info.xmp` indicate segment presence before the first scan.

## Reading marker segments

Use `jpegSegments(data)` to inspect the headers through the first scan (marker `0xDA`).
Each `JpegSegment` gives the marker code, its kind, and byte ranges in your original data.
Use `data.toOpenArray(s.body.a, s.body.b)` to view the payload after its identifier.
If the iterator yields nothing or ends on a marker other than `0xDA`, the headers ended early.

## Reading an ICC profile

`readIccProfile` joins the chunks of an embedded profile and appends them to a `seq` you
own. A scan header or end-of-image marker closes the headers. Closed headers without
a profile give `jsAbsent`. Missing, inconsistent or repeated chunks give
`jsBadMetadata`, including repeats after a complete set. A framing error matters
while the profile is absent or incomplete. The byte limit is checked after validation.

```nim
import nimJPEGio

let file = readFile("picture.jpg")
var profile: seq[byte]
let status = readIccProfile(file.toOpenArrayByte(0, file.high), profile)
if status == jsOk:
  echo profile.len, " bytes of ICC profile"
else:
  # For a picture without a profile: the stream does not hold what was asked for
  echo describe(status)
```

## Decoding small

`JpegOptions.scale` defaults to `jscFull`. Use `jscHalf`, `jscQuarter` or `jscEighth` to
reduce both output axes, rounding up. Pass the same options to `peekJpeg`, `outputSize`
and `decodeJpeg`, so that the limits are checked for the reduced picture.
`JpegInfo` keeps reporting the source dimensions.

## Writing

`encodeJpeg` appends a JPEG to a byte sequence. A refusal leaves the
sequence unchanged. It accepts grey, RGB, RGBA or CMYK rows and discards alpha.
RGB and RGBA default to YCbCr. Use `colour: jcRgb` to keep RGB samples. The
defaults are baseline, quality 75, 4:2:0 for YCbCr, and optimised Huffman tables.
Set `progressive: true` for libjpeg's default progressive scan script.
Each progressive scan that uses Huffman coding builds its tables from the
picture, ignoring the `huffman` option for the image.

Stored RGB and CMYK use full-size components and carry an Adobe marker with
transform 0 in complete streams. Supply CMYK as ink amounts, with zero meaning
no ink. The default `jiAuto` stores 255 minus ink with Adobe and plain ink
amounts in abbreviated streams. Use `jiYes` or `jiNo` to choose either storage
convention explicitly.

With CMYK input, plain CMYK is the default. Choose `colour: jcYcck` to write
CMYK with subsampled colour for smaller files that print programs can read.
Y and K stay full size. Complete YCCK streams carry Adobe transform 2.
The markers cannot signal `jiNo` in a complete stream or `jiYes` with
`sharedTables`. For grey or RGB conversion, pass the same value in the
reader's `JpegOptions.inverted`. With `sharedTables` there is no Adobe
marker, so also tell the reader the model by setting `JpegOptions.colour`
to `jcYcck`.

This example reads a reduced picture and writes it as a thumbnail. With RGB
pixels already in memory, only the last five lines are needed.

Construct options to get their defaults. A routine that sets individual fields
of its returned encode options must start with `result = JpegEncodeOptions()`.
Without that initialization, any field it leaves unset has its zero value.

```nim
import nimJPEGio

let file = readFile("picture.jpg")
var opts = JpegOptions()
opts.output = joRgb
opts.scale = jscEighth
let header = peekJpeg(file.toOpenArrayByte(0, file.high), opts)
if not header.ok:
  quit describe(header.status)

var pixels = newSeq[byte](outputSize(header.info, opts))
let decoded = decodeJpeg(file.toOpenArrayByte(0, file.high), pixels, opts)
if decoded.written == 0:
  quit describe(decoded.status)
let width = outputWidth(header.info, opts.scale)
let height = outputHeight(header.info, opts.scale)
# For a sound 7 by 5 picture this prints: 1 x 1: no problem
echo width, " x ", height, ": ", describe(decoded.status)

var jpeg: seq[byte]
let status = encodeJpeg(pixels, width, height, jpeg,
  JpegEncodeOptions(quality: 85))
if status != jsOk: quit describe(status)
writeFile("thumbnail.jpg", jpeg)
```

Set `density` for grey or YCbCr images. JFIF stores both axes rounded to whole
numbers from 1 to 65,535. Use `juInch`, `juCm` or `juNone` for a unitless ratio.
Build APP and comment segments directly in `opts.segments` with `addSegment`,
`addExif`, `addXmp`, `addIccProfile` and `addComment`. They appear in call order
after the encoder's JFIF or Adobe marker and before the quantisation tables.
The encoder returns `jsBadMetadata` for an invalid density, malformed segments,
or supplied JFIF or Adobe segments. Stored RGB, CMYK and YCCK require the default
JFIF density setting. Use EXIF to store density for those models.

```nim
import nimJPEGio

let picture = readJpeg("picture.jpg")
if picture.status != jsOk: quit describe(picture.status)
let profile = readFile("profile.icc")
var opts = JpegEncodeOptions(quality: 85, progressive: true,
  density: JpegDensity(x: 300, y: 300, unit: juInch))
let added = addIccProfile(opts.segments, profile.toOpenArrayByte(0, profile.high))
if added != jsOk: quit describe(added)
var jpeg: seq[byte]
let status = encodeJpeg(picture.pixels, picture.width, picture.height, jpeg, opts)
echo describe(status)  # no problem
if status == jsOk: writeFile("with-profile.jpg", jpeg)
```

To keep a picture's metadata when you write it again, copy it with
`copySegments`. It takes the EXIF, XMP, ICC profile and comment segments as they
are. This example turns a picture upright, encodes it at quality 60 and sets the
copied EXIF orientation to 1. It uses JFIF density when both values are at least
1 and the unit is known. It swaps the density axes for orientations 5–8. EXIF
keeps the densities, pixel size and thumbnail of the unturned picture. A copied
XMP `tiff:Orientation` keeps its value, so a viewer that uses it may turn the
picture again.

The encoder takes RGB pixels and stores YCbCr. For a grey or CMYK source, omit
`jkIcc` from the `kinds` argument of `copySegments` to skip its source profile.

```nim
import nimJPEGio

let picture = readJpeg("camera.jpg")
if picture.status != jsOk: quit describe(picture.status)
let turned = upright(picture)

var opts = JpegEncodeOptions(quality: 60)
var density = picture.info.density
if picture.info.orientation >= 5: swap(density.x, density.y)
if density.x >= 1 and density.y >= 1 and density.unit != juUnknown:
  opts.density = density

let file = readFile("camera.jpg")
var status = copySegments(file.toOpenArrayByte(0, file.high), opts.segments)
if status != jsOk: quit describe(status)
status = setOrientation(opts.segments, 1)  # the pixels are upright now
if status != jsOk: quit describe(status)

var jpeg: seq[byte]
status = encodeJpeg(turned.pixels, turned.width, turned.height, jpeg, opts)
if status != jsOk: quit describe(status)
writeFile("upright.jpg", jpeg)
# A 24 by 16 picture with orientation 6 and JFIF density of 300 x 240 dots per
# inch prints the following line.
# 16 x 24 at 240.0 x 300.0: no problem
echo turned.width, " x ", turned.height, " at ", opts.density.x, " x ",
  opts.density.y, ": ", describe(status)
```

For tiles, reuse a `JpegEncoder` per thread. It keeps about two bytes per stored
sample of the largest picture so far (chroma at its reduced size). After growing
for a larger picture it can hold up to twice that, and the old store too while
it grows; a fresh `JpegEncoder()` holds no spare. With `sharedTables: true`,
call `writeJpegTables` once with the same options. The tables depend only on
quality, whether the model uses chroma tables (YCbCr or YCCK), and the Huffman choice.
A different quality gives wrong colours that no status reports. Tiles omit JFIF, Adobe and
quantisation tables. Baseline tiles share standard Huffman tables when requested.
Optimised baseline tables and the progressive scan tables stay in each tile.
With `sharedTables`, both writer calls require the default density and empty
`segments`. `writeJpegTables` applies the same metadata rules as `encodeJpeg`
and writes only tables.

## What it reads

- Sequential Huffman JPEG, 8-bit: baseline (SOF0) and extended (SOF1).
- Progressive Huffman JPEG (SOF2), 8-bit.
- 1, 3 or 4 components with sampling factors 1 to 4. Ratios that are not whole numbers
  decode by replication and were not compared with another decoder.
- Grey, YCbCr, RGB, CMYK and YCCK, written as stored, grey, RGB, RGBA or CMYK. Conversion
  from CMYK to grey or RGB is approximate and uses no colour profile.
- Shared tables read separately with `readJpegTables`.

## What it refuses

Arithmetic coding, lossless and hierarchical JPEG, sample precision other than 8 bits, a
frame height defined by a DNL marker, and component counts other than 1, 3 or 4. Each has
its own `JpegStatus`. A progressive scan script that the standard forbids is refused too,
keeping the picture of the earlier scans.

An exhaustive `case` on `JpegStatus` must also handle `jsBadSize` (invalid
dimensions, stride, channel count or orientation), `jsAbsent` and
`jsBadMetadata`. The decoder never returns these.

## Limits you can set

In `JpegOptions`:

| Field | Default | Limit |
|-------|---------|-------|
| `maxWidth` | 65535 | Source width |
| `maxHeight` | 65535 | Source height |
| `maxSamples` | 2^26 | Scaled area times source components, and scaled area times output channels |
| `maxSourceBlocks` | 2^22 | Padded source blocks at a reduced scale |
| `maxScans` | 500 | Progressive scans |

At full size, the component planes together may use up to twice `maxSamples` bytes
plus 4 MiB. Reduced decodes allocate planes at the selected scale with whole-MCU
padding. Progressive decodes need 128 bytes per padded source block at every scale.
At reduced scales that store may use up to four times `maxSamples` bytes plus 8 MiB.

At reduced scales, `maxSamples` bounds the scaled picture. Entropy work follows
the source block and scan counts. A progressive scan can visit up to
`maxSourceBlocks` blocks regardless of output size.
For untrusted input, lower `maxSourceBlocks` and `maxScans` as well as `maxSamples`.

## Build

    nim test           # the test suite
    nim docs           # the API documentation
    nim test --flags:-d:jpegChecked   # the tests with the decoder's kernels checked

There are no dependencies.

For x86-64-v3 targets, a program that uses nimJPEGio can pass
`--passC:-march=x86-64-v3` to its own Nim build.

Without Nim on your machine: [contrib/devcontainer](contrib/devcontainer/README.md) is a small container that has
what is needed, for your editor or for Docker alone.
