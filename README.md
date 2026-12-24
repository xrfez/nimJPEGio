# nimJPEGio

Reads and writes JPEG images in plain Nim using only the standard library.
It decodes baseline and progressive JPEG from a file or from memory and writes
both formats from grey, RGB, RGBA or CMYK pixels. JPEG 2000 is unsupported.

It also reads sequential webcam and AVI JPEG frames that omit the standard
Huffman tables.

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

let picture = readJpeg("picture.jpg", JpegOptions(scale: jscHalf))
if not picture.ok: quit describe(picture.status)
let status = writeJpeg("small.jpg", upright(picture), JpegEncodeOptions(quality: 85))
# For a sound picture this prints: no problem
echo describe(status)
```

For `joCmyk` output, `picture.inverted` records the ink convention used by
`encodeJpeg` and `writeJpeg` when you pass them the picture.

Start at the [documentation index](docs/index.md).
See [limits and statuses](docs/limits.md) for supported formats, limits and errors.
A program that takes uploads should set [lower limits](docs/limits.md#limits-for-uploads).

## Build

    nim test           # the test suite
    nim docs           # the API documentation
    nim test --flags:-d:jpegChecked   # the tests with encoder and decoder kernels checked

There are no dependencies.

Use `-d:jpegChecked` to keep compiler bounds and overflow checks in the codec
kernels, including the encoder's entropy byte stores.

For x86-64-v3 targets, a program that uses nimJPEGio can pass
`--passC:-march=x86-64-v3` to its own Nim build.

Without Nim on your machine: [contrib/devcontainer](contrib/devcontainer/README.md) is a small container that has
what is needed, for your editor or for Docker alone.

[Benchmarks](bench/README.md) cover timings and instruction counts for decoding and encoding.
