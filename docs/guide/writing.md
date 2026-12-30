# Write a JPEG

Use `writeJpeg` for a file and `encodeJpeg` to append to a byte sequence.
Both take a decoded picture or your own pixel rows. Check a decoded picture's
status before writing. Use `upright` if the new file should display in the
source's EXIF orientation. Picture writes carry the source ICC colour profile
if it fits the colours written.
For other metadata or control over the profile, see [read and copy metadata](metadata.md).

Quality defaults to 75. Higher values retain more detail and usually take
more bytes. For YCbCr and YCCK, `jss420` (the default) halves both colour
axes, `jss422` halves just the width, and `jss444` keeps both at full size.
Progressive JPEG displays in passes as it arrives. Writing it counts and
encodes symbols across several scans and usually takes more work. See the
[encoder measurement](../api.md#encodejpeg).

## Write a file

This example writes `progressive.jpg` and prints `no problem`.

```nim
import nimJPEGio

let picture = readJpeg("picture.jpg")
if not picture.ok: quit describe(picture)
let opts = JpegEncodeOptions(quality: 85, subsampling: jss444, progressive: true)
let status = writeJpeg("progressive.jpg", upright(picture), opts)
if not status.ok: quit describe(status)
echo describe(status)
```

## Keep a photo under a number of bytes

```nim
import nimJPEGio

let picture = readJpeg("picture.jpg")
if not picture.ok: quit describe(picture)
let written = writeJpegWithin("out.jpg", upright(picture),
  maxBytes = 10_000_000, minQuality = 40)
if not written.ok: quit describe(written.status)
echo "Wrote ", written.bytes, " bytes at quality ", written.quality
```

`encodeJpegWithin` appends the same JPEG to a byte sequence. Both calls accept
a picture or pixel rows and count the bytes of the new JPEG, including its
metadata. The search starts at the requested quality (75 by default), or
tries the floor alone if it is higher.

With `sharedTables`, both calls omit the picture's ICC profile. Use the returned
quality in `writeJpegTables`.

If the search reaches the floor and the JPEG there exceeds the limit, the
call returns `jsTooLarge` and leaves the output untouched. Shrink the picture
or lower the floor and try again. JPEG sizes can dip as quality rises, so
the search can miss higher qualities that fit.

If the colour profile or the segments alone reach the limit, neither helps.
Leave the profile out (`picture.profile = @[]`, with the picture in a `var`)
or pass fewer segments.

## Encode to memory

`encodeJpeg` appends the JPEG to a `seq[byte]`, to send or to store in another file.
If it refuses the picture, the sequence stays as it was. When writing pixel buffers,
pass a `JpegEncoder` to reuse the workspace. This example gives it pixel
rows of your own, then reads the bytes back.

```nim
import nimJPEGio

let pixels = [255'u8, 0, 0,  0, 255, 0,  0, 0, 255,  255, 255, 255]
var jpeg: seq[byte]
let status = encodeJpeg(pixels, 2, 2, jpeg, JpegEncodeOptions())
if not status.ok: quit describe(status)

let picture = decodeJpeg(jpeg)
if not picture.ok: quit describe(picture)
echo picture.width, " x ", picture.height, ", ", picture.channels, " channels"
# 2 x 2, 3 channels
```

For blue-first rows, set `layout: jlBgr` or `layout: jlBgra`. Use
`stride` in bytes for padded rows, or leave it at zero for
tightly packed rows. See the [BGRA buffer example](reading.md#read-into-a-bgr-or-bgra-buffer).

## Composite transparent pixels

JPEG has no transparency, so see-through pixels need a background colour.
First find out how your pixels store their colour:

- Straight: the colour is stored as if the pixel were opaque. Half-transparent
  red is `255, 0, 0, 128`. PNG files and the pictures this library decodes are
  straight. Set `alpha: jaStraight`.
- Premultiplied: the colour is already multiplied by its alpha. The same red is
  `128, 0, 0, 128`. Pixie's images are premultiplied. Set `alpha: jaPremultiplied`.

The wrong choice gives wrong colours at soft edges, and no status tells you.

This example writes a half-transparent red pixel and a fully transparent one
over dark blue.

```nim
import nimJPEGio

let pixels = [255'u8, 0, 0, 128,  0, 0, 0, 0]
let opts = JpegEncodeOptions(layout: jlRgba, alpha: jaStraight, background: [0, 0, 128])
var jpeg: seq[byte]
let status = encodeJpeg(pixels, 2, 1, jpeg, opts)
if not status.ok: quit describe(status)
```

With `layout` and `stride` left at their defaults, four bytes a pixel give
`jsBufferSize`. An explicit `stride` can hide that mistake: the same buffer then
encodes as `jsOk`, and each fourth byte is read as a colour sample.
The default `alpha: jaDiscard` ignores the alpha byte and `background`.
Compositing works for RGBA and BGRA, as pixel rows or as a decoded picture.
The background defaults to white. Give it in red, green, blue order, also for BGRA.

The encoder blends the stored sample values, rounds to the nearest byte, and
caps premultiplied results at 255. Fully opaque pixels keep their colour. Fully
transparent pixels take the background, including zero-alpha pixels from a
partially decoded RGBA or BGRA picture written with `jaStraight`.

## Write a Windows bitmap

Most Windows bitmaps hold blue-first rows, each padded to a multiple of four bytes,
with the bottom row of the picture first. Set `bottomUp: true` for that order.
A bitmap with a negative height has its top row first: leave `bottomUp` out.
This example writes a bitmap of 2 by 2 pixels, red and green above blue and white.

```nim
import nimJPEGio

const width = 2
const height = 2
let stride = (width * 3 + 3) div 4 * 4  # 8: six bytes of pixels, two of padding
let bitmap = [
  255'u8, 0, 0,  255, 255, 255,  0, 0,  # the bottom row: blue, white
  0, 0, 255,  0, 255, 0,  0, 0,         # the top row: red, green
]
let opts = JpegEncodeOptions(layout: jlBgr, stride: stride, bottomUp: true)
let status = writeJpeg("bitmap.jpg", bitmap, width, height, opts)
if not status.ok: quit describe(status)
```

A bitmap whose fourth byte is unused is `jlBgra` with the default `jaDiscard`,
not `jaStraight`. Many bitmaps write that byte as 0, so compositing would make
the picture vanish. Composite only when the source defines the byte as alpha.

`encodeJpeg` takes the same options. A `JpegPicture` always has its top row first, so
the calls that take one ignore `bottomUp`, `stride` and `layout`.

## Encode a decoded picture

With a decoded picture, `encodeJpeg` takes the size and layout from it. This example
makes a [thumbnail](thumbnails.md) in memory.

```nim
import nimJPEGio

let opts = JpegOptions(scale: jscEighth)  # RGB unless `output` says otherwise
let picture = decodeJpeg(readFile("picture.jpg"), opts)
if not picture.ok: quit describe(picture)
# For a sound 7 by 5 picture this prints: 1 x 1: no problem
echo picture.width, " x ", picture.height, ": ", describe(picture)

var jpeg: seq[byte]
let status = encodeJpeg(upright(picture), jpeg, JpegEncodeOptions(quality: 85))
if not status.ok: quit describe(status)
echo jpeg.len > 0  # true
```

## Grey, CMYK and YCCK

For grey rows, use `layout: jlGrey`. A decoded `joGrey` picture or a
single-component `joStored` picture also writes as grey. For CMYK rows, use
`layout: jlCmyk` and pass ink amounts. Use `colour: jcYcck` to store those inks
as YCCK with subsampled colour. To keep four ink channels when reading CMYK
or YCCK, decode with `output: joCmyk`. For a sample `v`, the ink amount is `255 - v` when
`picture.inverted` is true and `v` otherwise. Passing the picture directly
to the writer handles that input convention for you.

Pixel rows with the wrong length or layout give a status. File errors raise
`IOError`. A failed replacement leaves the old file intact. A failed direct
write to a device, pipe or open descriptor can leave a partial JPEG. See
[what replacing a file keeps](../limits.md#writing-files) and
[statuses and common mistakes](../limits.md#what-a-status-means).
