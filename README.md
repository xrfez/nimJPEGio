# nimJPEGio

Reads and writes JPEG images in plain Nim using only the standard library.
It decodes baseline and progressive JPEG into a buffer you own and writes
baseline JPEG from grey, RGB or RGBA pixels. JPEG 2000 is unsupported.

```nim
import nimJPEGio

let file = readFile("picture.jpg")
let opts = JpegOptions(output: joRgb)
let header = peekJpeg(file.toOpenArrayByte(0, file.high), opts)
if not header.ok:
  quit describe(header.status)

var pixels = newSeq[byte](outputSize(header.info, opts))
let decoded = decodeJpeg(file.toOpenArrayByte(0, file.high), pixels, opts)
if decoded.written == 0:
  quit describe(decoded.status)
# For a sound 7 by 5 picture this prints: 7 x 5: no problem
echo header.info.width, " x ", header.info.height, ": ", describe(decoded.status)
```

A damaged or cut stream can still give a picture: `written` is then not 0, `status` says
what went wrong and `mcus` counts the blocks (MCUs) decoded without a fault.

## Reading marker segments

Use `jpegSegments(data)` to inspect the headers through the first scan (marker `0xDA`).
Each `JpegSegment` gives the marker code, its kind, and byte ranges in your original data.
Use `data.toOpenArray(s.body.a, s.body.b)` to view the payload after its identifier.
If the iterator yields nothing or ends on a marker other than `0xDA`, the headers ended early.

## Reading an ICC profile

`readIccProfile` joins the chunks of an embedded profile and appends them to a `seq` you
own. It gives `jsAbsent` when there is no profile and `jsBadMetadata` when its chunks do
not fit together.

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

```nim
import nimJPEGio

let file = readFile("picture.jpg")
let opts = JpegOptions(output: joRgb, scale: jscEighth)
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
```

`JpegInfo` keeps reporting the source dimensions.

## Writing

`encodeJpeg` appends a baseline JFIF image to a byte sequence using optimised Huffman
tables by default. Select `jhStandard` for the Annex K tables.
It stores grey or YCbCr and discards alpha. A refusal leaves the sequence intact.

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

An exhaustive `case` on `JpegStatus` must also handle `jsBadSize` (invalid dimensions or
row stride), `jsAbsent` and `jsBadMetadata`. The decoder never returns these.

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
