# Read and copy JPEG metadata

Use `pixelsPerInch` for resolution in both axes. It uses JFIF first and
EXIF if JFIF has no physical density. Zero means no physical density was
found. Use `readIccProfile` with an empty byte sequence to collect the
embedded profile. To add a standalone profile such as `profile.icc`, read
its bytes and pass them to `addIccProfile` on the write options' `segments`.
The profile should describe the pixels you write.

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
viewers turn the result again. A missing profile gives `jsAbsent`, and damaged
metadata can give `jsBadMetadata`. See [the status table](../limits.md#what-a-status-means).
