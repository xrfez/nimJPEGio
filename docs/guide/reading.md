# Read a JPEG file or bytes in memory

Use `readJpeg` for a path and `decodeJpeg` for the bytes you already have. Both
return a `JpegPicture` with RGB pixels by default and keep the stored orientation.

For uploads, cap the input bytes as well as the decode. `readJpeg` takes
`maxBytes`. If you receive bytes in memory, enforce that cap while receiving
them, before you call `decodeJpeg`. The three options below bound output and
workspace, source blocks for thumbnails, and progressive scan count. Choose
values that fit your memory budget and the number of decodes running at once.

This example reads a file with a byte limit. It then decodes the same JPEG using
`readFile` to stand in for trusted bytes already in memory. For a sound 7 by 5
JPEG, it prints `7 x 5` and `no problem`.

```nim
import nimJPEGio

let opts = JpegOptions(maxSamples: 60_000_000, maxSourceBlocks: 1_000_000, maxScans: 50)
let picture = readJpeg("picture.jpg", opts, maxBytes = 16 * 1024 * 1024)
if not picture.ok: quit describe(picture.status)
echo picture.width, " x ", picture.height

let bytes = readFile("picture.jpg")
let decoded = decodeJpeg(bytes, opts)
case decoded.status
of jsOk:
  echo describe(decoded.status)
of jsDamaged, jsTruncated:
  echo describe(decoded.status)
  if decoded.pixels.len > 0:
    echo "Partial pixels are available"
else:
  quit describe(decoded.status)
```

Check `picture.ok` before accepting the result as complete. If you show a
partial picture, label it as partial. `readJpeg` can raise `IOError` on a file
error. JPEG errors come back as statuses. See [limits for uploads](../limits.md#limits-for-uploads)
and [partial pictures](../limits.md#partial-pictures).
