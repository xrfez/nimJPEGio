# Decode a thumbnail

Use reduced decoding for previews. Choose `jscHalf`, `jscQuarter` or
`jscEighth` to reduce each side. Dimensions round up. The decoder makes
reduced pixel planes directly. Progressive files still need storage for
the source coefficients.

This example writes `thumbnail.jpg`. For a sound 7 by 5 JPEG, it prints
`1 x 1` and `no problem`.

```nim
import nimJPEGio

let opts = JpegOptions(scale: jscEighth)
let picture = readJpeg("picture.jpg", opts)
if not picture.ok: quit describe(picture.status)
let turned = upright(picture)
let status = writeJpeg("thumbnail.jpg", turned, JpegEncodeOptions(quality: 85))
if not status.ok: quit describe(status)
echo turned.width, " x ", turned.height
echo describe(status)
```

If you supply your own pixel buffer, call `peekJpeg` and size it with
`outputSize` using the same options as the decode. A small thumbnail can still
exceed the source block or scan limit. See [limits you can set](../limits.md#limits-you-can-set).
