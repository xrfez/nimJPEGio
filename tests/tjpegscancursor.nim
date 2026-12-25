## A sequential scan decoded in pieces is the scan decoded in one go: after every scan the
## planes, the block states, the first fault and the end position are the same, and at the
## end so are the picture and its result, at every scale.
##
## Pieces: every MCU alone, one MCU row at a time, the middle of each restart interval,
## around each restart marker, seeded random limits in any order, limits past the end, and
## every limit twice. Streams: every sequential fixture, and some of them with a bad code,
## cut, or with an interval emptied; and a restart marker that jumps over two MCU rows.
##
## Seen to fail, each with one part of the cursor broken: the limit not clamped to the
## scan's end ("past the end: at MCU 8"); a call behind the end not passed over ("the
## position moved behind the end"); the reader started anew at a pause, the marker due
## there lost or taken twice, or the next interval counted from the pause ("jsTruncated,
## not jsOk", "jsDamaged, not jsOk"); the predictors not kept ("planes differ"); the
## reader's zeros from behind the data or its fault not kept ("block states differ"); the
## first fault not kept ("jsOk, not jsDamaged"), or a later one put in its place ("bad
## code, then cut: jsTruncated"); a jump cut to the limit, or the position set at a pause
## ("the decoder's position moved"); the scan called ended at the limit ("ended is true").
## Run it also with `-d:jpegChecked` and `-d:danger`.

import std/[importutils, sequtils]
import nimJPEGio
import nimJPEGio/[bitreader, decoderstate, markers, scanheader]
import nimJPEGio/decoder {.all.}
import nimJPEGio/sequential {.all.}
import utils/jpegread

privateAccess(JpegDecoder)
privateAccess(ScanCursor)
privateAccess(SequentialScan)

type Pieces = enum
  everyMcu
  mcuRows
  midInterval
  aroundMarkers
  randomLimits
  pastEnd
  eachTwice

const
  Seed = 20261225'u64
  Damaged = [
    "ycc420_64x48_rst2", "ycc444_33x17_rstrow", "grey_64x48_rst3",
    "enc_nonint_rst_32x24", "enc_420_nonint_35x19", "enc_420_inter_35x19",
    "enc_grey_h2v2_20x20",
  ] ## with and without restart markers, one scan or one for each component

func rowMcus(d: JpegDecoder, sel: ScanSelectors): int =
  ## The scan's MCUs in one MCU row of the picture.
  let c = d.comps[sel.sc[0]]
  if sel.ns > 1:
    d.mcusX
  else:
    c.bw * c.v

func limits(pieces: Pieces, total, interval, row: int, rng: var Lcg): seq[int] =
  ## The limits to ask for, one after the other; the last ends the scan.
  case pieces
  of everyMcu:
    result = toSeq(1 .. total)
  of mcuRows:
    result = toSeq(countup(row, total, row))
  of midInterval:
    result = toSeq(countup(interval div 2, total, interval))
  of aroundMarkers:
    for at in countup(interval, total, interval):
      result.add [at - 1, at, at + 1]
  of randomLimits:
    for _ in 1 .. 12:
      result.add rng.next() mod (total + 3) - 1
  of pastEnd:
    result = @[total div 2, total + 1, high(int)]
  of eachTwice:
    for at in countup(1, total, 3):
      result.add [at, at]
  result.add total

proc runInPieces(
    d: var JpegDecoder,
    data: openArray[byte],
    pieces: Pieces,
    rng: var Lcg,
    note: string,
): JpegStatus =
  ## `runScan` with pauses. Checks at each where the cursor stands.
  var scan: SequentialScan
  result = parseSequentialScan(d, data, scan)
  if result == jsOk:
    var cursor = startScan(d, scan)
    let total = cursor.total
    let startPos = d.pos
    var ended = false
    for limit in limits(pieces, total, cursor.interval, d.rowMcus(scan.sel), rng):
      let where = note & ", limit " & $limit
      let before = cursor
      ended = decodeUntil(d, data, cursor, limit)
      doAssert ended == (cursor.m >= total), where & ": ended is " & $ended
      if before.m >= min(limit, total):
        doAssert cursor == before, where & ": moved from MCU " & $before.m
      elif cursor.fault == jsOk: # no interval was jumped over
        doAssert cursor.m == min(limit, total), where & ": at MCU " & $cursor.m
      else:
        doAssert cursor.m >= min(limit, total), where & ": at MCU " & $cursor.m
      if not ended:
        doAssert d.pos == startPos, where & ": the decoder's position moved"
    doAssert ended, note & ": not at the end"
    let endPos = d.pos
    d.pos = startPos
    doAssert decodeUntil(d, data, cursor, total + 1), note & ": ended, then not"
    doAssert d.pos == startPos, note & ": the position moved behind the end"
    d.pos = endPos
    result = cursor.fault

proc start(data: openArray[byte], opts: JpegOptions): JpegDecoder =
  ## A decoder that stands before the first scan.
  reset(result, JpegTables(), opts)
  result.pos = 2
  doAssert admitPicture(result, data, high(int)) == jsOk
  allocatePicture(result, result.mcusY)

proc checkPieces(
    data: openArray[byte], pieces: Pieces, opts: JpegOptions, note: string
) =
  ## Decodes scan by scan, in one go and in pieces, as the decoder's own loop does.
  var rng = Lcg(s: Seed)
  var whole = start(data, opts)
  var parted = start(data, opts)
  var first = jsOk
  var scans = 0
  var more = true
  while more:
    inc scans
    let where = note & ", " & $pieces & ", " & $opts.scale & ", scan " & $scans
    let expected = runScan(whole, data)
    let status = runInPieces(parted, data, pieces, rng, where)
    doAssert status == expected, where & ": " & $status & ", not " & $expected
    doAssert parted.pos == whole.pos,
      where & ": ends at " & $parted.pos & ", not " & $whole.pos
    doAssert parted.states == whole.states, where & ": block states differ"
    doAssert parted.planes == whole.planes, where & ": planes differ"
    if first == jsOk:
      first = status
    more = not allDone(parted)
    if more:
      let next = walk(parted, data)
      doAssert walk(whole, data) == next, where & ": the walk differs"
      more = next == jsOk and not parted.eoi
      if first == jsOk:
        first = next
  let size = outputSize(peekJpeg(data).info, opts)
  let (expected, picture) = decode(data, opts, size)
  var got = newSeq[byte](size)
  let res = finishDecode(parted, got, first)
  doAssert res == expected, note & ", " & $pieces & ": result " & $res.status
  doAssert got == picture, note & ", " & $pieces & ": picture differs"

proc check(data: openArray[byte], status: JpegStatus, note: string) =
  ## Every way to cut the scans, at every scale.
  for scale in JpegScale:
    let opts = JpegOptions(scale: scale, output: joStored)
    let (r, _) = decodeFull(data, opts)
    doAssert r.status == status, note & ": " & $r.status
    for pieces in Pieces:
      checkPieces(data, pieces, opts, note)

func withBadCode(data: seq[byte], span: Scan): seq[byte] =
  ## 64 one bits at the first restart marker behind the middle of a scan, or in the middle
  ## if there is none. No table has a code of 16 ones, and at most 31 of the bits belong
  ## to the symbol before them.
  var at = (span.hdrEnd + span.stop) div 2
  while data[at - 1] == 0xFF:
    inc at # not inside a marker or a stuffed byte
  for p in at ..< span.stop - 1:
    if data[p] == 0xFF and data[p + 1] in 0xD0'u8 .. 0xD7'u8:
      at = p + 2
      break
  result = data[0 ..< at]
  for _ in 1 .. 8:
    result.add [0xFF'u8, 0]
  result.add data[at .. ^1]

func joined(
    head: seq[byte], parts: openArray[seq[byte]], codes: openArray[int]
): seq[byte] =
  ## A stream of these intervals, `codes[i]` being the marker before part `i + 1`.
  result = head
  for i, part in parts:
    if i > 0:
      result.add marker(codes[i - 1])
    result.add part
  result.add marker(0xD9)

proc emptied(data: seq[byte]) =
  ## Each interval of a stream of one scan without its data, one at a time.
  let start = scanSpans(data)[0].hdrEnd
  let parts = splitData(data.toOpenArray(start, data.high))
  let codes = toSeq(1 ..< parts.len).mapIt(0xD0 + ((it - 1) and 7))
  doAssert joined(data[0 ..< start], parts, codes) == data
  for i in 0 ..< parts.len:
    var left = parts
    left[i].setLen(0)
    # the last interval ends with the data of the picture
    let status = if i == parts.high: jsTruncated else: jsDamaged
    check(joined(data[0 ..< start], left, codes), status, "interval " & $i & " emptied")

proc jump() =
  ## Four MCUs across and an interval of four. The data end in MCU 2, and RST2 stands where
  ## RST0 was due: the scan goes on at MCU 12, over two whole rows.
  const (Cols, Rows) = (4, 8)
  var rng = Lcg(s: Seed)
  let pixels = newSeqWith(Cols * Rows * 64, byte(rng.next() and 255))
  var data: seq[byte] = @[]
  let opts = JpegEncodeOptions(layout: jlGrey, restartInterval: Cols)
  doAssert encodeJpeg(pixels, Cols * 8, Rows * 8, data, opts) == jsOk
  let head = data[0 ..< scanSpans(data)[0].hdrEnd]
  var parts = splitData(data.toOpenArray(head.len, data.high))
  # two MCUs of noise are about half the bytes of four; take the first cut behind them
  let full = parts[0]
  parts.delete(1 .. 2)
  let codes = toSeq(3 ..< Rows).mapIt(0xD0 + ((it - 1) and 7))
  var found = false
  for size in 0 ..< full.len:
    parts[0] = full[0 ..< size]
    let stream = joined(head, parts, codes)
    var d = start(stream, Stored)
    var scan: SequentialScan
    doAssert parseSequentialScan(d, stream, scan) == jsOk
    var cursor = startScan(d, scan)
    doAssert not decodeUntil(d, stream, cursor, 2)
    if cursor.m == 2:
      found = true
      doAssert not decodeUntil(d, stream, cursor, 3)
      doAssert cursor.m == 12, "jump: at MCU " & $cursor.m
      let stopped = cursor
      for limit in [-1, 0, 3, 4, 8, 12]:
        doAssert not decodeUntil(d, stream, cursor, limit)
        doAssert cursor == stopped, "jump: limit " & $limit & " moved the cursor"
      doAssert d.states[0] == @[good, good] & newSeqWith(30, missing)
      doAssert not decodeUntil(d, stream, cursor, 13)
      doAssert cursor.m == 13, "jump: then at MCU " & $cursor.m
      doAssert decodeUntil(d, stream, cursor, Cols * Rows)
      doAssert cursor.fault == jsDamaged
      doAssert d.states[0] ==
        @[good, good] & newSeqWith(10, missing) & newSeqWith(20, good)
      check(stream, jsDamaged, "jump")
      break
  doAssert found, "jump: no cut inside MCU 2"

proc pastTheEnd() =
  ## Seven MCUs and an interval of four: a limit in the interval's missing part.
  const Cols = 7
  var data: seq[byte] = @[]
  let opts = JpegEncodeOptions(layout: jlGrey, restartInterval: 4)
  doAssert encodeJpeg(newSeq[byte](Cols * 64), Cols * 8, 8, data, opts) == jsOk
  var d = start(data, Stored)
  var scan: SequentialScan
  doAssert parseSequentialScan(d, data, scan) == jsOk
  var cursor = startScan(d, scan)
  for limit in [Cols + 1, high(int)]:
    doAssert decodeUntil(d, data, cursor, limit)
    doAssert cursor.m == Cols, "past the end: at MCU " & $cursor.m
    doAssert cursor.fault == jsOk, "past the end: " & $cursor.fault

proc main*() =
  ## Decodes sound and damaged streams in pieces.
  pastTheEnd()
  for f in fixtures():
    if not isProgressive(f.name):
      check(fixture(f.name), jsOk, f.name)
  for name in Damaged:
    let data = fixture(name)
    for i, span in scanSpans(data):
      let note = name & ", scan " & $(i + 1)
      let bad = withBadCode(data, span)
      check(bad, jsDamaged, note & ", bad code")
      check(bad[0 ..< span.stop], jsDamaged, note & ", bad code, then cut")
      let middle = (span.hdrEnd + span.stop) div 2
      check(data[0 ..< middle], jsTruncated, note & ", cut")
  emptied(fixture("ycc420_64x48_rst2"))
  emptied(fixture("grey_64x48_rst3"))
  jump()

when isMainModule:
  main()
