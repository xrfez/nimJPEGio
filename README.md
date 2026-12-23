# nimJPEGio

Reads JPEG images in plain Nim, using only the standard library. It decodes ordinary JPEG
(baseline and progressive; grey, colour and CMYK) into a buffer you own. It does not read
JPEG 2000, and it does not write JPEG.

```nim
import nimJPEGio

let file = readFile("picture.jpg")
let header = peekJpeg(file.toOpenArrayByte(0, file.high))
if not header.ok:
  quit describe(header.status)

var pixels = newSeq[byte](outputSize(header.info, joRgb))
let decoded = decodeJpeg(
  file.toOpenArrayByte(0, file.high), pixels, JpegOptions(output: joRgb)
)
if decoded.written == 0:
  quit describe(decoded.status)
# For a sound 7 by 5 picture this prints: 7 x 5: no problem
echo header.info.width, " x ", header.info.height, ": ", describe(decoded.status)
```

A damaged or cut stream can still give a picture: `written` is then not 0, `status` says
what went wrong and `mcus` counts the blocks (MCUs) decoded without a fault.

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

## Limits you can set

In `JpegOptions`:

| field        | default | limit                                                  |
|--------------|---------|--------------------------------------------------------|
| `maxWidth`   | 65535   | widest frame accepted                                  |
| `maxHeight`  | 65535   | highest frame accepted                                 |
| `maxSamples` | 2^26    | `width * height * channels`, of the frame and output   |
| `maxScans`   | 500     | scans of a progressive stream                          |

Besides your output buffer, a decode holds one plane per component, together at most
twice `maxSamples` bytes plus 4 MiB. A progressive decode also holds two bytes for every
byte of those planes. Lower `maxSamples` for input you do not trust.

## Build

    nim test           # the test suite
    nim docs           # the API documentation
    nim test --flags:-d:jpegChecked   # the tests with the decoder's kernels checked

There are no dependencies.
