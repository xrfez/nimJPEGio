## `decodeStored` (bench/libjpeg.nim) gives the samples libjpeg gives with its block
## smoothing off, which is what this library does. The picture here is cut to its
## first scan: libjpeg would smooth blocks where that scan leaves coefficients out.
## Seen to fail: `raw.blockSmoothing = 0` taken out of `decodeStored`, this file run,
## then restored ("differs from this library in N samples").
## Skipped with a line of output when no libjpeg v62 is found (LIBJPEG names one).

import std/[assertions, os]
import ../bench/libjpeg
import ../src/nimJPEGio
from ../src/nimJPEGio/files import readJpegBytes

const Fixture =
  currentSourcePath().parentDir / "data" / "jpeg" / "progressive_420_17x33.jpg"

proc segmentEnd(data: seq[byte], at: int): int =
  ## The index just after the segment that starts with the marker at `at`.
  (at + 2) + ((int(data[at + 2]) shl 8) or int(data[at + 3]))

proc cutAfterFirstScan(data: seq[byte]): seq[byte] =
  ## The stream up to the end of its first scan, closed with an end of image.
  var at = 2
  while data[at + 1] != 0xDA:
    at = segmentEnd(data, at)
  var scanEnd = segmentEnd(data, at)
  while scanEnd + 1 < data.len and
      not (data[scanEnd] == 0xFF and data[scanEnd + 1] notin {0x00'u8, 0xD0 .. 0xD7}):
    inc scanEnd
  result = data[0 ..< scanEnd] & @[0xFF'u8, 0xD9]

block firstScanStoredAsLibjpeg:
  let lib = libjpeg.load()
  if lib == nil:
    echo "skipped: no libjpeg v62 found (set LIBJPEG to one)"
  else:
    defer:
      libjpeg.close(lib)
    var file: seq[byte]
    doAssert readJpegBytes(Fixture, 1 shl 20, file) == jsOk
    let cut = cutAfterFirstScan(file)
    var
      dec: JpegDecoder
      pixels = newSeq[byte](1 shl 16)
      ours = decodeJpeg(dec, cut, pixels, JpegOptions(output: joStored, fancy: true))
    doAssert ours.status == jsOk, "our status " & $ours.status
    pixels.setLen(ours.written)
    var theirs: seq[byte]
    discard lib.decodeStored(
      cut,
      1,
      proc(size: StoredSize, y: int, row: openArray[byte]) =
        theirs.add row
      ,
    )
    var differing: int
    for i in 0 ..< min(pixels.len, theirs.len):
      if pixels[i] != theirs[i]:
        inc differing
    doAssert pixels.len == theirs.len and differing == 0,
      "decodeStored differs from this library in " & $differing & " samples, " &
        $theirs.len & " against " & $pixels.len & " bytes"
