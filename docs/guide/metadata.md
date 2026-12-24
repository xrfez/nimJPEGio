# Read, strip and replace JPEG metadata

## Take out what is private

Use `stripMetadata` with a fresh byte sequence before sharing a JPEG. It drops
GPS tags, camera details, previews, XMP, comments and other optional metadata.
It also drops metadata between scans and everything after the first
end-of-image marker (EOI).
The coded picture is copied byte for byte. The output keeps JFIF density, Adobe
colour markers, a complete ICC profile and only the EXIF orientation needed
to display the image as before. Damaged ICC chunk sets are dropped.

Both `stripMetadata` and `replaceMetadata` can return `jsOk` without EOI.
Without that marker, unmarked bytes after the picture look like coded scan
data and stay in the copy. If you must be sure the trailer is gone, reject
photos without EOI or decode the pixels and write a new JPEG.

```nim
import nimJPEGio

let photo = readFile("camera.jpg")
var shared: seq[byte]
let status = stripMetadata(photo.toOpenArrayByte(0, photo.high), shared)
if not status.ok: quit describe(status)
writeFile("share.jpg", shared)
```

Inspect the photo itself before sharing it. Faces, signs and other visible
details are still there. Retained headers, profile contents and coding choices
can also identify a source.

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

let photo = readFile("camera.jpg")
let profile = readFile("profile.icc")
let header = peekJpeg(photo)
if not header.ok: quit describe(header.status)
var segments, profiled: seq[byte]
var status = setOrientation(segments, max(1, header.info.orientation))
if not status.ok: quit describe(status)
status = addIccProfile(segments, profile.toOpenArrayByte(0, profile.high))
if not status.ok: quit describe(status)
status = replaceMetadata(photo.toOpenArrayByte(0, photo.high), profiled, segments)
if not status.ok: quit describe(status)
writeFile("profiled.jpg", profiled)
```

Both calls append to the output sequence. Check the status before saving it.
See [the framing rules](../limits.md#editing-metadata) for what success means.

## Read resolution and profiles

Use `pixelsPerInch` for resolution in both axes. It uses JFIF first and
EXIF if JFIF has no physical density. Zero means no physical density was
found. Use `readIccProfile` with an empty byte sequence to collect the
embedded profile.

## Copy metadata to a new file

This example reads the resolution and profile, then copies the JPEG's
metadata into `upright.jpg`. When EXIF orientation swaps the axes, swap the
JFIF densities too. Set EXIF orientation to 1 after turning the pixels.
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

let file = readFile("camera.jpg")
var profile: seq[byte]
var status = readIccProfile(file.toOpenArrayByte(0, file.high), profile)
case status
of jsOk:
  echo profile.len, " bytes of ICC profile"
of jsAbsent:
  echo describe(status)
else:
  quit describe(status)

var opts = JpegEncodeOptions(quality: 60)
var density = picture.info.density
if picture.info.orientation >= 5: swap(density.x, density.y)
if density.x >= 1 and density.y >= 1 and density.unit != juUnknown:
  opts.density = density

status = copySegments(file.toOpenArrayByte(0, file.high), opts.segments)
if not status.ok: quit describe(status)
status = setOrientation(opts.segments, 1)
if not status.ok: quit describe(status)

status = writeJpeg("upright.jpg", turned, opts)
if not status.ok: quit describe(status)
echo turned.width, " x ", turned.height, " at ", opts.density.x, " x ",
  opts.density.y, ": ", describe(status)
```

The example writes RGB pixels. If you change their colour space, copy only
metadata that still applies. For example, omit `jkIcc` from `copySegments`
when converting a grey or CMYK source to RGB. Copied EXIF retains its source
density, dimensions and thumbnail. A copied XMP orientation can make some
viewers turn the result again.

## Set a resolution and a profile of your own

This example sets the JFIF density and adds an ICC profile from a file. Use a
profile that describes the colour space of the pixels you write. It writes
`with-profile.jpg`.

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

A missing profile gives `jsAbsent` when you read it, and damaged metadata can give
`jsBadMetadata`. See [the status table](../limits.md#what-a-status-means).
