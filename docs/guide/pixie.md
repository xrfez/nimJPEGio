# Move JPEG pixels into and out of Pixie

Use Pixie for drawing and nimJPEGio to read or write the JPEG. Your program
needs the Pixie package for this fragment. nimJPEGio has no Pixie dependency.

Decode as `joRgba` and copy to a Pixie `Image`. Successful JPEG pixels have
alpha 255, so the RGB bytes already match Pixie's premultiplied channels.
After drawing, copy Pixie's premultiplied RGBA values and set
`alpha: jaPremultiplied` to composite them as the JPEG is written. The default
background is white. The fragment writes `pixie.jpg` and prints `no problem`
on success.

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

var rgba = newSeq[byte](image.data.len * 4)
for i, pixel in image.data:
  let pos = i * 4
  rgba[pos] = pixel.r
  rgba[pos + 1] = pixel.g
  rgba[pos + 2] = pixel.b
  rgba[pos + 3] = pixel.a

let status = nimJPEGio.writeJpeg("pixie.jpg", rgba, image.width, image.height,
  JpegEncodeOptions(quality: 85, layout: jlRgba, alpha: jaPremultiplied))
if not status.ok: quit describe(status)
echo describe(status)
```

Reject a failed decode before copying its pixels. Budget for both pixel
buffers and the JPEG decoder's workspace. See [decode limits](../limits.md#limits-you-can-set).
