## A picture of several scans goes on after damage: a progressive scan at its next restart
## marker, and the decode at the next scan, for progressive pictures and for sequential
## ones with one component to a scan. What was not hit equals the sound decode, and
## status and count are exact, at every scale. Damaged intervals in every scan of the
## script, scans cut without a restart interval, refused headers behind damage, streams
## cut at every scan, and seeded random damage.
##
## Seen to fail, each with one part of the decoder broken: the decode ended with the
## damaged scan ("empty 0 of scan 0: MCU 3 differs"); predictors kept across a restart
## (the same); an end-of-band run kept across one ("empty 35 of scan 2: MCU 108 differs");
## an MCU whose code no table has taken for a good one ("bad code 0 of scan 0: jsOk"), or
## one made of bits behind the end of the data ("empty 0 of scan 0: jsOk"); a later fault
## of the scan put in place of the first ("two in a scan: jsTruncated"), or what a later
## scan says ("empty 0 of scan 1: jsOk"); the decode going on behind a refused header
## ("header 2 way 0: a scan behind it was read"); reading on behind the last scan ("and
## more: jsBadMarker").
## Run it also with `-d:jpegChecked` and `-d:danger`.

import std/[assertions, sequtils]
import nimJPEGio
import utils/jpegread

const
  Width = 150 ## neither side fills whole MCUs, so a scan of one component is narrower
  Height = 86
  Interval = 3 ## MCUs of a scan between its restart markers
  Fill = 0x55'u8
  Plain = JpegOptions(output: joRgb, fill: Fill, fancy: false)

type
  Source = object
    name: string
    stream: seq[byte]
    info: JpegInfo
    side: int ## pixels along one side of an MCU
    cols, rows: int ## MCUs of the frame
    scans: seq[Scan]
    sound: array[JpegScale, seq[byte]]

  Hits = seq[bool] ## one for each MCU of the frame

func options(scale: JpegScale): JpegOptions =
  result = Plain
  result.scale = scale

proc initSource(name: string, stream: seq[byte]): Source =
  result = Source(name: name, stream: stream, info: peekJpeg(stream).info)
  let info = result.info
  result.side = 8 * max(info.hSamp)
  doAssert max(info.vSamp) == max(info.hSamp)
  result.cols = (info.width + result.side - 1) div result.side
  result.rows = (info.height + result.side - 1) div result.side
  result.scans = scanSpans(stream)
  for scale in JpegScale:
    let (r, pixels) = decodeFull(stream, options(scale))
    doAssert r.ok and r.mcus == result.cols * result.rows, name & ": sound decode"
    result.sound[scale] = pixels

proc progressive(grey: bool, interval: int): Source =
  ## A noisy picture in the encoder's default script.
  let comps = if grey: 1 else: 3
  var rng = Lcg(s: 11)
  var pixels = newSeq[byte](Width * Height * comps)
  for i, p in pixels.mpairs:
    let (x, y) = (i div comps mod Width, i div (Width * comps))
    let flat = x div 24 mod 2 == 0 # gives runs of blocks that end early
    p = byte((x * 2 + y * 3 + (if flat: 0 else: rng.next() mod 70)) and 255)
  var data: seq[byte] = @[]
  let opts = JpegEncodeOptions(
    layout: (if grey: jlGrey else: jlRgb),
    subsampling: jss420,
    progressive: true,
    restartInterval: interval,
  )
  doAssert encodeJpeg(pixels, Width, Height, data, opts) == jsOk
  result = initSource((if grey: "grey" else: "4:2:0") & " / " & $interval, data)
  doAssert result.scans.len == (if grey: 6 else: 10)

func total(s: Source): int =
  s.cols * s.rows

func body(s: Source, scan: int): int =
  ## Where the header of `scan` gives its component count.
  s.scans[scan].start + 4

func isDc(s: Source, scan: int): bool =
  s.stream[s.scans[scan].hdrEnd - 3] == 0

func isFirst(s: Source, scan: int): bool =
  ## Whether the scan sends its coefficients for the first time.
  s.stream[s.scans[scan].hdrEnd - 1] shr 4 == 0

proc hits(s: Source, scan, first, last: int): Hits =
  ## The MCUs of the frame that hold something of the MCUs `first .. last` of `scan`.
  ## In a scan of one component those are its blocks.
  result = newSeq[bool](s.total)
  if s.stream[s.body(scan)] > 1:
    for m in first .. min(last, s.total - 1):
      result[m] = true
  else:
    let c = s.info.ids.find(int(s.stream[s.body(scan) + 1]))
    let (h, v) = (s.info.hSamp[c], s.info.vSamp[c])
    let bw = (s.info.width * h + s.side - 1) div s.side
    let bh = (s.info.height * v + s.side - 1) div s.side
    for b in first .. min(last, bw * bh - 1):
      result[b div bw div v * s.cols + b mod bw div h] = true

proc withData(s: Source, scan: int, data: openArray[byte]): seq[byte] =
  ## The stream with other entropy-coded data in `scan`.
  s.stream[0 ..< s.scans[scan].hdrEnd] & @data & s.stream[s.scans[scan].stop .. ^1]

proc parts(s: Source, scan: int): seq[seq[byte]] =
  ## The data of the scan's intervals.
  splitData(s.stream.toOpenArray(s.scans[scan].hdrEnd, s.stream.high))

proc join(parts: openArray[seq[byte]]): seq[byte] =
  ## The intervals with their restart markers between them.
  for i, part in parts:
    if i > 0:
      result.add marker(0xD0 + ((i - 1) and 7))
    result.add part

proc sameMcu(
    s: Source, pixels, other: openArray[byte], m: int, scale: JpegScale
): bool =
  ## Whether MCU `m` has the same pixels in two pictures of this size.
  let width = outputWidth(s.info, scale)
  let side = s.side shr ord(scale)
  let x = m mod s.cols * side
  let n = min(side, width - x) * 3
  result = true
  for y in m div s.cols * side ..<
      min((m div s.cols + 1) * side, outputHeight(s.info, scale)):
    let at = (y * width + x) * 3
    result = result and equalMem(addr pixels[at], addr other[at], n)

var dec: JpegDecoder ## used for every decode, so its store holds other pictures' data

proc decodeAgain(
    stream: openArray[byte], size: int, opts: JpegOptions
): (JpegResult, seq[byte]) =
  var pixels = newSeq[byte](size)
  let r = decodeJpeg(dec, stream, pixels, opts)
  result = (r, pixels)

proc check(
    s: Source,
    stream: openArray[byte],
    lost, touched: Hits,
    status: JpegStatus,
    note: string,
) =
  ## The MCUs in `lost` hold the fill, those only in `touched` anything, and the others
  ## what the sound picture has, at every scale.
  let good = lost.countIt(not it)
  for scale in JpegScale:
    let where = s.name & " " & $scale & ", " & note
    let (r, pixels) = decodeAgain(stream, s.sound[scale].len, options(scale))
    doAssert r.status == status, where & ": " & $r.status
    doAssert r.mcus == good, where & ": " & $r.mcus & " good MCUs, not " & $good
    let filled = newSeqWith(pixels.len, Fill)
    for m in 0 ..< s.total:
      if lost[m]:
        doAssert s.sameMcu(pixels, filled, m, scale), where & ": lost MCU not filled"
      elif not touched[m]:
        doAssert s.sameMcu(pixels, s.sound[scale], m, scale),
          where & ": MCU " & $m & " differs"

proc damagedInterval(s: Source) =
  ## One interval of any scan without data, or with a code that no table has. Its blocks
  ## are the only ones hit, and only the first DC scan costs MCUs.
  let none = newSeq[bool](s.total)
  for scan in 0 .. s.scans.high:
    let sound = s.parts(scan)
    let firstDc = s.isDc(scan) and s.isFirst(scan)
    for i in [0, 1, sound.len div 2, sound.high]:
      for (data, what) in [(@[], "empty"), (cycle([0xFF'u8, 0], 20), "bad code")]:
        # the refinement of a DC reads bits, and any bit is a good one
        if what == "empty" or not s.isDc(scan) or firstDc:
          var parts = sound
          parts[i] = data
          let hit = s.hits(scan, i * Interval, (i + 1) * Interval - 1)
          let atEnd = what == "empty" and scan == s.scans.high and i == sound.high
          check(
            s,
            s.withData(scan, join(parts)),
            (if firstDc: hit else: none),
            hit,
            (if atEnd: jsTruncated else: jsDamaged),
            what & " " & $i & " of scan " & $scan,
          )

proc cutInterval(s: Source) =
  ## An interval cut at any byte. The cut can fall inside the length of an end-of-band run,
  ## which must not go on in the next interval.
  let none = newSeq[bool](s.total)
  for scan in 0 .. s.scans.high:
    if not s.isDc(scan):
      let sound = s.parts(scan)
      let i = sound.len div 2
      for size in 0 ..< sound[i].len:
        if size == 0 or sound[i][size - 1] != 0xFF:
          var parts = sound
          parts[i].setLen(size)
          let hit = s.hits(scan, i * Interval, (i + 1) * Interval - 1)
          let (r, pixels) =
            decodeAgain(s.withData(scan, join(parts)), s.sound[jscFull].len, Plain)
          let where = s.name & ": scan " & $scan & " cut to " & $size
          # what is left can end in bits that only fill the last byte
          doAssert r.status in {jsOk, jsDamaged} and r.mcus == none.len, where
          for m in 0 ..< s.total:
            doAssert hit[m] or s.sameMcu(pixels, s.sound[jscFull], m, jscFull),
              where & ": MCU " & $m & " differs"

proc keptBlocks(s: Source) =
  ## What the scans before gave a lost interval stays. In a grey picture an MCU is a block.
  let last = s.scans.high
  var parts = s.parts(last)
  let i = parts.len div 2
  parts[i] = @[]
  let size = s.sound[jscFull].len
  let (_, before) = decode(upToScan(s.stream, last), Plain, size)
  let (r, pixels) = decode(s.withData(last, join(parts)), Plain, size)
  doAssert r.status == jsDamaged
  for m in 0 ..< s.total:
    let want =
      if m div Interval == i:
        before
      else:
        s.sound[jscFull]
    doAssert s.sameMcu(pixels, want, m, jscFull), "kept block " & $m

proc firstFault(s: Source) =
  ## A later fault, in the same scan or in another, does not replace the first.
  let last = s.scans.high
  var parts = s.parts(last)
  parts[2] = @[]
  parts[^1] = @[]
  let (r, _) = decode(s.withData(last, join(parts)), Plain, s.sound[jscFull].len)
  doAssert r.status == jsDamaged, "two in a scan: " & $r.status
  parts = s.parts(1)
  parts[2] = @[]
  let damaged = s.withData(1, join(parts))
  for scan in 2 .. last:
    # the stream ends behind each later scan, or in the middle of it
    let span = scanSpans(damaged)[scan]
    for stop in [span.stop, (span.hdrEnd + span.stop) div 2]:
      let (r, _) = decode(damaged[0 ..< stop], Plain, s.sound[jscFull].len)
      doAssert r.status == jsDamaged and r.mcus == s.total,
        s.name & " ends in scan " & $scan & ": " & $r.status & " " & $r.mcus

proc meanDiff(a, b: openArray[byte]): float =
  for i in 0 ..< a.len:
    result += abs(float(a[i]) - float(b[i]))
  result = result / float(a.len)

proc withoutInterval(s: Source) =
  ## With no restart interval a damaged scan loses its rest, whatever markers without a
  ## meaning lie in it, and the later scans still bring the picture nearer.
  let size = s.sound[jscFull].len
  for scan in 0 .. s.scans.high:
    let span = s.scans[scan]
    var half = (span.hdrEnd + span.stop) div 2
    if s.stream[half - 1] == 0xFF:
      dec half
    let data = s.stream[span.hdrEnd ..< half]
    let ending = @[0xFF'u8, 0xFF, 0] & marker(0xD3) & @[7'u8, 0xFF, 0] & marker(0xD0)
    for rest in [@[], marker(0xD5) & ending]:
      let bad = s.withData(scan, data & rest)
      let (r, pixels) = decode(bad, Plain, size)
      let (cut, before) = decode(s.stream[0 ..< half] & marker(0xD9), Plain, size)
      let note = s.name & ", scan " & $scan & ": "
      let atEnd = scan == s.scans.high and rest.len == 0
      doAssert r.status == (if atEnd: jsTruncated else: jsDamaged), note & $r.status
      doAssert r.mcus == cut.mcus, note & $r.mcus & " MCUs, not " & $cut.mcus
      if scan == 0:
        # the DC of the first MCUs, with everything the later scans have for them
        doAssert r.mcus in s.total div 4 ..< s.total, note & $r.mcus
        for m in 0 ..< r.mcus:
          doAssert s.sameMcu(pixels, s.sound[jscFull], m, jscFull), note & $m
      elif scan < s.scans.high:
        let (far, near) =
          (meanDiff(before, s.sound[jscFull]), meanDiff(pixels, s.sound[jscFull]))
        doAssert near < 0.75 * far, note & $near & " with later scans, " & $far
      else:
        doAssert pixels == before, note & "last scan"

proc separateScans() =
  ## Sequential, one component to a scan: an MCU is good when all three gave its blocks,
  ## whichever scan was damaged.
  let s = initSource("one component a scan", fixture("enc_nonint_rst_32x24"))
  doAssert s.scans.len == 3 and s.info.restartInterval == Interval
  for scan in 0 .. 2:
    let sound = s.parts(scan)
    for i in 0 .. sound.high:
      var parts = sound
      parts[i] = @[]
      let hit = s.hits(scan, i * Interval, (i + 1) * Interval - 1)
      let atEnd = scan == 2 and i == sound.high
      let status = if atEnd: jsTruncated else: jsDamaged
      check(s, s.withData(scan, join(parts)), hit, hit, status, "scan " & $scan)
  # without a restart interval the rest of the scan is lost
  let plain = initSource("one component, no interval", fixture("enc_420_nonint_35x19"))
  for scan in 0 .. 2:
    let span = plain.scans[scan]
    let stop = span.stop - (span.stop - span.hdrEnd) div 4
    let stream = plain.withData(scan, plain.stream[span.hdrEnd ..< stop])
    let (r, pixels) = decode(stream, Plain, plain.sound[jscFull].len)
    let good = toSeq(0 ..< plain.total).countIt(
        plain.sameMcu(pixels, plain.sound[jscFull], it, jscFull)
      )
    doAssert r.status == (if scan == 2: jsTruncated else: jsDamaged), $r.status
    doAssert r.mcus == good and good in 1 ..< plain.total,
      "scan " & $scan & ": " & $r.mcus & " good MCUs, not " & $good

proc refusedHeader(s: Source, damaged: int) =
  ## A header that is refused ends the decode with what the scans before it gave, behind a
  ## damaged scan as behind sound ones. The status is that of the damage, if there is any.
  var parts = s.parts(damaged)
  parts[1] = @[]
  let size = s.sound[jscFull].len
  for (stream, before) in [
    (s.stream, jsOk), (s.withData(damaged, join(parts)), jsDamaged)
  ]:
    let spans = scanSpans(stream)
    for scan in damaged + 1 .. spans.high:
      let (at, tail) = (spans[scan].start, spans[scan].hdrEnd - 3)
      # what comes before the header: its component count, spectral start or length
      # damaged, or a marker that no scan may have before it
      var bad: seq[(seq[byte], JpegStatus)] = @[
        (patched(stream, at + 4, 0), jsBadScan),
        (stream[0 ..< at] & marker(0xD8) & stream[at .. ^1], jsBadMarker),
        (stream[0 ..< at] & @[0xFF'u8, 0xC4, 0, 3, 9] & stream[at .. ^1], jsBadTable),
      ]
      if s.info.progressive:
        bad.add (patched(stream, tail, 64), jsBadScan)
        if not s.isDc(scan): # the refinement of a DC uses no table
          bad.add (patched(stream, at + 6, 0x33), jsMissingTable)
      let (_, want) = decode(upToScan(stream, scan), Plain, size)
      for i, (broken, status) in bad:
        let (r, pixels) = decode(broken, Plain, size)
        let note = s.name & ", header " & $scan & " way " & $i & ": "
        doAssert r.status == (if before == jsOk: status else: before), note & $r.status
        doAssert pixels == want, note & "a scan behind it was read"

proc behindTheLast(s: Source, damaged: int) =
  ## Nothing is read behind the last scan of a sound picture, and a scan that comes again
  ## behind a damaged one of its kind is not used: it was sent.
  let size = s.sound[jscFull].len
  let stop = s.scans[^1].stop
  let (sound, _) = decode(s.stream[0 ..< stop] & marker(0xD8), Plain, size)
  doAssert sound.ok and sound.mcus == s.total, s.name & " and more: " & $sound.status
  var parts = s.parts(damaged)
  parts[1] = @[]
  let stream = s.withData(damaged, join(parts))
  let again = s.stream[s.scans[damaged].start ..< s.scans[damaged].stop]
  doAssert decode(stream[0 .. ^3] & again & marker(0xD9), Plain, size) ==
    decode(stream, Plain, size), s.name & ": a scan again"

proc randomInside(s: Source, rng: var Lcg) =
  ## Changed bytes that make no marker, in several scans at once: only the blocks of their
  ## intervals can differ, and only the first DC scan can cost MCUs.
  let size = s.sound[jscFull].len
  var damaged = 0
  for n in 0 ..< 400:
    var touched = newSeq[bool](s.total)
    var mayLose = 0
    var stream = s.stream
    for _ in 0 .. rng.next() mod 3:
      let scan = rng.next() mod s.scans.len
      let span = s.scans[scan]
      let at = span.hdrEnd + rng.next() mod (span.stop - span.hdrEnd)
      let isData = stream[at] != 0xFF and stream[at - 1] != 0xFF
      if isData:
        stream[at] = byte(rng.next() mod 255)
        var i = 0
        for p in span.hdrEnd ..< at:
          i += ord(stream[p] == 0xFF and stream[p + 1] != 0)
        for m, hit in s.hits(scan, i * Interval, (i + 1) * Interval - 1):
          touched[m] = touched[m] or hit
        if scan == 0:
          mayLose += Interval
    let (r, pixels) = decodeAgain(stream, size, Plain)
    let note = s.name & ", stream " & $n & ": "
    doAssert r.status in {jsOk, jsDamaged, jsTruncated}, note & $r.status
    doAssert r.mcus in s.total - mayLose .. s.total, note & $r.mcus
    damaged += ord(r.status == jsDamaged)
    for m in 0 ..< s.total:
      doAssert touched[m] or s.sameMcu(pixels, s.sound[jscFull], m, jscFull),
        note & "MCU " & $m & " differs"
  doAssert damaged > 40, s.name & ": damage seen in " & $damaged

proc randomAnywhere(s: Source, rng: var Lcg, streams: int) =
  ## Bytes changed, put in and taken out, headers and markers among them: the result is a
  ## valid one that does not depend on what was decoded before, and a sound stream
  ## decodes as ever.
  let first = s.scans[0].start
  for n in 0 ..< streams:
    var stream = s.stream
    for _ in 0 .. rng.next() mod 4:
      let at = first + rng.next() mod (stream.len - first)
      case rng.next() mod 5
      of 0:
        stream[at] = byte(rng.next() and 255)
      of 1:
        stream.insert(marker(0xD0 + rng.next() mod 11), at)
      of 2:
        stream.delete(at .. min(stream.high, at + rng.next() mod 60))
        stream.add marker(0xD9)
      of 3:
        # a piece of the stream again, whole scans at times
        let stop = min(stream.high, at + rng.next() mod 400)
        stream.insert(stream[at .. stop], first + rng.next() mod (stream.len - first))
      else:
        stream[at] = 0xFF
    let opts = options(JpegScale(rng.next() mod 4))
    let size = s.sound[opts.scale].len
    let (r, pixels) = decodeAgain(stream, size, opts)
    let note = s.name & ", stream " & $n
    doAssert (r, pixels) == decode(stream, opts, size), note & ": stale data"
    doAssert r.mcusTotal == s.total and r.mcus in 0 .. s.total, note & ": " & $r.mcus
    doAssert r.status != jsOk or r.mcus == s.total, note
    if n mod 25 == 0:
      let (r, pixels) = decodeAgain(s.stream, size, opts)
      doAssert r.ok and pixels == s.sound[opts.scale], note & ": the sound one"

proc main*() =
  var rng = Lcg(s: 5)
  for grey in [true, false]:
    let s = progressive(grey, Interval)
    damagedInterval(s)
    cutInterval(s)
    firstFault(s)
    refusedHeader(s, 1)
    behindTheLast(s, 0)
    randomInside(s, rng)
    if grey:
      keptBlocks(s)
    withoutInterval(progressive(grey, 0))
  separateScans()
  for name in [
    "enc_nonint_rst_32x24", "enc_420_nonint_35x19", "enc_prog_rst_nosa_420_32x24",
    "enc_prog_bands_rst_grey_96x40", "progressive_420_64x48_rst2",
  ]:
    let s = initSource(name, fixture(name))
    if s.info.restartInterval > 0:
      refusedHeader(s, 0)
      behindTheLast(s, 0)
    randomAnywhere(s, rng, 700)

when isMainModule:
  main()
