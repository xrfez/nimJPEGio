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

## Decode bytes you already have

`decodeJpeg` takes a `seq[byte]`, an array, a view or a string, from a socket, a
database or another file format. It takes the contents of a file, not its path, and
never raises. This example makes the bytes
in memory and reads them back.

```nim
import nimJPEGio

let pixels = [255'u8, 0, 0,  0, 255, 0,  0, 0, 255,  255, 255, 255]
var jpeg: seq[byte]
let status = encodeJpeg(pixels, 2, 2, jpeg, JpegEncodeOptions())
if not status.ok: quit describe(status)

let picture = decodeJpeg(jpeg)
if not picture.ok: quit describe(picture.status)
echo picture.width, " x ", picture.height, ", ", picture.channels, " channels"
# 2 x 2, 3 channels
```

## Decode a thumbnail and encode it in memory

`picture.ok` is false for a cut or damaged file, although `pixels` may hold part
of the picture. See [common mistakes](../limits.md#common-mistakes). The default
limits admit large photos. For files from strangers, set the lower
[limits for uploads](../limits.md#limits-for-uploads).

```nim
import nimJPEGio

let opts = JpegOptions(scale: jscEighth)  # RGB unless `output` says otherwise
let picture = decodeJpeg(readFile("picture.jpg"), opts)
if not picture.ok: quit describe(picture.status)
# For a sound 7 by 5 picture this prints: 1 x 1: no problem
echo picture.width, " x ", picture.height, ": ", describe(picture.status)

var jpeg: seq[byte]
let status = encodeJpeg(picture, jpeg, JpegEncodeOptions(quality: 85))
if not status.ok: quit describe(status)
echo jpeg.len > 0  # true
```

For CMYK or YCCK input, request `output: joCmyk` to keep the four ink channels.
`picture.inverted` says whether each sample is 255 minus ink. Set
`JpegOptions.inverted` to `jiYes` for inverted samples or `jiNo` for ink
amounts. The default `jiAuto` follows the Adobe marker, which is reported in
`picture.info.inverted`. The picture-writing calls use the picture's ink
convention, and `JpegEncodeOptions.inverted` controls storage in the new JPEG.
The picture-writing calls accept `joStored` for single-component pictures.
For colour input, decode as `joRgb` or `joCmyk` before writing.

To decode into a buffer you own, call `peekJpeg`, size the buffer with
`outputSize` and pass it to `decodeJpeg`, with the same options each time.

## Write JPEG with density and an ICC profile

This example sets JFIF density and adds an ICC profile before encoding.
Use a profile that describes the colour space of your pixels.

```nim
import nimJPEGio

let picture = readJpeg("picture.jpg")
if not picture.ok: quit describe(picture.status)
let profile = readFile("profile.icc")
var opts = JpegEncodeOptions(quality: 85, progressive: true,
  density: JpegDensity(x: 300, y: 300, unit: juInch))
let added = addIccProfile(opts.segments, profile.toOpenArrayByte(0, profile.high))
if added != jsOk: quit describe(added)
let status = writeJpeg("with-profile.jpg", picture, opts)
echo describe(status)  # no problem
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
if not picture.ok: quit describe(picture.status)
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

status = writeJpeg("upright.jpg", turned, opts)
if status != jsOk: quit describe(status)
# A 24 by 16 picture with orientation 6 and JFIF density of 300 x 240 dots per
# inch prints the following line.
# 16 x 24 at 240.0 x 300.0: no problem
echo turned.width, " x ", turned.height, " at ", opts.density.x, " x ",
  opts.density.y, ": ", describe(status)
```

## Write tiles that share their tables

A tiled format such as TIFF can store the tables once and leave them out of
each tile. This example writes the tables and one tile, then reads them back.

```nim
import nimJPEGio

let picture = readJpeg("picture.jpg")
if not picture.ok: quit describe(picture.status)

var opts = JpegEncodeOptions(quality: 85, sharedTables: true)
var tableBytes: seq[byte]
var status = writeJpegTables(opts, tableBytes)
if status != jsOk: quit describe(status)

var encoder: JpegEncoder  # reuse it for the next tile
var tile: seq[byte]
status = encodeJpeg(encoder, picture.pixels, picture.width, picture.height, tile, opts)
if status != jsOk: quit describe(status)

var tables: JpegTables
status = readJpegTables(tableBytes, tables)
if status != jsOk: quit describe(status)
var pixels = newSeq[byte](picture.pixels.len)
var decoder: JpegDecoder
let decoded = decodeJpeg(decoder, tile, tables, pixels)
echo describe(decoded.status)  # no problem
```

- Keep one [`JpegEncoder`](../api.md#jpegencoder) for each thread.
- Call `writeJpegTables` once, with the options you give the tiles. The tables
  depend only on quality, whether the model is YCbCr or YCCK, and the Huffman
  choice. A different quality gives wrong colours that no status reports.
- Tiles have no JFIF or Adobe marker and no quantisation tables. For CMYK
  tiles, see [common mistakes](../limits.md#common-mistakes).
- With `huffman: jhStandard`, baseline tiles share the Huffman tables too.
  Optimised baseline tables and progressive scan tables stay in each tile.
- Leave `density` at its default and `segments` empty.
