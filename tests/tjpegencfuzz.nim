## Generated writer calls run the same probe as libFuzzer (tests/fuzz/fencode.nim).
## Both baseline and progressive streams are generated from the input options.
## Run with -d:jpegChecked for bounds checks inside the kernels.
##
## Seen to fail, each by a one-line change to src/: a doAssert on the quality (a Defect);
## a byte added to dst on a refusal, also only when the pixels are a view of it; another
## status for a bad size; the MCU count or the written size one short,
## the count also after the status was set; width and height swapped in the frame; the
## restart interval clamped lower; 4:4:4 whatever was asked; grey sampled 2x1; dst[0]
## changed; quantiser steps kept from the first call, changed on every other call, or after
## the fifth; a view of dst changing the status; restart markers declared 200 times under
## jhOptimised; other steps in the tables stream; that stream not starting with SOI or left
## empty; writeJpegTables refusing grey, giving another status, writing on a refusal or
## changing dst[0]; the end marker left off a picture or the tables stream; rows read at
## the packed width instead of the stride. Restoring the RGB and CMYK refusal
## also rejected their tables in the probe.
## Forcing the generated options to baseline left progressive coverage empty.
## Growing dst before reading its pixel view can leave the output unchanged and needs
## AddressSanitizer to detect the stale read.
## Seen to fail: the draw of `JpegLayout` put back to the first five values (`jlBgra` never
## encoded), by the layout check at the end; `bottomUp` never drawn, by the row order
## check; and rows read from the top whatever `bottomUp` says, by the packed rows.

import std/[assertions, random]
import utils/encodeprobe
import nimJPEGio

const
  Count = 3000
  Seed = 1
  MaxInput = 700

proc main*() =
  var r = initRand(Seed)
  var
    seen: array[JpegStatus, int]
    colours: set[JpegColour]
    layouts: set[JpegLayout]
    scanModes, rowOrders: set[bool]
  discard probe([])
  for i in 0 ..< Count:
    var data = newSeq[byte](r.rand(MaxInput))
    for b in data.mitems:
      b = byte(r.rand(255))
    let outcome = probe(data)
    inc seen[outcome.status]
    if outcome.status == jsOk:
      colours.incl outcome.colour
      layouts.incl outcome.layout
      scanModes.incl outcome.progressive
      rowOrders.incl outcome.bottomUp
  doAssert seen[jsOk] > Count div 3, "too few successes: " & $seen[jsOk]
  for status in [jsBadSize, jsTooLarge, jsBufferSize, jsBadColour, jsBadQuality]:
    doAssert seen[status] > Count div 100, "too few of " & $status
  doAssert {jcRgb, jcCmyk, jcYcck} <= colours,
    "missing stored RGB, CMYK or YCCK coverage"
  doAssert scanModes == {false, true}, "missing baseline or progressive coverage"
  doAssert rowOrders == {false, true}, "missing top-down or bottom-up rows"
  for layout in JpegLayout:
    doAssert layout in layouts, "no successful encode with " & $layout

when isMainModule:
  main()
