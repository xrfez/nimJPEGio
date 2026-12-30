# Make a site's images

## Make three sizes per photo

This program makes three progressive JPEGs of each `.jpg` and `.jpeg` in `photos`.
For `photos/beach.jpg` they are `site/beach-half.jpg`, `site/beach-quarter.jpg` and
`site/beach-eighth.jpg`, upright, each side that part of the original, rounded up.
Give photos different names before the extension, or their results collide.

```nim
import std/[os, sequtils, strutils, times]
import nimJPEGio

let sources =
  try:
    toSeq(walkDir("photos", checkDir = true))
  except OSError as e:
    quit "photos: " & e.msg
createDir("site")
for (_, source) in sources:
  if source.splitFile.ext.toLowerAscii in [".jpg", ".jpeg"]:
    for (name, scale) in [("half", jscHalf), ("quarter", jscQuarter),
        ("eighth", jscEighth)]:
      let target = "site" / source.splitFile.name & "-" & name & ".jpg"
      try:
        if not fileExists(target) or
            getLastModificationTime(source) > getLastModificationTime(target):
          let picture = readJpeg(source, JpegOptions(scale: scale))
          if not picture.ok:
            echo source, ": ", describe(picture)
          else:
            let status = writeJpeg(target, upright(picture),
              JpegEncodeOptions(quality: 82, progressive: true))
            if not status.ok: echo target, ": ", describe(status)
      except IOError, OSError:
        echo source, ": ", getCurrentExceptionMsg()
```

If `photos` is missing, the program prints a message and exits with code 1
before creating `site`.

A result is made again only when its source has a newer modification time, so
delete `site` after you change the quality. A photo that is damaged or cannot be
read is named and passed over; an older result of it stays.

A result keeps the photo's RGB profile if it has one, even for a grey photo.
A grey or CMYK photo is written in colour. A grey or CMYK profile is left out.
Place, date, camera and other metadata are left out too.

The sizes are halves, quarters and eighths, not a width you name. For that,
resample the pixels yourself or with Pixie: see [Use JPEG with Pixie](pixie.md).
