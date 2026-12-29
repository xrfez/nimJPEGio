# Read, strip and replace JPEG metadata

## Clean a folder of photos

Use `stripMetadata` before sharing a JPEG. It drops GPS tags, camera details,
previews, XMP, comments and other optional metadata, also between scans, and
everything after the first end-of-image marker (EOI). The coded picture is
copied byte for byte. The output keeps JFIF density, Adobe colour markers, a
complete ICC profile and only the EXIF orientation needed to display the
image as before. Damaged ICC chunk sets are dropped.

This program writes a clean copy of every `.jpg` and `.jpeg` photo in `photos` to
`shared` and names those it leaves out. Other files in `photos` are passed over.

```nim
import std/[os, strutils]
import nimJPEGio

createDir("shared")
for _, photo in walkDir("photos"):
  if photo.splitFile.ext.toLowerAscii in [".jpg", ".jpeg"]:
    try:
      let status = stripMetadata(photo, "shared" / photo.extractFilename)
      if not status.ok:
        echo "Left out ", photo, ": ", describe(status)
    except IOError as e:
      echo "Left out ", photo, ": ", e.msg
```

A JPEG that is refused gives a status. A file that cannot be read or written
raises `IOError` with its path. An older copy in `shared` stays there if the
call fails, so start with an empty `shared` folder.

To clean a photo where it is, give its path twice:
`stripMetadata(photo, photo)`. For a regular photo file, the result is written
beside it and installed by renaming the finished copy.
See [writing files](../limits.md#writing-files) for permissions and links, and
[editing files](../limits.md#editing-files) for size limits.

Inspect the photo itself before sharing it. Faces, signs and other visible
details are still there. Retained headers, profile contents and coding choices
can also identify a source.

### Photos without an end marker

Both `stripMetadata` and `replaceMetadata` can return `jsOk` without EOI.
Unmarked bytes then stay in the copy while the stream is still in a scan,
because they look like coded scan data. If you must be sure the trailer is
gone, reject photos without EOI or decode the pixels and write a new JPEG.

## Replace a profile without re-encoding

Use `replaceMetadata` to provide a new set of APP and comment segments.
It keeps the source JFIF and Adobe headers and rejects either in the
replacement list with `jsBadMetadata`. An empty list keeps only those headers.

Supply at most one ICC profile. If you use `copySegments` before
`addIccProfile`, leave `jkIcc` out of `kinds`. Copying the old profile and
adding another can succeed but leave duplicate chunks that make
`readIccProfile` return `jsBadMetadata`.

Check any copied XMP orientation against EXIF. `setOrientation` changes only
EXIF. If XMP gives a different orientation, update or omit it so viewers
agree on how to turn the photo.

Choose a profile that describes the stored samples. This example also keeps
the display orientation in a minimal EXIF block.

```nim
import nimJPEGio

let header = peekJpeg(readFile("camera.jpg"))
if not header.ok: quit describe(header.status)
let profile = readFile("profile.icc")
var segments: seq[byte]
var status = setOrientation(segments, max(1, header.info.orientation))
if not status.ok: quit describe(status)
status = addIccProfile(segments, profile.toOpenArrayByte(0, profile.high))
if not status.ok: quit describe(status)
status = replaceMetadata("camera.jpg", "profiled.jpg", segments)
if not status.ok: quit describe(status)
```

See [the framing rules](../limits.md#editing-metadata) for what success means.

## Edit a JPEG in memory

Both calls also take the bytes of a JPEG and append the result to a byte
sequence. A refusal leaves the sequence unchanged, so check the status before
using it.

```nim
import nimJPEGio

let photo = readFile("camera.jpg")
var shared: seq[byte]
let status = stripMetadata(photo.toOpenArrayByte(0, photo.high), shared)
if not status.ok: quit describe(status)
echo photo.len - shared.len, " bytes of metadata removed"
```

## Read resolution and profiles

Use `pixelsPerInch` for resolution in both axes. It uses JFIF first and
EXIF if JFIF has no physical density. Zero means no physical density was
found. `readJpeg` and `decodeJpeg` put the embedded profile in `picture.profile`
when there are decoded pixels and a complete set of ICC chunks with at least
128 bytes. `upright` keeps the profile. To join the chunks without decoding
pixels or checking the profile header, use `readIccProfile` with an empty byte sequence.

`writeJpeg` and `encodeJpeg` carry `picture.profile` into the new file when
the profile header matches the written colour space (grey, RGB or CMYK) and
there is room after the caller's segments. ICC segments in `opts.segments`
take precedence, and `sharedTables` omits the profile. Set `picture.profile = @[]`
to omit the picture's profile. A nonempty assigned profile shorter than 128
bytes gives `jsBadMetadata`. A matching profile that needs more than 255 chunks
gives `jsTooLarge`.

## Copy metadata to a new file

This example reads the resolution and profile, then copies EXIF and other
segments into `upright.jpg`. The picture carries its ICC profile. When EXIF
orientation swaps the axes, swap the JFIF densities too. Set EXIF orientation
to 1 after turning the pixels.
The 24 by 16 camera example gives this output.

```text
300.0 x 240.0 ppi
588 bytes of ICC profile
16 x 24 at 240.0 x 300.0: no problem
```

```nim
import nimJPEGio

let picture = readJpeg("camera.jpg")
if not picture.ok: quit describe(picture.status)
let turned = upright(picture)
let resolution = pixelsPerInch(picture.info)
echo resolution.x, " x ", resolution.y, " ppi"
echo picture.profile.len, " bytes of ICC profile"

let file = readFile("camera.jpg")
var opts = JpegEncodeOptions(quality: 60)
var density = picture.info.density
if picture.info.orientation >= 5: swap(density.x, density.y)
if density.x >= 1 and density.y >= 1 and density.unit != juUnknown:
  opts.density = density

var status = copySegments(file.toOpenArrayByte(0, file.high), opts.segments,
  kinds = {jkExif, jkXmp, jkXmpExtended, jkComment})
if not status.ok: quit describe(status)
status = setOrientation(opts.segments, 1)
if not status.ok: quit describe(status)

status = writeJpeg("upright.jpg", turned, opts)
if not status.ok: quit describe(status)
echo turned.width, " x ", turned.height, " at ", opts.density.x, " x ",
  opts.density.y, ": ", describe(status)
```

The example writes RGB pixels. Leaving `jkIcc` out of `copySegments` lets
the writer check whether the source profile describes those pixels. Copied EXIF
retains its source density, dimensions and thumbnail. A copied XMP orientation
can make some viewers turn the result again.

## Set a resolution and a profile of your own

This example sets the JFIF density and adds an ICC profile from a file. Use a
profile that describes the colour space of the pixels you write. The supplied
profile takes precedence over the source profile when writing `with-profile.jpg`.

```nim
import nimJPEGio

let picture = readJpeg("picture.jpg")
if not picture.ok: quit describe(picture.status)
let profile = readFile("profile.icc")
var opts = JpegEncodeOptions(quality: 85, progressive: true,
  density: JpegDensity(x: 300, y: 300, unit: juInch))
let added = addIccProfile(opts.segments, profile.toOpenArrayByte(0, profile.high))
if added != jsOk: quit describe(added)
let status = writeJpeg("with-profile.jpg", picture, opts)
echo describe(status)  # no problem
```

`readIccProfile` returns `jsAbsent` for a missing profile and `jsBadMetadata`
for incomplete or malformed chunks. See [the status table](../limits.md#what-a-status-means).
