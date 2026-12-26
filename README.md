# nimJPEGio

Read and write baseline and progressive JPEG (JPG) in pure Nim, with grey, colour and CMYK,
BGR and BGRA buffers, thumbnails, EXIF orientation and ICC profiles.

[MIT](LICENSE). [Nim 2.4.2+](nimJPEGio.nimble), no C library or package dependencies. [CI tests Linux, Windows and macOS](.github/workflows/ci.yml).
For files from strangers there are [limits you set](docs/limits.md#limits-for-uploads), a status to check, [fuzz tests](tests/tfuzzjpeg.nim) and a CI run under [AddressSanitizer](.github/workflows/ci.yml).

## Install

```sh
nimble install https://github.com/xrfez/nimJPEGio
```

For a package, add this line to its `.nimble` file:

```nim fragment
requires "https://github.com/xrfez/nimJPEGio"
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

The new file has the pixels but not the metadata, such as the colour profile: [copy it](docs/guide/metadata.md) if you need it.
Writing to a read-only file raises `IOError` when the process lacks write permission.
`writeJpeg` sends output to the open file when given a path such as `/dev/stdout`.
See [writing files](docs/limits.md#writing-files).

- Safe on files from strangers: the size limits you set are checked before memory is taken for the pixels, and bad JPEG data gives a status, not an exception. [Hostile input tests](tests/tjpegreadhostile.nim)
- The same files as libjpeg-turbo at the same settings, baseline and progressive. Tests compare 900 of them by length and checksum. [Reference cases](tests/data/enc)
- What can still be decoded of a cut or damaged file, with a status that says the picture is not whole. [Partial pictures](docs/limits.md#partial-pictures)
- Thumbnails at 1/2, 1/4 or 1/8 size without making the full-size picture. A progressive file still needs memory for its full size (128 bytes per 8x8 block). [Thumbnail guide](docs/guide/thumbnails.md)
- Pictures larger than memory, read a few rows at a time: 24 megapixels to a PPM file in 5.3 MiB. A progressive file needs more. [Large picture guide](docs/guide/large-pictures.md)
- Padded or bottom-up rows: [read into a window surface](docs/guide/reading.md#read-into-a-surface) or [write a Windows bitmap](docs/guide/writing.md#write-a-windows-bitmap).
- Reads EXIF orientation and resolution, copies EXIF, ICC and XMP, and strips or replaces JPEG metadata in files and byte buffers without decoding. File edits install the complete copy by a single rename. [Metadata guide](docs/guide/metadata.md)
- Files that other programs make: CMYK for print (also stored as YCCK), webcam and AVI frames, and JPEG tiles from TIFF and PDF. [Supported JPEGs](docs/limits.md#what-it-reads)
- Add or replace a JPEG tile using the tables already stored in a TIFF. [Shared tables guide](docs/guide/shared-tables.md#add-a-tile-to-an-existing-tiff)

## Compare JPEG support

| JPEG feature, December 2026 | nimJPEGio | pixie | image (nimbase) | immaginim |
| --- | --- | --- | --- | --- |
| Progressive decode | Yes | Yes | Yes | Yes |
| CMYK and YCCK decode | Yes | — | Yes | Yes |
| JPEG encode | Baseline and progressive | — | Baseline | Baseline |
| Decode at a smaller size | 1/2, 1/4, 1/8, without the full-size picture | — | 1/2, 1/4, 1/8, after a full transform | — |
| EXIF orientation | Applied on request | Applied during decode | — | Reads the tag |
| ICC and XMP | Read and write | — | — | — |
| Decode limits | Set by the caller | — | — | Fixed size checks |

A dash means no. Pixie also draws graphics and reads and writes other image formats. See [Pixie](https://github.com/treeform/pixie).

nimJPEGio does not read or write JPEG 2000, JPEG XL, JPEG-LS, or lossless or arithmetic JPEG, and does not convert colours through an ICC profile. See [format limits](docs/limits.md#what-it-does-not-do).

## Documentation and tests

Start at the [documentation index](docs/index.md) for examples you can copy and run.
See [stability](docs/stability.md) for compatibility across releases and version pinning.

From a checkout, run `nim test` for the suite, `nim testRelease` for release and danger builds,
`nim docs` for HTML API documentation, or `nim c -r tests/tester.nim --flags:-d:jpegChecked` to
keep the compiler's bounds and overflow checks in the inner loops.
Use `nim asan NAME --flags:-d:jpegChecked` to add those checks to an AddressSanitizer test run.

Use the [devcontainer](contrib/devcontainer/README.md) for a checkout with Nim and build tools in Docker.
