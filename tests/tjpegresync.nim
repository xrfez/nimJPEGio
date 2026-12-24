## A sequential picture with restart markers goes on after damage: every other interval
## equals the sound decode, the lost ones hold the fill, and status and count are exact,
## at every scale. Damaged and emptied intervals; markers with every other number, missing,
## twice and astray; other markers, cut data, several scans, and seeded random damage.
##
## `slots` in the checks names, for each interval of the picture, the interval of the sound
## stream whose data belongs there, or `Lost`.
##
## Seen to fail, each with one part of the decoder broken: a number one or two ahead taken
## for the one due ("number + 1: 60 good MCUs, not 58"); an earlier marker not passed over
## ("number + 1: good MCU differs"); a number three to five ahead believed ("number + 3:
## 44 good MCUs, not 60"); a marker below RST0 or above RST7 taken for a restart ("marker
## 196", "last missing"); the end of the data called damage ("last missing"); a later
## fault put in place of the first ("last number + 6", "five"); predictors kept across a
## restart ("empty 0: good MCU differs"); a marker looked for behind the last interval
## ("sound decode"); the reader moved past the marker that ends the scan ("reader: due 3").
## Run it also with `-d:jpegChecked` and `-d:danger`.

import std/[assertions, sequtils]
import nimJPEGio
import nimJPEGio/bitreader
import utils/jpegread

const
  Cols = 10
  Rows = 6
  Mcus = Cols * Rows
  Interval = 2 ## MCUs between restart markers
  Count = Mcus div Interval
    ## intervals, enough for the marker numbers to wrap three times
  Lost = -1
  Fill = 0x55'u8
  Bad = 6 ## the interval most cases damage
  Rst0 = 0xD0

type
  Layout = enum
    grey
    ycc444
    ycc420

  Source = object
    layout: Layout
    head: seq[byte] ## everything up to the first byte of entropy-coded data
    parts: seq[seq[byte]] ## the data of each interval, without markers
    sound: array[JpegScale, array[bool, seq[byte]]] ## the picture by scale and `fancy`

func side(s: Source): int =
  ## Pixels along one side of an MCU.
  if s.layout == ycc420: 16 else: 8

func options(scale: JpegScale, fancy: bool): JpegOptions =
  JpegOptions(output: joRgb, scale: scale, fancy: fancy, fill: Fill)

func number(interval: int): int =
  ## The code of the restart marker that begins `interval`.
  Rst0 + ((interval - 1) and 7)

func marker(code: int): seq[byte] =
  @[0xFF'u8, byte(code)]

proc splitData(data: openArray[byte]): seq[seq[byte]] =
  ## The intervals of the entropy-coded `data`, which ends at the first other marker.
  result = @[newSeq[byte]()]
  var p = 0
  while data[p] != 0xFF or data[p + 1] in {0'u8, 0xD0'u8 .. 0xD7'u8}:
    if data[p] == 0xFF and data[p + 1] != 0:
      result.add newSeq[byte]()
      p += 2
    else:
      result[^1].add data[p]
      inc p

proc initSource(layout: Layout, interval = Interval): Source =
  ## A noisy picture of `Cols` by `Rows` MCUs.
  result = Source(layout: layout)
  let (w, h) = (Cols * result.side, Rows * result.side)
  let comps = if layout == grey: 1 else: 3
  var rng = Lcg(s: 7)
  var pixels = newSeq[byte](w * h * comps)
  for i, p in pixels.mpairs:
    p = byte((i div comps * 5 + i div (w * comps) * 3 + rng.next() mod 60) and 255)
  var data: seq[byte] = @[]
  let opts = JpegEncodeOptions(
    layout: (if layout == grey: jlGrey else: jlRgb),
    subsampling: (if layout == ycc420: jss420 else: jss444),
    restartInterval: interval,
  )
  doAssert encodeJpeg(pixels, w, h, data, opts) == jsOk
  let start = scanSpans(data)[0].hdrEnd
  result.head = data[0 ..< start]
  result.parts = splitData(data.toOpenArray(start, data.high))
  for scale in JpegScale:
    for fancy in [false, true]:
      let opts = options(scale, fancy)
      let size = outputSize(peekJpeg(data).info, opts)
      let (r, pixels) = decode(data, opts, size)
      doAssert r.ok and r.mcus == Mcus, "sound decode"
      result.sound[scale][fancy] = pixels

proc join(s: Source, parts: openArray[seq[byte]], codes: openArray[int]): seq[byte] =
  ## The stream with these interval data, `codes[i]` being the marker before part `i + 1`
  ## (0: none).
  result = s.head
  for i, part in parts:
    if i > 0 and codes[i - 1] != 0:
      result.add marker(codes[i - 1])
    result.add part
  result.add marker(0xD9)

func numbers(): seq[int] =
  ## The codes of a sound stream's markers.
  for i in 1 ..< Count:
    result.add number(i)

func inOrder(): seq[int] =
  ## The slots of a sound stream.
  toSeq(0 ..< Count)

func without(lost: varargs[int]): seq[int] =
  ## The slots when only the intervals `lost` are missing.
  result = inOrder()
  for i in lost:
    result[i] = Lost

func endingAt(first: int): seq[int] =
  ## The slots when the scan ends before interval `first`.
  result = inOrder()
  for i in first ..< Count:
    result[i] = Lost

func settled(slots: openArray[int], m: int): bool =
  ## Whether MCU `m` and all around it are good and in their own place, so that no
  ## chroma filter reads anything but what it reads in the sound picture.
  result = true
  for y in max(0, m div Cols - 1) .. min(Rows - 1, m div Cols + 1):
    for x in max(0, m mod Cols - 1) .. min(Cols - 1, m mod Cols + 1):
      let i = (y * Cols + x) div Interval
      result = result and slots[i] == i

let fillRow = newSeqWith(16 * 3, Fill) ## one row of the largest lost MCU

proc checkMcu(pixels, sound: openArray[byte], m, source, side: int, note: string) =
  ## MCU `m` holds MCU `source` of the sound picture, or the fill.
  let n = side * 3
  for y in 0 ..< side:
    let at = ((m div Cols * side + y) * Cols + m mod Cols) * n
    if source == Lost:
      doAssert equalMem(addr pixels[at], addr fillRow[0], n),
        note & ": lost MCU not filled"
    else:
      let was = ((source div Cols * side + y) * Cols + source mod Cols) * n
      doAssert equalMem(addr pixels[at], addr sound[was], n),
        note & ": good MCU differs"

var dec: JpegDecoder ## used for every decode, so its planes hold other pictures' samples

proc check(
    s: Source,
    stream: openArray[byte],
    slots: openArray[int],
    status: JpegStatus,
    note: string,
) =
  ## Decodes `stream` at every scale and compares it MCU by MCU.
  let good = Interval * slots.countIt(it != Lost)
  for scale in JpegScale:
    for fancy in [false, true]:
      let where = $s.layout & " " & $scale & " fancy " & $fancy & ", " & note
      var pixels = newSeq[byte](s.sound[scale][fancy].len)
      let r = decodeJpeg(dec, stream, pixels, options(scale, fancy))
      doAssert r.status == status, where & ": " & $r.status
      doAssert r.mcus == good and r.mcusTotal == Mcus,
        where & ": " & $r.mcus & " good MCUs, not " & $good
      for m in 0 ..< Mcus:
        let slot = slots[m div Interval]
        if slot == Lost or not fancy or s.layout != ycc420 or settled(slots, m):
          let source =
            if slot == Lost:
              Lost
            else:
              slot * Interval + m mod Interval
          checkMcu(
            pixels, s.sound[scale][fancy], m, source, s.side shr ord(scale), where
          )

proc damagedInterval(s: Source) =
  ## Any one interval without data, or with a code that no table has.
  check(s, join(s, s.parts, numbers()), inOrder(), jsOk, "sound")
  for i in 0 ..< Count:
    for (data, what) in [(@[], "empty"), (cycle([0xFF'u8, 0], 20), "bad code")]:
      var parts = s.parts
      parts[i] = data
      # without data the last interval runs into the end of the image
      let status = if i == Count - 1 and what == "empty": jsTruncated else: jsDamaged
      check(s, join(s, parts, numbers()), without(i), status, what & " " & $i)
  var parts = s.parts
  for i in [0, 3, 4, 17, Count - 1]:
    parts[i] = @[]
  check(
    s, join(s, parts, numbers()), without(0, 3, 4, 17, Count - 1), jsDamaged, "five"
  )

proc changedNumber(s: Source) =
  ## One marker in mid-picture with each other number. Whatever it says, the intervals
  ## behind the next markers are in their right place again.
  for ahead in 1 .. 7:
    var codes = numbers()
    codes[Bad - 1] = number(Bad + ahead)
    let slots =
      case ahead
      of 1:
        # one lost, its data in the place of the next, whose own marker is passed over
        var moved = without(Bad)
        moved[Bad + 1] = Bad
        moved
      of 2:
        # two lost, the data in the place behind them, and two markers passed over
        var moved = without(Bad, Bad + 1)
        moved[Bad + 2] = Bad
        moved
      of 6, 7:
        without(Bad) # passed over, and the next marker says that one is lost
      else:
        inOrder() # not believed, so nothing is lost
    check(s, join(s, s.parts, codes), slots, jsDamaged, "number + " & $ahead)

proc changedLastNumber(s: Source) =
  ## The last marker has no other behind it to put things right.
  for ahead in 1 .. 7:
    var codes = numbers()
    codes[^1] = number(Count - 1 + ahead)
    let slots =
      if ahead in 3 .. 5:
        inOrder()
      else:
        without(Count - 1)
    check(s, join(s, s.parts, codes), slots, jsDamaged, "last number + " & $ahead)

proc missingMarkers(s: Source) =
  ## Markers gone while the data behind them are there, and one marker twice.
  var codes = numbers()
  for n in 1 .. 2:
    codes[Bad + n - 2] = 0
    let gone = toSeq(Bad ..< Bad + n)
    check(s, join(s, s.parts, codes), without(gone), jsDamaged, $n & " missing")
  # With three missing the next number is not believed: from there on every interval is
  # three places early, and the last three places stay empty.
  codes[Bad + 1] = 0
  var slots = inOrder()
  for i in Bad ..< Count:
    slots[i] =
      if i + 3 < Count:
        i + 3
      else:
        Lost
  check(s, join(s, s.parts, codes), slots, jsDamaged, "3 missing")
  codes = numbers()
  codes[^1] = 0
  check(s, join(s, s.parts, codes), without(Count - 1), jsTruncated, "last missing")
  # Twice in front of the data: the first begins an empty interval, the second is passed
  # over. At the end of the interval before, nothing is lost.
  var parts = s.parts
  parts[Bad] = marker(number(Bad)) & parts[Bad]
  check(s, join(s, parts, numbers()), without(Bad), jsDamaged, "a marker twice")
  parts = s.parts
  parts[Bad].add marker(number(Bad))
  check(s, join(s, parts, numbers()), inOrder(), jsDamaged, "a marker again")

proc lostIntervals(s: Source) =
  ## Whole intervals missing from the stream with their markers.
  proc drop(parts: seq[seq[byte]], first, n: int): seq[byte] =
    var codes = numbers()
    var kept = parts
    codes.delete(first - 1 .. first + n - 2)
    kept.delete(first .. first + n - 1)
    join(s, kept, codes)

  var parts = s.parts
  parts[Bad - 1] = @[]
  for n in 1 .. 2:
    let gone = toSeq(Bad ..< Bad + n)
    check(s, drop(s.parts, Bad, n), without(gone), jsDamaged, $n & " dropped")
    let note = "one damaged and " & $n & " dropped"
    check(s, drop(parts, Bad, n), without(@[Bad - 1] & gone), jsDamaged, note)

proc strayMarkers(s: Source) =
  ## Markers inside the data of an interval.
  for ahead in 0 .. 7:
    # The data behind a stray marker are lost or stand for an interval after their own.
    var parts = s.parts
    parts[Bad] = marker(number(Bad + 1 + ahead)) & parts[Bad]
    var slots = without(Bad)
    case ahead
    of 1:
      slots[Bad + 1] = Lost
      slots[Bad + 2] = Bad
    of 2:
      # the next marker is three behind and not believed: all that follows is three late
      slots[Bad + 1] = Lost
      slots[Bad + 2] = Lost
      for i in Bad + 3 ..< Count:
        slots[i] = i - 3
    of 6, 7:
      discard
    else:
      slots[Bad + 1] = Bad
    check(s, join(s, parts, numbers()), slots, jsDamaged, "stray + " & $ahead)
  var parts = s.parts
  parts[Count - 2] = marker(number(Count)) & parts[Count - 2]
  check(
    s, join(s, parts, numbers()), endingAt(Count - 2), jsDamaged, "past the last one"
  )
  for (code, status) in [
    (0xE1, jsDamaged), (0xDA, jsDamaged), (0xC4, jsDamaged), (0xD9, jsTruncated)
  ]:
    parts = s.parts
    parts[Bad] = marker(code) & parts[Bad]
    check(s, join(s, parts, numbers()), endingAt(Bad), status, "marker " & $code)
    var codes = numbers()
    codes[Bad - 1] = code
    check(s, join(s, s.parts, codes), endingAt(Bad), status, "for a restart " & $code)

proc cutData(s: Source) =
  ## Data that ends behind a marker, before one, and with damage before the cut.
  var parts = s.parts[0 ..< Bad]
  check(s, join(s, parts, numbers())[0 .. ^3], endingAt(Bad), jsTruncated, "cut before")
  parts.add @[]
  check(s, join(s, parts, numbers())[0 .. ^3], endingAt(Bad), jsTruncated, "cut behind")
  parts[2] = @[]
  var slots = endingAt(Bad)
  slots[2] = Lost
  check(s, join(s, parts, numbers())[0 .. ^3], slots, jsDamaged, "damaged and cut")

proc withoutInterval(layout: Layout, rng: var Lcg) =
  ## With no restart interval a stray marker ends the scan, whatever its number, and so
  ## does a bad code, however good the data behind it: the good MCUs are the first ones.
  let s = initSource(layout, interval = 0)
  doAssert s.parts.len == 1
  let half = s.parts[0].len div 2
  var data = s.parts[0]
  if data[half - 1] == 0xFF:
    data[half - 1] = 0xFE
  for wrong in [marker(Rst0), cycle([0xFF'u8, 0], 20)]:
    let stream = s.head & data[0 ..< half] & wrong & data[half .. ^1] & marker(0xD9)
    let opts = options(jscFull, false)
    let (r, pixels) = decode(stream, opts, s.sound[jscFull][false].len)
    doAssert r.status == jsDamaged and r.mcus > 0 and r.mcus < Mcus, $r.status
    # the MCU that the damage falls inside is the last that can hold other samples
    for m in 0 ..< Mcus:
      if m != r.mcus - 1:
        let source = if m < r.mcus: m else: Lost
        checkMcu(pixels, s.sound[jscFull][false], m, source, s.side, "no interval")
  for _ in 0 ..< 200:
    data = s.parts[0]
    let at = half + rng.next() mod (half div 2)
    if data[at - 1] != 0xFF:
      data[at] = byte(rng.next() mod 255)
    let opts = options(jscFull, false)
    let (r, pixels) =
      decode(s.head & data & marker(0xD9), opts, s.sound[jscFull][false].len)
    for m in r.mcus ..< Mcus:
      checkMcu(pixels, s.sound[jscFull][false], m, Lost, s.side, "no interval")

proc separateScans() =
  ## One component to a scan: an MCU is good when all three scans gave its blocks. The
  ## decode ends with the scan that was damaged.
  let data = fixture("enc_nonint_rst_32x24")
  let size = outputSize(peekJpeg(data).info, JpegOptions())
  let opts = options(jscFull, false)
  let (sound, _) = decode(data, opts, size)
  doAssert sound.ok
  let spans = scanSpans(data)
  doAssert spans.len == 3
  for i, span in spans:
    let parts = splitData(data.toOpenArray(span.hdrEnd, data.high))
    doAssert parts.len >= 2, "intervals in a scan"
    # the first interval goes, its marker stays
    let stream = data[0 ..< span.hdrEnd] & data[span.hdrEnd + parts[0].len .. ^1]
    let (r, _) = decode(stream, opts, size)
    doAssert r.status == jsDamaged, $r.status
    if i < 2:
      doAssert r.mcus == 0, "a component was never sent"
    else:
      doAssert r.mcus == sound.mcusTotal - peekJpeg(data).info.restartInterval,
        "last scan: " & $r.mcus & " of " & $sound.mcusTotal

proc checkSound(s: Source, pixels: openArray[byte], interval: int, note: string) =
  for m in interval * Interval ..< (interval + 1) * Interval:
    checkMcu(pixels, s.sound[jscFull][false], m, m, s.side, note)

proc randomInside(s: Source, rng: var Lcg) =
  ## Changed bytes that make no marker: the intervals they miss are all there.
  const Streams = 600
  var damaged = 0
  for n in 0 ..< Streams:
    var parts = s.parts
    var hit: array[Count, bool]
    for _ in 0 .. rng.next() mod 4:
      let i = rng.next() mod Count
      let at = rng.next() mod parts[i].len
      if at == 0 or parts[i][at - 1] != 0xFF:
        parts[i][at] = byte(rng.next() mod 255)
        hit[i] = true
    let (r, pixels) = decode(
      join(s, parts, numbers()), options(jscFull, false), s.sound[jscFull][false].len
    )
    # the last interval can run into the end of the image
    doAssert r.status in {jsOk, jsDamaged} or (r.status == jsTruncated and hit[^1]),
      $r.status
    doAssert r.mcus in Mcus - Interval * hit.countIt(it) .. Mcus, $r.mcus
    if r.status == jsDamaged:
      inc damaged
    for i in 0 ..< Count:
      if not hit[i]:
        checkSound(s, pixels, i, "stream " & $n)
  doAssert damaged > Streams div 10, "damage seen in " & $damaged

proc readerAtTheEnd() =
  ## The reader stays before a marker that ends the scan, for whoever reads on, and goes
  ## behind one that begins an interval.
  let data = @[1'u8, 2] & marker(number(4)) & @[3'u8] & marker(0xDA)
  for (due, count, interval, pos) in [
    (4, 9, 4, 4), (3, 9, 4, 4), (3, 4, 4, 1), (5, 9, 9, 1)
  ]:
    var r = BitReader(pos: 1)
    var status = jsOk
    let next = nextInterval(r, data, due, count, status)
    doAssert next == interval and r.pos == pos,
      "reader: due " & $due & " of " & $count & ": " & $next & " at " & $r.pos

proc randomNumbers(s: Source, rng: var Lcg) =
  ## Only numbers of markers changed. With two sound markers or more after each changed
  ## one, a changed number puts one interval at most in a wrong place and loses two at
  ## most, and the others are where they belong. Closer together they can move all that
  ## follows, and then the count and the status are all that is checked.
  let sound = s.sound[jscFull][false]
  let mcuRow = s.side * 3

  func holds(pixels: openArray[byte], m, source: int): bool =
    ## Whether MCU `m` has the samples of MCU `source` of the sound picture.
    result = true
    for y in 0 ..< s.side:
      let at = ((m div Cols * s.side + y) * Cols + m mod Cols) * mcuRow
      let was = ((source div Cols * s.side + y) * Cols + source mod Cols) * mcuRow
      result =
        result and
        pixels.toOpenArray(at, at + mcuRow - 1) ==
        sound.toOpenArray(was, was + mcuRow - 1)

  proc isFill(pixels: openArray[byte], m: int): bool =
    let at = (m div Cols * s.side * Cols + m mod Cols) * mcuRow
    pixels.toOpenArray(at, at + mcuRow - 1) == fillRow.toOpenArray(0, mcuRow - 1)

  var seen = 0 ## the most MCUs that one stream has in a wrong place
  for n in 0 ..< 600:
    let apart = if n mod 3 < 2: 3 else: 1
    var codes = numbers()
    var changed = 0
    var i = rng.next() mod 8
    while i < codes.len:
      codes[i] = Rst0 + ((codes[i] - Rst0 + 1 + rng.next() mod 7) and 7)
      inc changed
      i += apart + rng.next() mod 12
    let (r, pixels) =
      decode(join(s, s.parts, codes), options(jscFull, false), sound.len)
    let note = "numbers in stream " & $n
    doAssert r.status == jsDamaged, note & ": " & $r.status
    var filled, wrong = 0
    for m in 0 ..< Mcus:
      if isFill(pixels, m):
        inc filled
      elif not holds(pixels, m, m):
        inc wrong
    doAssert r.mcus == Mcus - filled, note & ": " & $r.mcus & " good"
    if apart == 3:
      seen = max(seen, wrong)
      doAssert wrong <= Interval * changed, note & ": " & $wrong & " in a wrong place"
      doAssert filled <= 2 * Interval * changed, note & ": " & $filled & " lost"
  doAssert seen >= Interval, "no interval in a wrong place"

proc randomAnywhere(s: Source, rng: var Lcg) =
  ## Any bytes changed, removed or put in, markers among them, and cuts: what lies before
  ## the first change is all there, and nothing else is promised but a valid picture.
  let whole = join(s, s.parts, numbers())
  for n in 0 ..< 600:
    var stream = whole
    var first = stream.len
    for _ in 0 .. rng.next() mod 4:
      let at = s.head.len + rng.next() mod (stream.len - s.head.len)
      first = min(first, at)
      case rng.next() mod 5
      of 0:
        stream[at] = byte(rng.next() and 255)
      of 1:
        stream.insert(marker(Rst0 + rng.next() mod 8), at)
      of 2:
        stream.delete(at .. min(stream.high, at + rng.next() mod 200))
        stream.add marker(0xD9)
      of 3:
        stream[at] = 0xFF
      else:
        if rng.next() mod 4 == 0:
          stream.setLen(at + 1)
    let opts = options(JpegScale(rng.next() mod 4), rng.next() mod 2 == 0)
    var pixels = newSeq[byte](s.sound[opts.scale][opts.fancy].len)
    let reused = decodeJpeg(dec, stream, pixels, opts)
    let (r, fresh) = decode(stream, opts, pixels.len)
    doAssert reused == r and pixels == fresh, "stale samples in stream " & $n
    doAssert r.mcusTotal == Mcus and r.mcus in 0 .. Mcus
    doAssert r.status != jsOk or r.mcus == Mcus
    let (_, plain) =
      decode(stream, options(jscFull, false), s.sound[jscFull][false].len)
    var stop = s.head.len
    for i, part in s.parts:
      stop += part.len
      if stop < first:
        checkSound(s, plain, i, "before the damage in stream " & $n)
      stop += 2

proc main*() =
  var rng = Lcg(s: 2024)
  for layout in Layout:
    let s = initSource(layout)
    doAssert s.parts.len == Count
    damagedInterval(s)
    changedNumber(s)
    changedLastNumber(s)
    missingMarkers(s)
    lostIntervals(s)
    strayMarkers(s)
    cutData(s)
    withoutInterval(layout, rng)
    randomInside(s, rng)
    randomNumbers(s, rng)
    randomAnywhere(s, rng)
  separateScans()
  readerAtTheEnd()

when isMainModule:
  main()
