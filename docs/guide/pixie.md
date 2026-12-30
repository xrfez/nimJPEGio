# Move JPEG pixels into and out of Pixie

Use Pixie for drawing and nimJPEGio to read or write the JPEG. Your program
needs the Pixie package for this fragment. nimJPEGio has no Pixie dependency.

Decode as `joRgba` for the four bytes a pixel that a Pixie `Image` holds.
Successful JPEG pixels have alpha 255, so the RGB bytes already match Pixie's
premultiplied channels. To write, give the premultiplied bytes with
`alpha: jaPremultiplied`: they are composited as the JPEG is written, over white
by default.

This program is the nimJPEGio side. It writes `pixie.jpg`.

```nim
import nimJPEGio

let picture = readJpeg("picture.jpg", JpegOptions(output: joRgba))
if not picture.ok: quit describe(picture)
let turned = upright(picture)
var rgba = turned.pixels # premultiplied RGBA, turned.width * turned.height pixels

# Draw with Pixie here: see below.

let status = writeJpeg("pixie.jpg", rgba, turned.width, turned.height,
  JpegEncodeOptions(quality: 85, layout: jlRgba, alpha: jaPremultiplied))
if not status.ok: quit describe(status)
```

To draw on the picture, put `import pixie` at the top and these lines at the
marked place. Pixie is not among nimJPEGio's dependencies, so your program adds
it, and no test here compiles these lines.

```nim fragment
let image = newImage(turned.width, turned.height)
copyMem(addr image.data[0], addr rgba[0], rgba.len)
# draw on image
copyMem(addr rgba[0], addr image.data[0], rgba.len)
```

Budget for the decoder's workspace and the pixel buffers: `picture`, `turned`,
`rgba` and, with Pixie, `image`. See
[decode limits](../limits.md#limits-you-can-set).
