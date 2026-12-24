## Generated writer calls run the same probe as libFuzzer (tests/fuzz/fencode.nim).
## Run with -d:jpegChecked for bounds checks inside the kernels.
##
## Seen to fail, each by a one-line change to src/: a doAssert on the quality (a Defect);
## a byte added to dst on a refusal, also only when the pixels are a view of it; another
## status for a bad size; RGB storage accepted; the MCU count or the written size one short,
## the count also after the status was set; width and height swapped in the frame; the
## restart interval clamped lower; 4:4:4 whatever was asked; grey sampled 2x1; dst[0]
## changed; quantiser steps kept from the first call, changed on every other call, or after
## the fifth; a view of dst changing the status; a view of dst changing the output needs
## `nim asan` or the libFuzzer target; restart markers declared 200 times under
## jhOptimised; other steps in the tables stream; that stream not starting with SOI or left
## empty; writeJpegTables refusing grey, giving another status, writing on a refusal or
## changing dst[0]; the end marker left off a picture or the tables stream; rows read at
## the packed width instead of the stride.

import std/[assertions, random]
import utils/encodeprobe
import nimJPEGio

const
  Count = 1200 ## a debug run stays near five seconds
  Seed = 1
  MaxInput = 700

proc main*() =
  var r = initRand(Seed)
  var seen: array[JpegStatus, int]
  discard probe([])
  for i in 0 ..< Count:
    var data = newSeq[byte](r.rand(MaxInput))
    for b in data.mitems:
      b = byte(r.rand(255))
    inc seen[probe(data)]
  doAssert seen[jsOk] > Count div 3, "too few successes: " & $seen[jsOk]
  for status in [jsBadSize, jsTooLarge, jsBufferSize, jsBadColour]:
    doAssert seen[status] > Count div 100, "too few of " & $status

when isMainModule:
  main()
