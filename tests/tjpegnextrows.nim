## Reading a picture a few rows at a time: `startRows` and `nextRows` give the rows, the
## status and the counts of one `decodeJpeg` call, however the rows are divided.
## The checks of every call are in `utils/rowread`.
##
## Seen to fail, each with one part broken. The calls: rows without a picture ("division by
## zero"), or after a refusal; the length of the data not compared, shared memory not looked
## for ("jsOk" for `jsRowState`); a buffer below one row let through ("jsOk"), or refused
## behind the last row ("the end was lost"); rows asked for past the last (it hangs); the
## bytes of the buffer taken for those written; all rows held for every picture ("row of
## MCUs 0"). The driver: a progressive scan header not looked at ("jsOk, not jsBadScan");
## the scans decoded twice; an MCU row taken before the last was written, or rows ready but
## past the buffer taken for written ("the picture did not go on"); what the scans of the
## picture before had sent not forgotten; the verdict left out ("jsOk, not jsTruncated"). The
## output: the place of a row counted from the top of the picture, or with `bottomUp` from
## its end ("a wrong row").
## Run it also with `-d:jpegChecked` and `-d:danger`.

import std/[algorithm, assertions, importutils, os, sequtils]
import nimJPEGio
import nimJPEGio/[decoderstate, rowreader]
import utils/[jpegread, rowread, samplings]

privateAccess(JpegDecoder)
privateAccess(JpegRows)

const Seed = 20261228'u64

let noTables = JpegTables()
var shared: JpegRows
  ## one object for most of the pictures, so that a row left over shows

# ------------------------------------------------------------------ whole pictures

func variant(
    info: JpegInfo, scale: JpegScale, output: JpegOutput, n: int
): JpegOptions =
  ## Options that change stride, order and filter with `n`.
  result = JpegOptions(
    scale: scale,
    output: output,
    fancy: (n and 4) == 0,
    bottomUp: (n and 1) != 0,
    fill: 0x33,
    fillAlpha: 0x77,
  )
  if (n and 2) != 0:
    result.stride = outputWidth(info, scale) * outputChannels(info, output) + 5

proc check(data: openArray[byte], opts: JpegOptions, note: string): JpegStatus =
  ## Every division into batches. Returns the status of the picture.
  let whole = wholePicture(data, noTables, opts)
  var rng = Lcg(s: Seed + uint64(data.len))
  let random = newSeqWith(9, rng.next() mod 11 + 1)
  let all = max(1, outputHeight(whole.result.info, opts.scale))
  for batches in [@[1], @[2], @[7], @[16], @[all], @[all + 3], random]:
    let where = note & " " & $opts & ", batches " & $batches
    shared.checkByRows(data, noTables, opts, whole, batches, where)
    if whole.result.written > 0:
      let ring =
        not whole.result.info.progressive and
        int(data.scanBody(0)[0]) == whole.result.info.components
      let held = shared.dec.mcuRows.count
      if ring:
        doAssert held in 1 .. 2, where & ": " & $held & " MCU rows held"
      else:
        doAssert held == shared.dec.mcusY, where & ": " & $held & " MCU rows held"
  result = whole.result.status

proc everyFixture() =
  ## Every file, scale and output, with each stride, order and filter in turn.
  var paths: seq[string] = @[]
  for folder in [Dir, Dir / "twocomp"]:
    for path in walkFiles(folder / "*.jpg"):
      paths.add path
  paths.sort()
  doAssert paths.len > 80
  var read = 0
  for i, path in paths:
    let data = readBytes(path)
    let info = peekJpeg(data).info
    var n = i
    for scale in JpegScale:
      for output in JpegOutput:
        if outputChannels(info, output) > 0:
          read += ord(check(data, info.variant(scale, output, n), path) == jsOk)
          inc n
  doAssert read > 100, $read & " sound pictures"

proc cuts() =
  ## At every byte of small files, sequential and progressive.
  for name in ["ycc420_7x5_q75", "enc_grey_h2v2_20x20", "progressive_420_19x5"]:
    let data = fixture(name)
    let info = peekJpeg(data).info
    for size in 0 .. data.len:
      let opts = info.variant(JpegScale(size mod 3), joRgba, size div 3)
      discard check(data.toOpenArray(0, size - 1), opts, name & " cut to " & $size)

proc damaged() =
  ## Nine MCU rows of three MCUs, with and without restart markers.
  var rng = Lcg(s: Seed)
  var turn = 0
  for (name, sampling) in Samplings:
    let (hMax, vMax) = sampling.maxima
    for interval in [0, 2, 3]:
      let data = stream(sampling, 24 * hMax - 5, 72 * vMax - 3, interval, rng)
      let info = peekJpeg(data).info
      var streams = @[("bad code", data.withBadCode), ("cut", data.cut)]
      if interval > 0:
        streams.add ("two gone", data.withoutIntervals(1, 2))
      for (what, bad) in streams:
        for scale in [jscFull, JpegScale(1 + turn mod 3)]:
          let opts = info.variant(scale, joStored, turn)
          let note = name & ", interval " & $interval & ", " & what
          let status = check(bad, opts, note)
          doAssert status in {jsDamaged, jsTruncated} or
            (interval > 0 and what == "bad code"), # it can fall into left over bits
            note & ": " & $status
          inc turn

# ------------------------------------------------------------------ call by call

proc batch(
    rows: var JpegRows, data: openArray[byte], size: int
): tuple[result: JpegResult, bytes: seq[byte]] =
  ## One call with a buffer of `size` bytes, of which only those written are kept.
  result.bytes = newSeq[byte](size)
  result.result = rows.nextRows(data, result.bytes)
  result.bytes.setLen(result.result.written)

proc finish(rows: var JpegRows, data: openArray[byte], whole: Whole, done: int) =
  ## The rest of a packed picture, of which `done` bytes were read.
  let (last, bytes) = rows.batch(data, whole.pixels.len + 1)
  doAssert last.status == whole.result.status and bytes == whole.pixels[done .. ^1],
    "the picture did not go on"

proc onePicture(name: string): tuple[data: seq[byte], whole: Whole, rowBytes: int] =
  let data = fixture(name)
  let whole = wholePicture(data, noTables, JpegOptions())
  doAssert whole.result.ok
  (data, whole, whole.result.info.width * 3)

const BothStores = ["ycc420_64x48_q75", "enc_420_nonint_35x19", "progressive_64x48"]
  ## Read through a ring, and with all rows held: several scans, and progressive.

proc notStarted() =
  ## No picture yet, and none after a refusal, even where one was read before.
  let (data, whole, _) = onePicture(BothStores[0])
  var rows: JpegRows
  var buf = newSeqWith(whole.pixels.len, 0x5A'u8)
  proc refused(rows: var JpegRows, note: string) =
    for bytes in [data, @[]]:
      doAssert rows.nextRows(bytes, buf) == JpegResult(status: jsRowState), note
    doAssert buf.allIt(it == 0x5A), note & ": written"

  rows.refused("before startRows")
  for (bad, status) in {
    @[]: jsNotJpeg,
    data[0 ..< 20]: jsNoFrame,
    data.replaceScanHeader(0, [3'u8, 1, 0, 2, 0x11, 3, 0x33, 0, 63, 0]): jsMissingTable,
    fixture("progressive_64x48").replaceScanHeader(0, [1'u8, 1, 0, 0, 1, 0]): jsBadScan,
  }:
    doAssert rows.startRows(data).ok
    discard rows.batch(data, 1000)
    let r = rows.startRows(bad)
    doAssert r.status == status and r.written == 0, $r.status & ", not " & $status
    rows.refused("after " & $status)
  let small = JpegOptions(maxSamples: whole.pixels.len - 1)
  doAssert rows.startRows(data, small).status == jsTooLarge, "the limit counts rows"
  rows.refused("too large")
  doAssert rows.startRows(data, JpegOptions(stride: 191)).status == jsBadSize
  rows.refused("short stride")
  doAssert rows.startRows(data).ok
  rows.finish(data, whole, 0)

proc otherLength() =
  ## `data` that is shorter or longer: before the first row, between two, and at the end.
  for i in 0 .. BothStores.high:
    let name = BothStores[i]
    let (data, whole, rowBytes) = onePicture(name)
    var rows: JpegRows
    var buf = newSeqWith(whole.pixels.len, 0x5A'u8)
    proc refused(rows: var JpegRows, mcus: int) =
      for other in [data[0 .. ^2], data & 0'u8, @[]]:
        let r = rows.nextRows(other, buf)
        doAssert r.status == jsRowState and r.written == 0, name & ": " & $r.status
        doAssert r.mcus == mcus and r.mcusTotal == whole.result.mcusTotal, name
        doAssert buf.allIt(it == 0x5A), name & ": written"

    doAssert rows.startRows(data).ok
    rows.refused(0)
    let (first, bytes) = rows.batch(data, 5 * rowBytes)
    doAssert first.ok and bytes == whole.pixels[0 ..< 5 * rowBytes]
    rows.refused(first.mcus)
    rows.finish(data, whole, 5 * rowBytes)
    rows.refused(whole.result.mcus)
    doAssert rows.batch(data, 0).result.status == jsOk, name & ": the end was lost"

proc sharedMemory() =
  ## A buffer that begins or ends inside the data, or lies around it. One that only touches
  ## it is taken.
  for name in BothStores:
    let (data, whole, rowBytes) = onePicture(name)
    let size = 3 * rowBytes
    let at = size + 8
    var memory = newSeqWith(at + data.len + size + 8, 0x5A'u8)
    for i, b in data:
      memory[at + i] = b
    let before = memory
    var rows: JpegRows
    doAssert rows.startRows(memory.toOpenArray(at, at + data.high)).ok
    var done = 0
    for (first, last, allowed) in [
      (at - size + 1, at, false),
      (at + data.high, at + data.high + size, false),
      (at + 5, at + 5 + size, false),
      (0, memory.high, false),
      (at - size, at - 1, true),
      (at + data.len, at + data.len + size - 1, true),
    ]:
      let r = rows.nextRows(
        memory.toOpenArray(at, at + data.high), memory.toOpenArray(first, last)
      )
      let where = name & ", bytes " & $(first - at) & " to " & $(last - at)
      if allowed:
        doAssert r.ok and r.written == size, where & ": " & $r.status
        doAssert memory[first .. last] == whole.pixels[done ..< done + size], where
        done += size
      else:
        doAssert r.status == jsRowState and r.written == 0, where & ": " & $r.status
        doAssert memory == before, where & ": written"
    rows.finish(data, whole, done)

proc shortBuffer() =
  ## Less than a row. The next, longer buffer gets the row, and at the end none is needed.
  for name in BothStores:
    let (data, whole, rowBytes) = onePicture(name)
    for stride in [0, rowBytes + 9, high(int)]:
      var rows: JpegRows
      doAssert rows.startRows(data, JpegOptions(stride: stride)).ok
      for y in 0 ..< whole.result.info.height:
        let where = name & ", stride " & $stride & ", row " & $y
        for size in [0, rowBytes - 1]:
          let r = rows.batch(data, size).result
          doAssert r.status == jsBufferSize and r.written == 0, where & ": " & $r.status
        let (r, bytes) = rows.batch(data, rowBytes)
        doAssert r.ok and bytes == whole.pixels[y * rowBytes ..< (y + 1) * rowBytes],
          where
      let r = rows.batch(data, rowBytes - 1).result
      doAssert r.ok and r.written == 0, name & ": " & $r.status & " behind the last row"

proc firstFault() =
  ## The fault is in the status from the call that meets it: with a ring when its row is
  ## decoded, else with the first rows. `startRows` has read no scan.
  var rng = Lcg(s: Seed)
  let data = stream(@[(1, 1)], 40, 48, 5, rng).withoutIntervals(2, 2)
  var rows: JpegRows
  doAssert rows.startRows(data, JpegOptions(output: joGrey)).ok
  # Good MCUs in the six rows of five. The third is lost, as the marker behind the second
  # tells.
  for i, (status, mcus) in [
    (jsOk, 5),
    (jsDamaged, 10),
    (jsDamaged, 10),
    (jsDamaged, 15),
    (jsDamaged, 20),
    (jsDamaged, 25),
    (jsDamaged, 25),
  ]:
    let r = rows.batch(data, 8 * 40).result
    doAssert (r.status, r.mcus) == (status, mcus),
      "row of MCUs " & $i & ": " & $r.status & ", " & $r.mcus & " good"
    doAssert r.written == (if i < 6: 320 else: 0)
  # A call that is refused shows its own status, and the fault is there again after it.
  doAssert rows.batch(data[1 .. ^1], 9).result.status == jsRowState
  doAssert rows.batch(data, 9).result.status == jsDamaged

  let progressive = fixture("progressive_64x48")
  let cut = progressive[0 ..< progressive.len - 20]
  doAssert rows.startRows(cut).ok, "a fault of the scans at the start"
  doAssert rows.batch(cut, 64 * 3).result.status == jsTruncated

proc lateVerdict() =
  ## The first of three scans, whole, and an end of image. No scan has a fault: only the
  ## count of all rows tells that something is missing.
  let data = fixture("enc_420_nonint_35x19").upToScan(1)
  var rows: JpegRows
  doAssert rows.startRows(data).ok
  for status in [jsOk, jsTruncated]:
    let r = rows.batch(data, 10 * 35 * 3).result
    doAssert r.status == status and r.mcus == 0, $r.status & ", not " & $status
  doAssert rows.batch(data, 0).result.status == jsTruncated

proc movedData() =
  ## The data at another address in every call, and its old place overwritten.
  for name in BothStores:
    let (data, whole, rowBytes) = onePicture(name)
    var rows: JpegRows
    var place = data
    doAssert rows.startRows(place).ok
    for y in 0 ..< whole.result.info.height:
      var next = data
      doAssert addr(next[0]) != addr(place[0])
      for b in place.mitems:
        b = 0xD9
      let (r, bytes) = rows.batch(next, rowBytes)
      doAssert r.ok and bytes == whole.pixels[y * rowBytes ..< (y + 1) * rowBytes],
        name & ", row " & $y
      place = move(next)

proc otherBytes() =
  ## Other bytes of the same length break the agreement: the rows still come, all of them,
  ## and nothing is read or written out of bounds (`-d:jpegChecked`, `nim asan`).
  var rng = Lcg(s: Seed)
  for name in BothStores:
    let (data, whole, rowBytes) = onePicture(name)
    let scan = data.scanSpans[0]
    for turn in 1 .. 60:
      var rows: JpegRows
      doAssert rows.startRows(data).ok
      let early = rows.batch(data, turn mod 3 * rowBytes).result.written
      var other = data
      let first = if turn mod 2 == 0: scan.start else: scan.hdrEnd
      for i in first ..< other.len:
        if rng.next() mod (turn mod 5 + 1) == 0:
          other[i] = byte(rng.next() and 255)
      let r = rows.batch(other, whole.pixels.len).result
      doAssert early + r.written == whole.pixels.len, name & ": rows missing"
      doAssert r.mcus <= r.mcusTotal

# ------------------------------------------------------------------ the object

proc usedAgain() =
  ## A large, a small and a progressive picture in turn, twice, each also given up half way.
  var rng = Lcg(s: Seed)
  let large = stream(@[(2, 2), (1, 1), (1, 1)], 160, 200, 0, rng)
  var rows: JpegRows
  for turn in 1 .. 2:
    for (note, data, held, planes) in [
      ("large", large, 2, 2 * 10 * 384),
      ("small", fixture("ycc444_7x5_q75"), 1, 192),
      ("progressive", fixture("progressive_64x48"), 3, 4 * 3 * 384),
      ("several scans", fixture("enc_420_nonint_35x19"), 2, 3 * 2 * 384),
    ]:
      let opts = JpegOptions()
      let whole = wholePicture(data, noTables, opts)
      rows.checkByRows(data, noTables, opts, whole, [3], note & ", turn " & $turn)
      var used = 0
      for plane in rows.dec.planes:
        used += plane.len
      doAssert (rows.dec.mcuRows.count, used) == (held, planes),
        note & ": " & $rows.dec.mcuRows.count & " MCU rows, " & $used & " bytes"
      doAssert rows.startRows(data).ok
      discard rows.batch(data, whole.pixels.len div 2)

proc smallStore() =
  ## 4000 by 3000 pixels, row by row: from the start to the end the object holds two MCU
  ## rows, and takes less memory than one part in a hundred of the pixels.
  var data = fixture("ycc420_64x48_q75")
  let frame = data.sofAt
  for (at, axis) in [(frame + 5, 3000), (frame + 7, 4000)]:
    data[at] = byte(axis shr 8)
    data[at + 1] = byte(axis and 255)
  var strip = newSeq[byte](40 * 4000 * 3)
  let before = getOccupiedMem()
  var rows: JpegRows
  doAssert rows.startRows(data).ok
  var written = 0
  while true:
    let part = rows.nextRows(data, strip)
    if part.written == 0:
      doAssert part.status == jsTruncated
      break
    written += part.written
    doAssert rows.dec.mcuRows.count == 2
    doAssert rows.dec.planes.mapIt(it.len) == [250 * 512, 250 * 128, 250 * 128, 0]
  doAssert written == 4000 * 3000 * 3
  when not defined(useMalloc):
    let taken = getOccupiedMem() - before
    doAssert taken < 4000 * 3000 * 3 div 100, $taken & " bytes taken"

proc withTables() =
  ## Tables of another stream, which `rows` keeps: the caller's are gone at the first row.
  for name in ["ycc420_64x48_rst2", "ycc422_17x33_q75", "enc_two_scans_33x20"]:
    let (tables, image) = splitTables(fixture(name))
    var given: JpegTables
    doAssert readJpegTables(tables, given) == jsOk
    let whole = wholePicture(image, given, JpegOptions())
    doAssert whole.result.ok and whole.pixels == decodeJpeg(fixture(name)).pixels
    shared.checkByRows(image, given, JpegOptions(), whole, [5], name)
    var rows: JpegRows
    doAssert rows.startRows(image, given).ok
    given = JpegTables()
    rows.finish(image, whole, 0)
    doAssert rows.startRows(image).status == jsMissingTable, name & ": old tables"

proc callsRaiseNothing() {.raises: [].} =
  var rows = JpegRows()
  var dst: array[3, byte]
  doAssert rows.startRows([0xFF'u8, 0xD8]).status == jsNoFrame
  doAssert rows.nextRows([0xFF'u8, 0xD8], dst).status == jsRowState

when isMainModule:
  callsRaiseNothing()
  notStarted()
  otherLength()
  sharedMemory()
  shortBuffer()
  firstFault()
  lateVerdict()
  movedData()
  otherBytes()
  usedAgain()
  smallStore()
  withTables()
  cuts()
  damaged()
  everyFixture()
