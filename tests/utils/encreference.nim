## Synthetic pixel sources and file fingerprints shared by the encoder fixtures.

import nimJPEGio

func referenceModel*(mode: string): (JpegLayout, JpegColour) =
  case mode
  of "grey":
    (jlGrey, jcDefault)
  of "rgb":
    (jlRgb, jcDefault)
  of "storedrgb":
    (jlRgb, jcRgb)
  of "cmyk":
    (jlCmyk, jcCmyk)
  else:
    raise newException(ValueError, "unknown reference mode " & mode)

type ReferencePattern* {.pure.} = enum
  Noise = "noise"
  Smooth = "smooth"
  Edges = "edges"
  Flat = "flat"

proc referencePixels*(w, h, channels: int, pattern: ReferencePattern): seq[byte] =
  # The same interleaved sample formulas as data/enc/make.py.
  result = newSeqOfCap[byte](w * h * channels)
  var state = uint64(w * 1000 + h)
  for y in 0 ..< h:
    for x in 0 ..< w:
      for c in 0 ..< channels:
        let value =
          case pattern
          of Noise:
            state = (state * 1103515245 + 12345) and 0x7FFFFFFF
            int((state shr 16) and 255)
          of Smooth:
            [
              x * 255 div max(1, w - 1),
              y * 255 div max(1, h - 1),
              (x + y) * 255 div max(1, w + h - 2),
              255 - x * 255 div max(1, w - 1),
            ][c]
          of Edges:
            if ((x div 3 + y div 5) and 1) != 0:
              255
            else:
              c * 60
          of Flat:
            [200, 30, 90, 140][c]
        result.add byte(value)

func fnv1a*(data: openArray[byte]): uint64 =
  result = 0xCBF29CE484222325'u64
  for b in data:
    result = (result xor uint64(b)) * 0x100000001B3'u64
