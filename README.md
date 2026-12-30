# nimJPEGio

Read JPEG photos, turn them upright, make them smaller, remove private metadata, salvage damaged pictures and write new JPEGs in pure Nim without a C library.

[MIT](LICENSE). [Nim 2.4.2+](nimJPEGio.nimble).

| As stored on a phone | Upright preview, 256 pixels wide |
| --- | --- |
| <img src="docs/images/before.jpg" width="144" alt="A drawing of a house, with the roof and sky on the left"> | <img src="docs/images/after.jpg" width="256" alt="The same house upright, with blue sky above and a path leading down from the door"> |

Left, the pixels as a phone stores them; the photo's EXIF tag tells which way is up, and `upright` turns them.

```nim
import nimJPEGio

let photo = readJpeg("photo.jpg", JpegOptions(scale: jscHalf))
if not photo.ok: quit describe(photo)
let status = writeJpeg("preview.jpg", upright(photo), JpegEncodeOptions(quality: 85))
if not status.ok: quit describe(status)
```

A problem with the file (missing, no rights, disk full) raises `IOError`. A problem with the JPEG is a [status](docs/limits.md#what-a-status-means), `photo.status`, and `describe(photo)` puts it into words, for a PNG: `not a JPEG stream: this is PNG`.
A damaged photo still gives what could be decoded, so check `ok` before you use it.

The new file keeps the photo's colour profile ([grey and CMYK photos](docs/guide/metadata.md#read-resolution-and-profiles) need another read).
It keeps no other metadata, but you can [copy what you need](docs/guide/metadata.md#copy-metadata-to-a-new-file).

## Install

```sh
nimble install https://github.com/xrfez/nimJPEGio
```

For a package, add this line to its `.nimble` file:

```nim fragment
requires "https://github.com/xrfez/nimJPEGio"
```

## Your job, your call

| I want to… | Call | Example |
| --- | --- | --- |
| Accept a photo upload | `decodeJpeg(body, uploadLimits)` | [Store a photo and preview](docs/guide/uploads.md#store-a-photo-and-preview) |
| Show a smaller, upright preview | `readJpeg(path, JpegOptions(scale: jscQuarter))`, then `upright` | [Make an upright thumbnail](docs/guide/thumbnails.md#make-an-upright-thumbnail) |
| Keep a photo under a byte limit | `writeJpegWithin` | [Set a byte limit and quality floor](docs/guide/writing.md#keep-a-photo-under-a-number-of-bytes) |
| Remove the place and date before sharing | `stripMetadata` | [Clean a folder of photos](docs/guide/metadata.md#clean-a-folder-of-photos) |
| Find a file's size in pixels, orientation and resolution | `peekJpegFile`, `pixelsPerInch` | [Read photo facts](docs/guide/reading.md#facts-of-a-photo-without-decoding-it) |
| Save my own pixels, including transparent ones | `writeJpeg` with `alpha` and `background` options | [Composite transparent pixels](docs/guide/writing.md#composite-transparent-pixels) |
| Read and write the JPEGs inside a PDF | `decodeJpeg`, `encodeJpeg` | [JPEGs inside a PDF](docs/guide/pdf.md) |
| Make several sizes for a site from a folder of photos | `readJpeg`, `upright`, `writeJpeg` | [Make three sizes per photo](docs/guide/site-build.md#make-three-sizes-per-photo) |
| Read pictures larger than memory | `startRows`, `nextRows` | [Write a picture strip by strip](docs/guide/large-pictures.md#write-a-large-picture-strip-by-strip) |

## Why trust it

- Encoder tests match the lengths and checksums of 900 libjpeg-turbo files. [Reference cases](tests/data/enc)
- The decoder checks configured size limits before allocating pixel buffers. [Hostile input tests](tests/tjpegreadhostile.nim) · [Upload limits](docs/limits.md#limits-for-uploads)
- A cut or damaged file can return its recoverable pixels with a status. [Partial pictures](docs/limits.md#partial-pictures)
- CI tests Linux, Windows and macOS with Nim 2.4.4; on Linux also Nim 2.4.2, ARC, the C++ backend and AddressSanitizer. [Tested builds](docs/stability.md#tested-builds)

## When to use something else

[Pixie](https://github.com/treeform/pixie) draws and reads and writes other image formats; the [Pixie guide](docs/guide/pixie.md) shows how to hand it our pixels.
nimJPEGio does not read or write JPEG 2000, JPEG XL, JPEG-LS, or lossless or arithmetic JPEG, and does not convert colours through an ICC profile. See [format limits](docs/limits.md#what-it-does-not-do).

## For coding agents

Use the [API reference](docs/api.md) and the [documentation index](docs/index.md).
Keep [one decoder per thread](docs/architecture.md#threads-and-data-ownership) and start with [`uploadLimits`](docs/limits.md#limits-for-uploads) for uploads.

See [stability](docs/stability.md) for compatibility across releases and version pinning.
To change the code, see the [developer commands](docs/architecture.md#developer-commands) and the [devcontainer](contrib/devcontainer/README.md).
