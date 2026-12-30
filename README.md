# nimJPEGio

Read JPEG photos, turn them upright, make them smaller, remove private metadata, salvage damaged pictures and write new JPEGs in pure Nim without a C library.

[MIT](LICENSE). [Nim 2.4.2+](nimJPEGio.nimble).

| As stored on a phone | Upright preview, 256 pixels wide |
| --- | --- |
| <img src="docs/images/before.jpg" width="144" alt="A drawing of a house, with the roof and sky on the left"> | <img src="docs/images/after.jpg" width="256" alt="The same house upright, with blue sky above and a path leading down from the door"> |

The drawing leaves out the phone's EXIF tag so browsers show the stored pixels. The example supplies its orientation value, 6.

```nim
import nimJPEGio

var photo = readJpeg("before.jpg", JpegOptions(scale: jscHalf))
photo.orientation = 6
if not photo.ok or not writeJpeg("after.jpg", upright(photo)).ok: quit "Could not make preview"
```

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

The new file keeps the photo's RGB profile, even for a grey photo, and you can [keep a grey or CMYK profile by reading in its colour space](docs/guide/metadata.md#read-resolution-and-profiles). [Copy other metadata](docs/guide/metadata.md#copy-metadata-to-a-new-file) if you need it, such as the date.

A problem with the file (missing, no rights, disk full) raises `IOError`. A problem with the JPEG is a [status](docs/limits.md#what-a-status-means), `picture.status`, and `describe(picture)` puts it into words, for a PNG: `not a JPEG stream: this is PNG`.
A damaged photo still gives what could be decoded, so check `ok` before you use it.

## Your job, your call

| I want to… | Call | Example |
| --- | --- | --- |
| Accept a photo upload | `decodeJpeg(body, uploadLimits)` | [Store a photo and preview](docs/guide/uploads.md#store-a-photo-and-preview) |
| Show a smaller, upright preview | `readJpeg` with `scale`, then `upright` | [Make an upright thumbnail](docs/guide/thumbnails.md#make-an-upright-thumbnail) |
| Keep a photo under a byte limit | `writeJpegWithin` | [Set a byte limit and quality floor](docs/guide/writing.md#keep-a-photo-under-a-number-of-bytes) |
| Remove the place and date before sharing | `stripMetadata` | [Clean a folder of photos](docs/guide/metadata.md#clean-a-folder-of-photos) |
| Find a file's size in pixels, orientation and resolution | `peekJpegFile`, `pixelsPerInch` | [Read photo facts](docs/guide/reading.md#facts-of-a-photo-without-decoding-it) |
| Save my own pixels, including transparent ones | `writeJpeg` with `alpha` and `background` options | [Composite transparent pixels](docs/guide/writing.md#composite-transparent-pixels) |
| Make several sizes for a site from a folder of photos | `readJpeg`, `upright`, `writeJpeg` | [Make three sizes per photo](docs/guide/site-build.md#make-three-sizes-per-photo) |
| Read pictures larger than memory | `startRows`, `nextRows` | [Write a picture strip by strip](docs/guide/large-pictures.md#write-a-large-picture-strip-by-strip) |

## Why trust it

- Encoder tests match the lengths and checksums of 900 libjpeg-turbo files. [Reference cases](tests/data/enc)
- The decoder checks configured size limits before allocating pixel buffers. [Hostile input tests](tests/tjpegreadhostile.nim) · [Upload limits](docs/limits.md#limits-for-uploads)
- A cut or damaged file can return its recoverable pixels with a status. [Partial pictures](docs/limits.md#partial-pictures)
- CI tests Linux, Windows and macOS across Nim 2.4.2 and 2.4.4, with ORC and ARC builds. [Tested builds](docs/stability.md#tested-builds)

## When to use something else

[Pixie](https://github.com/treeform/pixie) draws and reads and writes other image formats; the [Pixie guide](docs/guide/pixie.md) shows how to hand it our pixels.
nimJPEGio does not read or write JPEG 2000, JPEG XL, JPEG-LS, or lossless or arithmetic JPEG, and does not convert colours through an ICC profile. See [format limits](docs/limits.md#what-it-does-not-do).

## For coding agents

Use the [API reference](docs/api.md) and the [documentation index](docs/index.md).
Keep [one decoder per thread](docs/architecture.md#threads-and-data-ownership) and start with [`uploadLimits`](docs/limits.md#limits-for-uploads) for uploads.

See [stability](docs/stability.md) for compatibility across releases and version pinning.
To change the code, see the [developer commands](docs/architecture.md#developer-commands) and the [devcontainer](contrib/devcontainer/README.md).
