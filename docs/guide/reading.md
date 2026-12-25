# Read a JPEG file or bytes in memory

Use `readJpeg` for a path and `decodeJpeg` for the bytes you already have. Both
return a `JpegPicture` with RGB pixels by default and keep the stored orientation.

## Read a file

This example reads a file you do not trust, with a limit on its bytes and three on
the decode. For a sound 7 by 5 JPEG it prints `7 x 5: no problem`. For a file that was
cut or damaged and still gives pixels, it prints a line that begins `Partial picture`
and ends with what went wrong.

```nim
import nimJPEGio

let limits = JpegOptions(maxSamples: 60_000_000, maxSourceBlocks: 1_000_000, maxScans: 50)
let picture = readJpeg("picture.jpg", limits, maxBytes = 16 * 1024 * 1024)
case picture.status
of jsOk:
  echo picture.width, " x ", picture.height, ": ", describe(picture.status)
of jsDamaged, jsTruncated:
  if picture.pixels.len == 0: quit describe(picture.status)
  echo "Partial picture, ", picture.width, " x ", picture.height, ": ", describe(picture.status)
else:
  quit describe(picture.status)
```

These limits fit pictures of up to 20 megapixels read as RGB. A larger picture gives
`jsTooLarge`, and so does a file over `maxBytes`. A CMYK file has four samples a
pixel and reaches the limit at 15 megapixels. Choose values that fit your memory and
the number of decodes running at once: see [limits for uploads](../limits.md#limits-for-uploads).

A partial picture has its full size, and the parts the data does not reach are
black unless you set `fill`. A sequential scan goes on after a bad code, so what
follows it is shown as decoded, but it is a guess and does not count in `mcus`.
Label it as partial if you show it. See
[partial pictures](../limits.md#partial-pictures).

`readJpeg` raises `IOError` when the file cannot be opened or read. Faults in the JPEG
come back as [statuses](../limits.md#what-a-status-means).

## Decode bytes in memory

`decodeJpeg` takes a `seq[byte]`, an array, a view or a string. A string is the contents
of a JPEG, not its path: `decodeJpeg("picture.jpg")` compiles and gives `jsNotJpeg`.
Here `readFile` stands in for bytes from a socket or a database. For a sound 7 by 5
JPEG the example prints `7 x 5`.

```nim
import nimJPEGio

let bytes = readFile("picture.jpg")
let picture = decodeJpeg(bytes)
if not picture.ok: quit describe(picture.status)
echo picture.width, " x ", picture.height
```

`decodeJpeg` takes the same options as `readJpeg`, but no `maxBytes`. For bytes you do
not trust, pass the limits above and cap the length while you receive them.

## Read into a BGR or BGRA buffer

Set `output: joBgr` for blue, green, red byte order or `output: joBgra` for
blue, green, red, alpha. Both give tightly packed rows. BGRA gives decoded pixels
alpha 255 and uses `fillAlpha` for filled pixels, just like RGBA.

This example sizes a BGRA buffer, decodes into it and writes it back as JPEG.

```nim
import nimJPEGio

let data = readFile("picture.jpg")
let opts = JpegOptions(output: joBgra)
let header = peekJpeg(data, opts)
if not header.ok: quit describe(header.status)

var bgra = newSeq[byte](outputSize(header.info, opts))
let decoded = decodeJpeg(data.toOpenArrayByte(0, data.high), bgra, opts)
if not decoded.ok: quit describe(decoded.status)

let width = outputWidth(header.info, opts.scale)
let height = outputHeight(header.info, opts.scale)
let status = writeJpeg("copy.jpg", bgra, width, height, JpegEncodeOptions(layout: jlBgra))
if not status.ok: quit describe(status)
```
