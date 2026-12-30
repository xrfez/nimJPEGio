# Take a photo from a stranger

## Store a photo and preview

A web service or a bot gets a request body and has to store a photo and a preview.
This program reads the body from `picture.jpg` in place of the request and writes
`photo.jpg`, at most 500,000 bytes, and `preview.jpg`, a quarter of each side
rounded up. Both are upright.

```nim
import nimJPEGio

const
  MaxBody = 16 * 1024 * 1024
  MaxPixels = 24_000_000

let body = readFile("picture.jpg") # your request's body
if body.len > MaxBody: quit "the upload is too long"
let header = peekJpeg(body, uploadLimits)
if not header.ok: quit describe(header)
if header.info.width * header.info.height > MaxPixels:
  quit "the picture has too many megapixels"

proc decoded(opts: JpegOptions): JpegPicture =
  result = decodeJpeg(body, opts)
  if not result.ok: quit describe(result) # refuses a damaged photo

let picture = decoded(uploadLimits)
var photo: seq[byte]
let written = encodeJpegWithin(upright(picture), photo,
  maxBytes = 500_000, minQuality = 40)
if not written.ok: quit describe(written.status)

var opts = uploadLimits
opts.scale = jscQuarter
let small = decoded(opts)
var preview: seq[byte]
let status = encodeJpeg(upright(small), preview, JpegEncodeOptions(quality: 80))
if not status.ok: quit describe(status)

writeFile("photo.jpg", photo)
writeFile("preview.jpg", preview)
```

## What each step guards against

- `MaxBody`: a huge body. Also stop receiving at this length, before the body is in memory.
- `uploadLimits`: small files that ask for much memory or work.
- `peekJpeg`: a file that is no JPEG (`describe` names it, a PNG for one) and,
  with `MaxPixels`, a picture you do not want to decode.
- `if not result.ok`: cut and damaged files. To keep what can be decoded, refuse
  there only when `result.pixels.len == 0`. See
  [partial pictures](../limits.md#partial-pictures).
- `upright`: a phone photo shown on its side.
- `encodeJpegWithin`: a file too large to store or send. It gives `jsTooLarge`
  if quality 40 does not fit.
- A new file from pixels: the place, date and camera of the original are not in it.

Phones can send HEIC. nimJPEGio refuses it with `not a JPEG stream: this is HEIC`.
Ask for a JPEG (try accepting `image/jpeg` in the upload picker), or convert
the HEIC to JPEG with another tool before decoding.

## What it can still cost

A progressive file of a few hundred bytes can make one decode take about 330 MiB,
the returned pixels included: see [limits for uploads](../limits.md#limits-for-uploads).
On top of that the program holds the body, the turned copy of the pixels, the
encoder's workspace and the new files. Multiply by the number of requests you
handle at once.

## It is still a stranger's picture

Passing these checks says nothing about what the picture shows. The sender's
colour profile can hold any text. The files keep it when its colour model matches
the output. A grey or CMYK photo is written in colour. A grey or CMYK profile
is left out. An RGB profile stays, even for a grey photo.
To leave the profile out, declare `picture` and `small` with `var` and set
`picture.profile = @[]` and `small.profile = @[]` before `upright`, which copies
the profile. Colours of a photo in a wide gamut then look different.
