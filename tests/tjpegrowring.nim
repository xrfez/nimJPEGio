## A sequential picture whose first scan holds every component is decoded with one or two
## MCU rows in memory. It gives what a store of all rows gives, which a private switch still
## forces: the same bytes, those between the rows included, `status`, `mcus`, `written` and
## `info`. The same decoders are used throughout, so a row left over from before would show.
##
## Seen to fail, each with one part broken. The choice: a picture of several scans read
## through the ring ("enc_two_scans_33x20"), overlapping memory not looked for ("2 MCU rows
## held"), or found where two views only touch ("0 .. 4 and 5 .. 9"), an empty view looked
## into ("the container is empty"), a store made before the header is accepted ("a store was
## made"), one row where two are needed ("picture.pixels == want"), two where one is enough
## or the picture has one ("2 MCU rows held, not 1"), the switch left out. The driver: a row
## not taken, or the scan stopped a row early ("picture.pixels == want"), the scan's fault
## not kept, good MCUs of the last row alone ("got == want"), missing ones of the last row
## alone ("row 2: missing"), none at all ("status"), the count not compared with the total
## ("jsDamaged"), rows written before a scan started ("division by zero"). A closure in the
## rows beside a missing MCU ("allocCount: 36").
## Run it also with `-d:jpegChecked`.

import std/[assertions, importutils, os, sequtils]
import nimJPEGio
import nimJPEGio/decoderstate
import nimJPEGio/output
import nimJPEGio/decoder {.all.}
import utils/[jpegread, samplings]

privateAccess(JpegDecoder)
privateAccess(PictureRows)

const
  Seed = 20261227'u64
  Blank = 0x5A'u8 ## what the output holds before a decode

var ring, whole: JpegDecoder

# ------------------------------------------------------------------ the two stores

func rowsNeeded(info: JpegInfo, opts: JpegOptions): int =
  ## How many MCU rows the picture needs at once, from the sampling factors alone: two when
  ## a component is enlarged to twice its height with the triangle filter.
  result = 1
  var hMax, vMax = 0
  for i in 0 ..< info.components:
    hMax = max(hMax, info.hSamp[i])
    vMax = max(vMax, info.vSamp[i])
  if opts.fancy and opts.scale != jscEighth:
    for i in 0 ..< info.components:
      let (h, v) = (info.hSamp[i], info.vSamp[i])
      let halved = 2 * h == hMax and 2 * v == vMax
      let width = (info.width * h + hMax - 1) div hMax # at full size
      # At a reduced scale a component halved both ways is transformed to its full size.
      if 2 * v == vMax and
          (h == hMax or (halved and opts.scale == jscFull and width > 2)):
        result = 2
  result = min(result, (info.height - 1) div (8 * vMax) + 1)

func isRing(data: openArray[byte], info: JpegInfo): bool =
  ## Whether the first scan of a sequential picture holds every component.
  not info.progressive and int(data.scanBody(0)[0]) == info.components

proc check(data: openArray[byte], opts: JpegOptions, note: string): JpegStatus =
  ## Decodes with both stores and returns the status.
  let peeked = peekJpeg(data, opts)
  let size =
    if peeked.ok:
      outputSize(peeked.info, opts)
    else:
      1
  var got, want = newSeqWith(size + 3, Blank)
  let r = decodeJpeg(ring, data, got, opts)
  let expected = decodeImpl(whole, data, JpegTables(), want, opts, wholeStore = true)
  let where = note & " " & $opts
  doAssert r == expected, where & ":\n" & $r & "\nnot\n" & $expected
  doAssert got == want, where & ": picture differs"
  if r.written > 0:
    let rows =
      if data.isRing(r.info):
        rowsNeeded(r.info, opts)
      else:
        whole.mcusY
    doAssert ring.mcuRows.count == rows,
      where & ": " & $ring.mcuRows.count & " MCU rows held, not " & $rows
    doAssert whole.mcuRows.count == whole.mcusY, where & ": the switch does nothing"
  result = r.status

func variant(info: JpegInfo, n: int): JpegOptions =
  ## One of the combinations of scale, filter, output, stride and order, the `n`-th. All of
  ## them come up in `Variants` calls.
  let outputs =
    case info.components
    of 2:
      @[joStored, joGrey, joStored]
    of 4:
      @[joStored, joCmyk, joRgba]
    else:
      @[joStored, joRgba, joBgr]
  result = JpegOptions(
    scale: JpegScale(n and 3),
    fancy: (n and 4) == 0,
    bottomUp: (n and 8) != 0,
    output: outputs[(n shr 5) mod 3],
    fill: 0x33,
    fillAlpha: 0x77,
  )
  if (n and 16) != 0:
    result.stride =
      outputWidth(info, result.scale) * outputChannels(info, result.output) + 5

const Variants = 96

proc checkAll(data: openArray[byte], status: JpegStatus, note: string) =
  ## Every combination.
  let info = peekJpeg(data).info
  for n in 0 ..< Variants:
    doAssert check(data, info.variant(n), note) == status, note & ": status"

# ------------------------------------------------------------------ sound and cut

proc sound() =
  for f in fixtures():
    if not isProgressive(f.name):
      checkAll(fixture(f.name), jsOk, f.name)
  var rng = Lcg(s: Seed)
  for (name, sampling) in Samplings:
    let (hMax, vMax) = sampling.maxima
    for height in [8 * vMax - 1, 16 * vMax, 32 * vMax + 1]:
      let data = stream(sampling, 24 * hMax - 5, height, 0, rng)
      checkAll(data, jsOk, name & " x " & $height)

proc cuts() =
  ## At every byte of three small files, and at 200 places of larger ones. With them all, a
  ## cut at each place meets another combination, and each combination many cuts.
  for name in ["ycc420_7x5_q75", "enc_420_inter_35x19", "enc_grey_h2v2_20x20"]:
    let data = fixture(name)
    let info = peekJpeg(data).info
    for size in 0 .. data.len:
      for n in 0 .. 7: # every scale, smooth and plain
        let opts = info.variant(n + 8 * (size mod 12))
        discard check(data.toOpenArray(0, size - 1), opts, name & " cut to " & $size)
  for name in [
    "ycc420_64x48_q95", "ycc420_64x48_rst2", "ycc422_64x48_q75", "ycc444_33x17_rstrow",
    "enc_v4_sampling_9x41", "enc_odd_sampling_40x27", "cmyk_32x24_q90",
    "grey_64x48_rst3",
  ]:
    let data = fixture(name)
    let info = peekJpeg(data).info
    let first = data.scanSpans[0].start
    for i in 0 ..< 200:
      let size = first + (data.len - first) * i div 200
      for n in [i, i + 37]:
        discard check(
          data.toOpenArray(0, size - 1),
          info.variant(n mod Variants),
          name & " cut to " & $size,
        )

# ------------------------------------------------------------------ damage

var turn = 0 ## which combinations the next stream of `checkSome` meets

proc checkSome(data: openArray[byte], statuses: set[JpegStatus], note: string) =
  ## Every scale, smooth and plain, from the top and from the bottom. Output and stride
  ## change from one stream to the next.
  let info = peekJpeg(data).info
  for n in 0 .. 15:
    let status = check(data, info.variant(n + 16 * (turn mod 6)), note)
    doAssert status in statuses, note & ": " & $status
  inc turn

proc damaged() =
  ## Nine MCU rows of three MCUs. A bad code, and with restart markers after less than a row,
  ## one row and two rows: a marker lost, two swapped, an interval emptied, one gone with
  ## its marker and two gone, over which the scan jumps. A bad code in the last bits of an
  ## interval is not seen: they are left over.
  var rng = Lcg(s: Seed)
  for (name, sampling) in Samplings:
    let (hMax, vMax) = sampling.maxima
    let (width, height) = (24 * hMax - 5, 72 * vMax - 3)
    let row =
      if sampling.len > 1:
        3
      else:
        3 * hMax * vMax
    checkSome(stream(sampling, width, height, 0, rng).withBadCode, {jsDamaged}, name)
    for interval in [2, row, 2 * row]:
      let data = stream(sampling, width, height, interval, rng)
      let start = data.scanSpans[0].hdrEnd
      let head = data[0 ..< start]
      let parts = splitData(data.toOpenArray(start, data.high))
      let codes = toSeq(1 ..< parts.len).mapIt(0xD0 + ((it - 1) and 7))
      let note = name & ", interval " & $interval
      checkSome(data.withBadCode, {jsDamaged, jsOk}, note & ", bad code")
      checkSome(data.withoutIntervals(1, 1), {jsDamaged}, note & ", one gone")
      checkSome(data.withoutIntervals(1, 2), {jsDamaged}, note & ", two gone")
      var swapped = codes
      swap(swapped[1], swapped[2])
      checkSome(joined(head, parts, swapped), {jsDamaged}, note & ", swapped")
      var fused = parts
      fused[1].add parts[2]
      fused.delete(2)
      let left = codes[0 .. 0] & codes[2 .. ^1]
      checkSome(joined(head, fused, left), {jsDamaged}, note & ", marker lost")
      for i in [0, parts.len div 2, parts.high]:
        var emptied = parts
        emptied[i].setLen(0)
        # the last interval ends with the data of the picture
        let status =
          if i == parts.high:
            {jsTruncated}
          else:
            {jsDamaged}
        checkSome(joined(head, emptied, codes), status, note & ", emptied " & $i)

proc refusedHeader() =
  ## A first scan that is refused: no store is made and nothing is written.
  let data = fixture("ycc420_64x48_q75")
  for (body, status) in {
    @[3'u8, 1, 0, 2, 0x11, 9, 0x11, 0, 63, 0]: jsBadScan, # a component not in the frame
    @[3'u8, 1, 0, 2, 0x11, 3, 0x33, 0, 63, 0]: jsMissingTable,
    @[4'u8, 1, 0, 2, 0x11, 3, 0x11, 0, 63, 0]: jsBadScan,
  }:
    let bad = data.replaceScanHeader(0, body)
    let note = "scan header " & $body
    var dec: JpegDecoder
    var pixels = newSeqWith(outputSize(peekJpeg(bad).info, JpegOptions()), Blank)
    let r = decodeJpeg(dec, bad, pixels)
    doAssert r.status == status and r.written == 0 and r.mcus == 0 and r.mcusTotal == 12,
      note & ": " & $r
    doAssert pixels.allIt(it == Blank), note & ": written"
    doAssert dec.planes[0].len == 0, note & ": a store was made"
    doAssert check(bad, JpegOptions(), note) == status

proc missingScans() =
  ## A picture of three scans that ends after the first or the second, with an end of image:
  ## no scan has a fault, and no MCU has all its components.
  for name in ["enc_420_nonint_35x19", "enc_nonint_rst_32x24"]:
    for scans in 1 .. 2:
      checkAll(fixture(name).upToScan(scans), jsTruncated, name & " to scan " & $scans)

# ------------------------------------------------------------------ row by row

proc rowByRow() =
  ## The driver one MCU row at a time, over a picture whose second interval is gone: what is
  ## counted, what is ready, and that a row written stays as it is.
  const (Across, Rows) = (5, 6)
  var rng = Lcg(s: Seed)
  let data = stream(@[(2, 2), (1, 1), (1, 1)], 16 * Across, 16 * Rows, Across, rng)
    .withoutIntervals(1, 1)
  let opts = JpegOptions()
  let (expected, pixels) = decode(data, opts, 16 * Across * 16 * Rows * 3)
  var dec: JpegDecoder
  reset(dec, JpegTables(), opts)
  dec.pos = 2
  var picture = PictureRows(status: admitPicture(dec, data, pixels.len))
  startPicture(dec, data, false, picture)
  doAssert dec.started and picture.ring
  var got = newSeqWith(pixels.len, Blank)
  var written = 0
  for row in 0 ..< Rows:
    readyMcuRow(dec, data, picture)
    let where = "row " & $row
    doAssert picture.judged == row + 1
    doAssert picture.ready == (if row == Rows - 1: 16 * Rows
    else: 16 * row + 15), where
    doAssert picture.mcus == Across * (if row == 0: 1 else: row), where & ": counted"
    doAssert picture.anyMissing == (row > 0), where & ": missing"
    emitRows(dec, picture.plan, written, picture.ready, got)
    written = picture.ready
    let size = written * 16 * Across * 3
    doAssert got[0 ..< size] == pixels[0 ..< size], where & ": differs"
    doAssert got[size .. ^1].allIt(it == Blank), where & ": written too early"
  doAssert finalStatus(dec, picture) == expected.status
  # A count that is short makes a picture damaged, also when no scan had a fault.
  doAssert finalStatus(dec, PictureRows(mcus: Across * Rows)) == jsOk
  doAssert finalStatus(dec, PictureRows(mcus: Across * Rows - 1)) == jsDamaged
  doAssert finalStatus(dec, PictureRows(mcus: 0, anyMissing: true)) == jsTruncated

# ------------------------------------------------------------------ the calls

proc everyCall() =
  ## The other ways to the same decode: into a picture, from a file, and with tables.
  for name in ["ycc420_64x48_rst2", "ycc422_17x33_q75", "enc_two_scans_33x20"]:
    let data = fixture(name)
    let size = outputSize(peekJpeg(data).info, JpegOptions())
    var want, got = newSeq[byte](size)
    let expected =
      decodeImpl(whole, data, JpegTables(), want, JpegOptions(), wholeStore = true)
    for picture in [decodeJpeg(data), readJpeg(Dir / name & ".jpg")]:
      doAssert picture.status == expected.status and picture.pixels == want, name
    let (tables, image) = splitTables(data)
    var shared: JpegTables
    doAssert readJpegTables(tables, shared) == jsOk
    doAssert decodeJpeg(ring, image, shared, got).ok and got == want, name & ", tables"
    doAssert ring.mcuRows.count == (
      if name == "enc_two_scans_33x20": 3
      else: rowsNeeded(expected.info, JpegOptions())
    )

proc overlapping() =
  ## One buffer for the stream and the pixels. The picture is written over the stream that
  ## it is decoded from, or beside it. Only the second may be done with a ring.
  var rng = Lcg(s: Seed)
  let data = stream(@[(2, 2), (1, 1), (1, 1)], 80, 16 * 8, 0, rng)
  let opts = JpegOptions(output: joRgb)
  let (expected, pixels) = decode(data, opts, 80 * 128 * 3)
  doAssert data.len < pixels.len
  let far = pixels.len + 16 # where the longer of the two starts, with room on both sides
  let tail = pixels.len - data.len
  for (at, shared) in {
    far - data.len: false, # ends where the pixels start
    far - data.len + 1: true,
    far: true, # they start together
    far + tail div 2: true,
    far + tail: true, # they end together
    far + pixels.len - 1: true,
    far + pixels.len: false, # starts where the pixels end
  }:
    var memory = newSeqWith(3 * far, Blank)
    for i, b in data:
      memory[at + i] = b
    let r = decodeJpeg(
      ring,
      memory.toOpenArray(at, at + data.high),
      memory.toOpenArray(far, far + pixels.high),
      opts,
    )
    let where = "stream at " & $(at - far) & " of the pixels"
    doAssert r == expected, where & ": " & $r
    doAssert memory[far ..< far + pixels.len] == pixels, where & ": picture differs"
    doAssert ring.mcuRows.count == (if shared: 8 else: 2),
      where & ": " & $ring.mcuRows.count & " MCU rows held"

proc sharedMemory() =
  ## Two views that only touch share nothing, and nor does an empty one.
  let bytes = newSeq[byte](10)
  proc share(x, y: Slice[int]): bool =
    overlap(bytes.toOpenArray(x.a, x.b), bytes.toOpenArray(y.a, y.b))

  for (a, b, shared) in [
    (0 .. 4, 5 .. 9, false),
    (0 .. 5, 5 .. 9, true),
    (2 .. 7, 4 .. 5, true),
    (3 .. 3, 3 .. 3, true),
    (0 .. -1, 0 .. 9, false),
  ]:
    doAssert share(a, b) == shared, $a & " and " & $b
    doAssert share(b, a) == shared, $b & " and " & $a

# ------------------------------------------------------------------ memory

func store(d: JpegDecoder): tuple[planes, states, rows, coefficients: int] =
  ## How much the store has in use.
  for i in 0 .. 3:
    result.planes += d.planes[i].len
    result.states += d.states[i].len
    result.coefficients += d.coefs[i].len
  result.rows = d.rowValid.len

proc oneAfterTheOther() =
  ## A decoder that reads a large, a small and a progressive picture in turn, twice.
  var rng = Lcg(s: Seed)
  let large = stream(@[(2, 2), (1, 1), (1, 1)], 160, 200, 0, rng) # 10 by 13 MCUs
  var dec: JpegDecoder
  for turn in 1 .. 2:
    for (note, data, planes, states, rows) in [
      ("large", large, 2 * 10 * 384, 2 * 10 * 6, 2),
      ("small", fixture("ycc444_7x5_q75"), 192, 3, 1),
      ("progressive", fixture("progressive_64x48"), 4 * 3 * 384, 4 * 3 * 6, 3),
      ("several scans", fixture("enc_420_nonint_35x19"), 3 * 2 * 384, 3 * 2 * 6, 2),
    ]:
      let opts = JpegOptions()
      let size = outputSize(peekJpeg(data).info, opts)
      let (expected, pixels) = decode(data, opts, size)
      var got = newSeq[byte](size)
      let where = note & ", turn " & $turn
      doAssert decodeJpeg(dec, data, got) == expected and got == pixels,
        where & ": differs from a decode with a new decoder"
      let used = dec.store
      doAssert (used.planes, used.states, used.rows) == (planes, states, rows),
        where & ": " & $used

proc warmDecoder() =
  ## Once a decoder has read a picture, it reads it again without taking any memory. That
  ## holds for the rows beside a missing MCU too, which are enlarged with more care.
  var rng = Lcg(s: Seed)
  let marked = stream(@[(2, 2), (1, 1), (1, 1)], 80, 16 * 6, 5, rng)
  for (note, data) in {
    "sound": marked,
    "one interval gone": marked.withoutIntervals(1, 1),
    "several scans": fixture("enc_420_nonint_35x19"),
    "progressive": fixture("progressive_64x48"),
  }:
    var dec: JpegDecoder
    var pixels = newSeq[byte](outputSize(peekJpeg(data).info, JpegOptions()))
    let first = decodeJpeg(dec, data, pixels)
    let before = getAllocStats()
    let again = decodeJpeg(dec, data, pixels)
    let taken = getAllocStats() - before
    doAssert again == first
    doAssert $taken == $(before - before), note & ": " & $taken

proc freshDecoder() =
  ## A new decoder takes memory for two MCU rows of a picture of 4000 by 3000 pixels, and for
  ## a few rows of pixels. The stream ends early: the rest of the picture is missing, and
  ## its rows go through the ring all the same.
  var data = fixture("ycc420_64x48_q75")
  let frame = data.sofAt
  for (at, axis) in [(frame + 5, 3000), (frame + 7, 4000)]:
    data[at] = byte(axis shr 8)
    data[at + 1] = byte(axis and 255)
  let opts = JpegOptions(output: joGrey)
  var pixels = newSeq[byte](outputSize(peekJpeg(data).info, opts))
  let before = getOccupiedMem()
  var dec: JpegDecoder
  let r = decodeJpeg(dec, data, pixels, opts)
  let taken = getOccupiedMem() - before
  doAssert r.status == jsTruncated and r.written == pixels.len, $r
  doAssert (dec.mcusX, dec.mcusY) == (250, 188)
  for i, size in [250 * 256 * 2, 250 * 64 * 2, 250 * 64 * 2]:
    doAssert dec.planes[i].len == size and dec.planes[i].capacity < 2 * size,
      "plane " & $i & ": " & $dec.planes[i].capacity & " bytes, not " & $size
  # planes 192,000 bytes, states 3,502, rows 12,024 and what the allocator adds
  when not defined(useMalloc):
    doAssert taken in 200_000 .. 300_000, $taken & " bytes taken"

when isMainModule:
  refusedHeader()
  missingScans()
  rowByRow()
  everyCall()
  sharedMemory()
  overlapping()
  oneAfterTheOther()
  warmDecoder()
  freshDecoder()
  sound()
  cuts()
  damaged()
