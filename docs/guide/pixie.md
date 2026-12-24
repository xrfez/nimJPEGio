# Move JPEG pixels into and out of Pixie

Use Pixie for drawing and nimJPEGio to read or write the JPEG. Your program
needs the Pixie package for this fragment. nimJPEGio has no Pixie dependency.

Decode as `joRgba` and copy to a Pixie `Image`. Successful JPEG pixels have
alpha 255, so the RGB bytes already match Pixie's premultiplied channels.
To write after drawing, the fragment uses those premultiplied RGB values
as the image composited over black. For a different background, composite in
Pixie first. The fragment writes `pixie.jpg` and prints `no problem` on success.

```nim fragment
import nimJPEGio
import pixie

let picture = nimJPEGio.readJpeg("picture.jpg", JpegOptions(output: joRgba))
if not picture.ok: quit describe(picture.status)
let turned = upright(picture)
let image = newImage(turned.width, turned.height)
for i in 0..<image.data.len:
  let pos = i * 4
  image.data[i].r = turned.pixels[pos]
  image.data[i].g = turned.pixels[pos + 1]
  image.data[i].b = turned.pixels[pos + 2]
  image.data[i].a = turned.pixels[pos + 3]

var rgb = newSeq[byte](image.data.len * 3)
for i, pixel in image.data:
  let pos = i * 3
  rgb[pos] = pixel.r
  rgb[pos + 1] = pixel.g
  rgb[pos + 2] = pixel.b

let status = nimJPEGio.writeJpeg("pixie.jpg", rgb, image.width, image.height,
  JpegEncodeOptions(quality: 85))
if not status.ok: quit describe(status)
echo describe(status)
```

Reject a failed decode before copying its pixels. Budget for both pixel
buffers and the JPEG decoder's workspace. See [decode limits](../limits.md#limits-you-can-set).
