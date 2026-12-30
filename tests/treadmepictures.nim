## Regenerates the two README pictures and checks their bytes and total size.
## Build with -d:writeReadmePictures to refresh the checked-in files.
## Appending a byte to either checked-in JPEG fails its comparison.
## Lowering the total limit to one byte fails the size check.

import std/[assertions, os, tempfiles]
import nimJPEGio

const
  Width = 512
  Height = 384
  Images = ["before.jpg", "after.jpg"]

proc paint(pixels: var seq[byte], x, y, w, h: int, colour: array[3, byte]) =
  for row in y ..< y + h:
    for col in x ..< x + w:
      let offset = (row * Width + col) * 3
      for channel in 0 .. 2:
        pixels[offset + channel] = colour[channel]

proc drawHouse(): seq[byte] =
  result = newSeq[byte](Width * Height * 3)
  result.paint(0, 0, Width, 260, [110'u8, 180, 218])
  result.paint(0, 260, Width, 124, [109'u8, 154, 91])
  for y in 39 .. 109:
    for x in 385 .. 455:
      if (x - 420) * (x - 420) + (y - 74) * (y - 74) <= 35 * 35:
        result.paint(x, y, 1, 1, [255'u8, 224, 137])
  result.paint(55, 90, 87, 13, [239'u8, 248, 245])
  result.paint(77, 78, 49, 12, [239'u8, 248, 245])
  result.paint(107, 249, 295, 78, [80'u8, 127, 78])
  result.paint(148, 192, 216, 121, [246'u8, 218, 174])
  result.paint(296, 129, 25, 55, [126'u8, 64, 64])
  for y in 113 .. 198:
    let half = (y - 113) * 130 div 85
    result.paint(256 - half, y, half * 2 + 1, 1, [153'u8, 68, 62])
  for x in [171, 291]:
    result.paint(x, 220, 50, 43, [51'u8, 79, 89])
    result.paint(x + 4, 224, 42, 35, [172'u8, 219, 226])
    result.paint(x + 23, 224, 4, 35, [51'u8, 79, 89])
  result.paint(235, 235, 42, 78, [53'u8, 92, 99])
  result.paint(265, 274, 5, 5, [255'u8, 224, 137])
  for y in 313 ..< Height:
    let half = 23 + (y - 313) div 2
    result.paint(256 - half, y, half * 2, 1, [221'u8, 196, 148])

proc writePictures(dir: string) =
  let scene = drawHouse()
  var stored = newSeq[byte](scene.len)
  # A counterclockwise turn stores the pixels the way an orientation-6 photo does.
  doAssert orientPixels(scene, Width, Height, 3, 8, stored).ok
  let before = dir / Images[0]
  let after = dir / Images[1]
  # Browsers can apply an EXIF tag, so the stored-pixels illustration omits it.
  doAssert writeJpeg(before, stored, Height, Width).ok

  var photo = readJpeg(before, JpegOptions(scale: jscHalf))
  doAssert photo.ok
  photo.orientation = 6
  doAssert writeJpeg(after, upright(photo), JpegEncodeOptions(quality: 85)).ok

proc main() =
  let root = currentSourcePath().parentDir.parentDir
  let images = root / "docs" / "images"
  when defined(writeReadmePictures):
    createDir(images)
    writePictures(images)
  else:
    let scratch = root / ".scratch"
    createDir(scratch)
    let generated = createTempDir("readme-pictures-", "", scratch)
    defer:
      removeDir(generated)
    writePictures(generated)
    var total = 0
    for name in Images:
      let checkedIn = readFile(images / name)
      doAssert checkedIn == readFile(generated / name), name & " needs regeneration"
      total += checkedIn.len
    doAssert total < 60_000, "README pictures must total under 60 kB"

main()
