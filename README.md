# nimJPEGio

Read and write baseline and progressive JPEG (JPG) in pure Nim, with grey, colour and CMYK,
BGR and BGRA buffers, thumbnails, EXIF orientation and ICC profiles.

[MIT](LICENSE). [Nim 2.4.2+](nimJPEGio.nimble), no C library or package dependencies. [CI tests Linux, Windows and macOS](.github/workflows/ci.yml).
For files from strangers there are [limits you set](docs/limits.md#limits-for-uploads) with a preset, `uploadLimits`, a status to check, [fuzz tests](tests/tfuzzjpeg.nim) and a CI run under [AddressSanitizer](.github/workflows/ci.yml).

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
if not picture.ok: quit describe(picture)
let turned = upright(picture)

let status = writeJpeg("upright.jpg", turned, JpegEncodeOptions(quality: 85))
if not status.ok: quit describe(status)
echo "Wrote upright.jpg"
```

The colour profile tells viewers how to read the colours. nimJPEGio copies it
when its colour space matches the output. By default, a grey or CMYK photo is
written in colour. A grey or CMYK profile is left out, and an RGB profile stays.
To keep a grey or CMYK profile, set `output` to `joGrey` or `joCmyk` when reading.
To carry over other metadata, such as the date, see [copying metadata](docs/guide/metadata.md).

A problem with the file (missing, no rights, disk full) raises `IOError`. A problem with the JPEG is a [status](docs/limits.md#what-a-status-means), `picture.status`, and `describe(picture)` puts it into words, for a PNG: `not a JPEG stream: this is PNG`.
A damaged photo still gives what could be decoded, so check `ok` before you use it.

- Safe on files from strangers: the size limits you set are checked before memory is taken for the pixels, and bad JPEG data gives a status, not an exception. [Hostile input tests](tests/tjpegreadhostile.nim)
- The same files as libjpeg-turbo at the same settings, baseline and progressive. Tests compare 900 of them by length and checksum. [Reference cases](tests/data/enc)
- What can still be decoded of a cut or damaged file, with a status that says the picture is not whole. [Partial pictures](docs/limits.md#partial-pictures)
- Uploads to a web service or a bot, from request body to a photo and a preview. [Upload guide](docs/guide/uploads.md)
- A folder of photos to half, quarter and eighth sizes for a site. [Site images guide](docs/guide/site-build.md)
- Thumbnails at 1/2, 1/4 or 1/8 size without making the full-size picture. A progressive file still needs memory for its full size (128 bytes per 8x8 block). [Thumbnail guide](docs/guide/thumbnails.md)
- Pictures larger than memory, read a few rows at a time: a 24-megapixel test picture to a PPM file in 5.3 MiB. A progressive file needs more. [Large picture guide](docs/guide/large-pictures.md)
- Padded or bottom-up rows: [read into a window surface](docs/guide/reading.md#read-into-a-surface) or [write a Windows bitmap](docs/guide/writing.md#write-a-windows-bitmap).
- Composite straight or premultiplied RGBA and BGRA over a background when writing JPEG. [Transparency guide](docs/guide/writing.md#composite-transparent-pixels)
- Write a JPEG within a byte limit and get back the quality used. [Byte limit guide](docs/guide/writing.md#keep-a-photo-under-a-number-of-bytes)
- Reads EXIF orientation and resolution by path with `peekJpegFile`, copies EXIF, ICC and XMP, and strips or replaces JPEG metadata in files and byte buffers without decoding. File edits install complete copies of ordinary files by a single rename. [Metadata guide](docs/guide/metadata.md)
- Files that other programs make: CMYK for print (also stored as YCCK), webcam and AVI frames, and JPEG tiles from TIFF and PDF. [Supported JPEGs](docs/limits.md#what-it-reads)
- Add or replace a JPEG tile using the tables already stored in a TIFF. [Shared tables guide](docs/guide/shared-tables.md#add-a-tile-to-an-existing-tiff)

## When to use something else

[Pixie](https://github.com/treeform/pixie) draws and reads and writes other image formats; the [Pixie guide](docs/guide/pixie.md) shows how to hand it our pixels.
nimJPEGio does not read or write JPEG 2000, JPEG XL, JPEG-LS, or lossless or arithmetic JPEG, and does not convert colours through an ICC profile. See [format limits](docs/limits.md#what-it-does-not-do).

## Documentation

Start at the [documentation index](docs/index.md) for examples you can copy and run.
See [stability](docs/stability.md) for compatibility across releases and version pinning.

To change the code, see the [developer commands](docs/architecture.md#developer-commands) and the [devcontainer](contrib/devcontainer/README.md).
