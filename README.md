# nimJPEGio

Use pure Nim to read and write JPEG (JPG), decode and encode baseline and progressive images, make thumbnails, and work with CMYK, EXIF and ICC profiles.

[MIT](LICENSE). [Nim 2.4.2+](nimJPEGio.nimble), no C library or package dependencies. [CI tests Linux, Windows and macOS](.github/workflows/ci.yml).
For files from strangers, use [decode limits](docs/limits.md#limits-for-uploads) and check the returned status. The decoder has [fuzz tests](tests/tfuzzjpeg.nim) and runs under [AddressSanitizer in CI](.github/workflows/ci.yml).

## Install

```sh
nimble install https://github.com/xrfez/nimJPEGio
```

## Read and write

```nim
import nimJPEGio

let picture = readJpeg("picture.jpg")
if not picture.ok: quit describe(picture.status)
let turned = upright(picture)

let status = writeJpeg("upright.jpg", turned, JpegEncodeOptions(quality: 85))
if not status.ok: quit describe(status)
echo "Wrote upright.jpg"
```

- Checks image dimensions and sample count against caller limits before allocating the pixel buffer. [Hostile input tests](tests/tjpegreadhostile.nim)
- Recovers partial pixels from cut streams and can resume at restart markers or later scans after damage. [Partial pictures](docs/limits.md#partial-pictures)
- Reads 8-bit grey, colour, CMYK and YCCK, plus sequential webcam and AVI frames with omitted standard Huffman tables. [Supported JPEGs](docs/limits.md#what-it-reads)
- Decodes at 1/2, 1/4 or 1/8 size without full-size pixel planes. Progressive input still needs its source coefficient store. [Scale tests](tests/tjpegscale.nim)
- Writes baseline and progressive JPEG. Tests compare the output length and fingerprint against 900 libjpeg-turbo files made at the same settings. [Reference cases](tests/data/enc)
- Reads, writes and copies EXIF, ICC and XMP. JFIF density and EXIF orientation can be set on write. [Metadata tests](tests/tjpegmetawrite.nim)
- Reads and writes shared tables for JPEG tiles or streams in TIFF and PDF. [Tables API](docs/api.md#writejpegtables)

## Compare JPEG support

| JPEG feature, December 2026 | nimJPEGio | pixie | image (nimbase) | immaginim |
| --- | --- | --- | --- | --- |
| Progressive decode | Yes | Yes | Yes | Yes |
| CMYK and YCCK decode | Yes | — | Yes | Yes |
| JPEG encode | Baseline and progressive | — | Baseline | Baseline |
| Thumbnails without a full-size inverse transform | 1/2, 1/4, 1/8 | — | — | — |
| EXIF orientation | Apply on request | Applied during decode | — | Reads the tag |
| ICC and XMP | Read and write | — | — | — |
| Caller-set decode limits | Yes | — | — | Fixed size checks |

Pixie also draws graphics and reads and writes other image formats. See [Pixie](https://github.com/treeform/pixie).

For JPEG 2000, JPEG XL, JPEG-LS, lossless or arithmetic JPEG, and ICC colour conversion, see [format limits](docs/limits.md#what-it-does-not-do).

## Documentation and tests

Start at the [documentation index](docs/index.md) for examples you can copy and run.

From a checkout, run `nim test` for the suite, `nim docs` for HTML API documentation, or
`nim test --flags:-d:jpegChecked` to keep compiler bounds and overflow checks in the codec kernels.

Use the [devcontainer](contrib/devcontainer/README.md) for a checkout with Nim and build tools in Docker.
