# Read a JPEG file or bytes in memory

Use `readJpeg` for a path and `decodeJpeg` for the bytes you already have. Both
return a `JpegPicture` with RGB pixels by default and keep the stored orientation.

## Read a file

This example reads a file you do not trust, with a limit on its bytes and
`uploadLimits` on the decode. For a sound 7 by 5 JPEG it prints `7 x 5: no problem`. For a file that was
cut or damaged and still gives pixels, it prints a line that begins `Partial picture`
and ends with what went wrong.

```nim
import nimJPEGio

let picture = readJpeg("picture.jpg", uploadLimits, maxBytes = 16 * 1024 * 1024)
case picture.status
of jsOk:
  echo picture.width, " x ", picture.height, ": ", describe(picture)
of jsDamaged, jsTruncated:
  if picture.pixels.len == 0: quit describe(picture)
  echo "Partial picture, ", picture.width, " x ", picture.height, ": ", describe(picture)
else:
  quit describe(picture)
```

These limits fit grey and three-component pictures of up to 26,666,666 pixels read as RGB.
A larger picture gives `jsTooLarge`, and so does a file over `maxBytes`. A CMYK or YCCK file
has four samples a pixel and reaches the limit at 20,000,000 pixels. Choose values that fit
your memory and the number of decodes running at once: see
[limits for uploads](../limits.md#limits-for-uploads).

A partial picture has its full size. Parts of it can be missing, which are black unless
you set `fill`, and parts can be wrong. Label it as partial if you show it. See
[partial pictures](../limits.md#partial-pictures).

`readJpeg` raises `IOError` when the file cannot be opened or read. Faults in the JPEG
come back as [statuses](../limits.md#what-a-status-means).
When the input is recognized as another format, `describe(picture)` names it. The
detected format is in `picture.info.format`, including on a refusal. For a peek,
a buffer decode or a row read, use `describe(result)` and `result.info.format`.

## Facts of a photo without decoding it

Use `peekJpegFile` to read a photo's stored dimensions, EXIF orientation and
resolution from a path. For file bytes already in memory, use `peekJpeg`.

```nim
import std/[os, strutils]
import nimJPEGio

for kind, path in walkDir("."):
  if kind in {pcFile, pcLinkToFile} and path.splitFile.ext.toLowerAscii in [".jpg", ".jpeg"]:
    try:
      let header = peekJpegFile(path)
      if header.ok:
        let
          info = header.info
          ppi = pixelsPerInch(info)
        echo path, " ", info.width, " x ", info.height, ", orientation ", info.orientation
        if ppi.x > 0:
          echo "  ", ppi.x, " x ", ppi.y, " pixels per inch"
      else:
        echo path, " ", describe(header)
    except IOError as e:
      echo e.msg
```

`peekJpegFile` starts with up to 64 KiB and doubles the prefix as needed to
settle the result. `maxBytes` caps the bytes read for the header. If the header
needs more, the status is `jsTooLarge`. File access errors raise `IOError`.
`pixelsPerInch` uses JFIF density when available and falls back to EXIF.

## Decode bytes in memory

`decodeJpeg` takes a `seq[byte]`, an array, a view or a string. A string is the contents
of a JPEG, not its path: `decodeJpeg("picture.jpg")` compiles and gives `jsNotJpeg`.
Here `readFile` stands in for bytes from a socket or a database. For a sound 7 by 5
JPEG the example prints `7 x 5`.

```nim
import nimJPEGio

let bytes = readFile("picture.jpg")
let picture = decodeJpeg(bytes)
if not picture.ok: quit describe(picture)
echo picture.width, " x ", picture.height
```

`decodeJpeg` takes the same options as `readJpeg`, but no `maxBytes`. For bytes you do
not trust, pass the limits above and cap the length while you receive them.

When the pixels of a picture do not fit in memory, or you want them in parts,
[read it a few rows at a time](large-pictures.md).

## Read into a BGR or BGRA buffer

Set `output: joBgr` for blue, green, red byte order or `output: joBgra` for
blue, green, red, alpha. Both give tightly packed rows unless you set a
[stride](#read-into-a-surface). BGRA gives decoded pixels alpha 255 and uses `fillAlpha` for filled pixels, just like RGBA.

This example sizes a BGRA buffer, decodes into it, turns the
pixels upright and writes them back as JPEG.

```nim
import nimJPEGio

let data = readFile("picture.jpg")
let opts = JpegOptions(output: joBgra)
let header = peekJpeg(data, opts)
if not header.ok: quit describe(header)

var bgra = newSeq[byte](outputSize(header.info, opts))
let decoded = decodeJpeg(data.toOpenArrayByte(0, data.high), bgra, opts)
if not decoded.ok: quit describe(decoded)

var width = outputWidth(header.info, opts.scale)
var height = outputHeight(header.info, opts.scale)
var turned = newSeq[byte](bgra.len)
var status = orientPixels(bgra, width, height, 4, header.info.orientation, turned)
if not status.ok: quit describe(status)
if header.info.orientation >= 5: swap(width, height)
status = writeJpeg("copy.jpg", turned, width, height, JpegEncodeOptions(layout: jlBgra))
if not status.ok: quit describe(status)
```

## Read into a surface

A window surface or a bitmap has rows at a distance of its own, and some have the bottom
row first. Set `stride` to the bytes from one row to the next, and `bottomUp: true` when
the first row in memory is the bottom row of the picture. The decode writes the pixels
of each row and leaves the bytes between the rows as they are, in a partial picture too.
Such rows are not tightly packed from the top, so `orientPixels` cannot turn them: read
without `stride` or `bottomUp` for that.

This example decodes into a 24-bit bitmap, whose rows are padded to four bytes and
start at the bottom. For a 7 by 5 JPEG it prints `120 bytes, 24 a row`.

```nim
import nimJPEGio

let data = readFile("picture.jpg")
var opts = JpegOptions(output: joBgr, bottomUp: true)
let header = peekJpeg(data, opts)
if not header.ok: quit describe(header)

opts.stride = (outputWidth(header.info, opts.scale) * 3 + 3) div 4 * 4
let height = outputHeight(header.info, opts.scale)
var bitmap = newSeq[byte](opts.stride * height)
let decoded = decodeJpeg(data.toOpenArrayByte(0, data.high), bitmap, opts)
if not decoded.ok: quit describe(decoded)
echo bitmap.len, " bytes, ", opts.stride, " a row"
```

For memory you hold by its address, pass a view: `toOpenArray` of a
`ptr UncheckedArray[byte]`. The last row needs no padding behind it, so
`outputSize(info, opts)` can be a little less than stride times height. A shorter buffer
gives `jsBufferSize` and a stride below the bytes of a row `jsBadSize`, both with nothing
written. `written` counts the bytes of the picture without the padding. `readJpeg` and
the `decodeJpeg` that returns a `JpegPicture` ignore both options.
