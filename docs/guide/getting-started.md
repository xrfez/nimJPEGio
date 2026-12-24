# Reading and writing JPEGs

Use [the README](../../README.md) to install the library and read a JPEG file.
The examples below use `picture.jpg`, `profile.icc` and `camera.jpg` as input.
Check each operation's status before using its output.

## Read an embedded ICC profile

For each file, use a fresh sequence to collect the profile bytes.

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

## Decode a thumbnail and write it

Use the same options when you peek, size the buffer and decode. Check
`decoded.status` if you need a complete picture. See
[common mistakes](../limits.md#common-mistakes) for partial results.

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
if decoded.status != jsOk:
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

## Write JPEG with density and an ICC profile

This example sets JFIF density and adds an ICC profile before encoding.
Use a profile that describes the colour space of your pixels.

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

## Copy metadata and turn the picture upright

This example keeps the source metadata while turning the pixels for display.
For orientations 5–8, swap the JFIF density axes. Set the EXIF orientation to 1
after turning the picture.

EXIF keeps the source density, dimensions and thumbnail. A copied XMP
`tiff:Orientation` keeps its value. A viewer that uses it may turn the
picture again. The example reads RGB pixels. For a grey or CMYK source, omit
`jkIcc` from the `kinds` argument of `copySegments` to skip the source profile.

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
