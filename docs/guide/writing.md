# Write a JPEG

Use `writeJpeg` for a file and `encodeJpeg` to append to a byte sequence.
Both take a decoded picture or your own pixel rows. Check a decoded picture's
status before writing. Use `upright` if the new file should display in the
source's EXIF orientation.

Quality defaults to 75. Higher values retain more detail and usually take
more bytes. For YCbCr and YCCK, `jss420` (the default) halves both colour
axes, `jss422` halves just the width, and `jss444` keeps both at full size.
Progressive JPEG displays in passes as it arrives. Writing it counts and
encodes symbols across several scans and usually takes more work. See the
[encoder measurement](../api.md#encodejpeg).

This example writes `progressive.jpg` and prints `no problem`.

```nim
import nimJPEGio

let picture = readJpeg("picture.jpg")
if not picture.ok: quit describe(picture.status)
let opts = JpegEncodeOptions(quality: 85, subsampling: jss444, progressive: true)
let status = writeJpeg("progressive.jpg", upright(picture), opts)
if not status.ok: quit describe(status)
echo describe(status)
```

For grey rows, use `layout: jlGrey`. A decoded `joGrey` picture or a
single-component `joStored` picture also writes as grey. For CMYK rows, use
`layout: jlCmyk` and pass ink amounts. Use `colour: jcYcck` to store those inks
as YCCK with subsampled colour. To keep four ink channels when reading CMYK
or YCCK, decode with `output: joCmyk`. For a sample `v`, the ink amount is `255 - v` when
`picture.inverted` is true and `v` otherwise. Passing the picture directly
to the writer handles that input convention for you.

Pixel rows with the wrong length or layout give a status. File writes can raise
`IOError`. See [statuses and common mistakes](../limits.md#what-a-status-means).
