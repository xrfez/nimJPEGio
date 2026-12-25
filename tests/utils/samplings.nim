## Sequential streams of one scan for many samplings, sound and damaged, for the tests that
## read a picture through a few of its rows.

import std/assertions
import nimJPEGio/[huffcode, scanwriter, segments, tables]
import ./jpegread

type Sampling* = seq[tuple[h, v: int]] ## of each component

const Samplings* = {
  "4:4:4": @[(1, 1), (1, 1), (1, 1)],
  "4:2:2": @[(2, 1), (1, 1), (1, 1)],
  "4:2:0": @[(2, 2), (1, 1), (1, 1)],
  "4:4:0": @[(1, 2), (1, 1), (1, 1)],
  "4:1:1": @[(4, 1), (1, 1), (1, 1)],
  "four rows": @[(1, 4), (1, 1), (1, 2)],
  "each its own half": @[(2, 2), (2, 1), (1, 2)],
  "thirds across": @[(3, 2), (2, 1), (1, 1)],
  "thirds down": @[(2, 3), (1, 2), (1, 1)],
  "grey": @[(1, 1)],
  "grey 2x2": @[(2, 2)],
  "two": @[(2, 2), (1, 1)],
  "two, first low": @[(1, 1), (2, 2)],
  "four": @[(1, 1), (1, 1), (1, 1), (1, 1)],
  "four, 4:2:0": @[(2, 2), (1, 1), (1, 1), (2, 2)],
}
  ## Each kind of enlarging, alone and beside another, and frames of one to four components.

func maxima*(s: Sampling): tuple[h, v: int] =
  for c in s:
    result = (max(result.h, c.h), max(result.v, c.v))

proc blocks(n: int, rng: var Lcg): seq[QuantizedBlock] =
  ## Blocks of noise: a mean and three of the lowest frequencies.
  result = newSeq[QuantizedBlock](n)
  for b in result.mitems:
    b[0] = int16(rng.next() mod 101 - 50)
    for k in 1 .. 3:
      b[k] = int16(rng.next() mod 21 - 10)

proc stream*(s: Sampling, width, height, interval: int, rng: var Lcg): seq[byte] =
  ## A sequential picture of one scan, with the standard luma tables for every component.
  var codes: ScanCodes
  doAssert buildCodes(AnnexKLumaDc, codes[hcDc][0])
  doAssert buildCodes(AnnexKLumaAc, codes[hcAc][0])
  let (hMax, vMax) = s.maxima
  let mcus = ((width - 1) div (8 * hMax) + 1) * ((height - 1) div (8 * vMax) + 1)
  var frame = FrameComponents(count: s.len)
  var comps: seq[ScanComponent] = @[]
  for i, c in s:
    frame.entries[i].id = byte(i + 1)
    frame.entries[i].hSamp = byte(c.h)
    frame.entries[i].vSamp = byte(c.v)
    comps.add ScanComponent(
      hSamp: c.h, vSamp: c.v, blocks: blocks(mcus * c.h * c.v, rng)
    )
  var steps: array[64, byte]
  for step in steps.mitems:
    step = 16
  result = @[]
  result.writeSoi()
  result.writeDqt(0, steps)
  result.writeSof0(uint16(width), uint16(height), frame)
  result.writeDht(hcDc, 0, AnnexKLumaDc)
  result.writeDht(hcAc, 0, AnnexKLumaAc)
  result.writeDri(uint16(interval))
  result.writeSos(frame)
  doAssert writeScan(result, comps, width, height, uint16(interval), codes)
  result.writeEoi()

func withBadCode*(data: seq[byte]): seq[byte] =
  ## 64 one bits in the middle of the scan. No table has a code of 16 ones.
  var at = (data.scanSpans[0].hdrEnd + data.len) div 2
  while data[at - 1] == 0xFF:
    inc at # not inside a marker or a stuffed byte
  result = data[0 ..< at]
  for _ in 1 .. 8:
    result.add [0xFF'u8, 0]
  result.add data[at .. ^1]

func cut*(data: seq[byte]): seq[byte] =
  ## The stream up to the middle of its scan.
  data[0 ..< (data.scanSpans[0].hdrEnd + data.len) div 2]

proc withoutIntervals*(data: seq[byte], first, last: int): seq[byte] =
  ## The stream without these restart intervals and the markers that end them.
  let start = data.scanSpans[0].hdrEnd
  let parts = splitData(data.toOpenArray(start, data.high))
  result = data[0 ..< start]
  for i, part in parts:
    if i notin first .. last:
      result.add part
      if i < parts.high:
        # the marker before the next interval that is there
        let next =
          if i + 1 == first:
            last + 1
          else:
            i + 1
        result.add marker(0xD0 + ((next - 1) and 7))
  result.add marker(0xD9)

func joined*(
    head: seq[byte], parts: openArray[seq[byte]], codes: openArray[int]
): seq[byte] =
  ## A stream of these intervals, `codes[i]` being the marker before part `i + 1`.
  result = head
  for i, part in parts:
    if i > 0:
      result.add marker(codes[i - 1])
    result.add part
  result.add marker(0xD9)
