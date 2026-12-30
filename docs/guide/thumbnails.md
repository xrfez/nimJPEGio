# Decode a thumbnail

Use reduced decoding for previews. Choose `jscHalf` (1/2), `jscQuarter` (1/4) or
`jscEighth` (1/8) to reduce each side. Dimensions round up. The decoder makes
the small picture directly, without the full-size one. A progressive file still
needs memory for its full size, 128 bytes per 8x8 block.

These are the only sizes: the library does not resize to a size you name.
A 4000 by 3000 photo decodes at those scales to 2000 by 1500, 1000 by 750
or 500 by 375. Decode at the smallest scale that still meets both of
your target dimensions, or use `jscFull` if even `jscHalf` is too small.
For EXIF orientations 5 to 8 the sides are compared swapped, since the scale
applies to the stored picture. Then resample the pixels yourself, or with Pixie after you
[move them into an image](pixie.md).

## Make an upright thumbnail

This example writes `thumbnail.jpg`. For a sound 7 by 5 JPEG, it prints
`1 x 1` and `no problem`.
It starts from `uploadLimits`, the [limits for uploads](../limits.md#limits-for-uploads),
so it also takes files from strangers. `uploadLimits` does not limit the bytes of a file:
`maxBytes` stays at 256 MiB, so pass a smaller one too.

```nim
import nimJPEGio

var opts = uploadLimits
opts.scale = jscEighth
let picture = readJpeg("picture.jpg", opts, maxBytes = 16 * 1024 * 1024)
if not picture.ok: quit describe(picture)
let turned = upright(picture)
let status = writeJpeg("thumbnail.jpg", turned, JpegEncodeOptions(quality: 85))
if not status.ok: quit describe(status)
echo turned.width, " x ", turned.height
echo describe(status)
```

The thumbnail carries the source ICC profile if it fits the colours written. See
[read and copy metadata](metadata.md) to copy other metadata explicitly.

If you supply your own pixel buffer, call `peekJpeg` and size it with
`outputSize` using the same options as the decode. A small thumbnail can still
exceed the source block or scan limit. See [limits you can set](../limits.md#limits-you-can-set).
