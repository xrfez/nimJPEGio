# Decode a thumbnail

Use reduced decoding for previews. Choose `jscHalf`, `jscQuarter` or
`jscEighth` to reduce each side. Dimensions round up. The decoder makes
the small picture directly, without the full-size one. A progressive file still
needs memory for its full size, 128 bytes per 8x8 block.

It does not resize to a size you name. A reduced decode only halves each
side, to 1/2, 1/4 or 1/8, rounded up. A 4000 by 3000 photo is 2000 by
1500, 1000 by 750 or 500 by 375, never 256 pixels on a side. Decode at the
smallest of those scales that is still at least as large as the size you
want, then resample the pixels yourself, or with Pixie after you
[move them into an image](pixie.md).

This example writes `thumbnail.jpg`. For a sound 7 by 5 JPEG, it prints
`1 x 1` and `no problem`. The thumbnail has no metadata: see
[read and copy metadata](metadata.md) to keep a colour profile.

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
