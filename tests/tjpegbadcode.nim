## A sequential scan goes on behind a bad code: the picture is the one of a sound stream
## in which the fault is written as what libjpeg takes it for. A pattern that no code has
## takes 17 bits and counts as symbol 0, a run past the block ends at coefficient 63, and a
## DC symbol over 15 counts as 0. The MCUs from the fault to the next restart marker are
## shown but not counted, and the MCU in which the data ends is filled.
##
## Each stream is written here code by code, twice: with its faults, and `mended`. Grey,
## 4:4:4 and 4:2:0, one scan or three, with and without restart markers, at every scale,
## plain and smooth, in three outputs. libjpeg-turbo gives the same samples for the streams
## with a bad code or a long run (it refuses a table with a DC symbol over 15).
##
## Seen to fail, each with one part of the decoder broken: 16 bits taken for a bad code, not
## 17 ("dcCode at @[0]: picture differs"); the fault of a bad code, of a long run or of the
## DC symbol not noted ("jsOk", "jsTruncated"), or noted behind the 17 bits or over an
## earlier one ("ends in the code: jsTruncated"); a run not stopped at coefficient 63
## ("index 75 not in 0 .. 63" with `-d:jpegChecked`); guesses counted as good ("20 good
## MCUs, not 0"), filled ("cut: picture differs"), kept from the chroma filter (the same in
## 4:2:0) or sent through the checked one ("a row counts as missing"); the MCU in which the
## data ends taken for a guess ("cut: picture differs"); the decode not ending with the last
## block ("read on behind a whole picture").
## Run it also with `-d:jpegChecked` and `-d:danger`.
##
## With `fillGuesses` the picture is the one of a stream that ends each interval before its
## first fault, so that the guesses are missing there. Seen to fail: the setting ignored,
## `leftOut` not filled and not looked for by `judgeMcuRow` ("guesses not left out"), and
## `leftOut` taken by the chroma filter (the same in 4:2:0 with smooth enlarging).
## A count or status that follows the setting fails too ("jsDamaged 20"), and so does a
## guess marked `missing` or a scan skipped for it ("read on behind a whole picture").

import std/[assertions, importutils, os, sequtils]
import nimJPEGio
import nimJPEGio/[decoderstate, huffcode]
import nimJPEGio/decoder {.all.}
import utils/jpegread

privateAccess(JpegDecoder)

const
  Cols = 5
  Rows = 4
  Mcus = Cols * Rows
  Interval = 7 ## scan units between restart markers, where there are any
  OddSymbol = 16'u8 ## the DC symbol that no block may use
  Fill = 0x55'u8
  FillAlpha = 0x33'u8
  BadPattern = 0x1FFFE ## 17 bits; no table has a code of 16 ones

type
  Layout = enum
    grey
    ycc444
    ycc420
    ycc420Scans ## 4:2:0 with a scan for each component

  Fault = enum
    dcCode ## a bad code for the DC coefficient
    acCode ## a bad code among the AC coefficients
    acRun ## a run that ends behind the block
    dcSymbol ## the code of `OddSymbol`

  Bits = seq[bool]

  Table = object
    dc, ac: HuffCodes

  Unit = seq[tuple[comp: int, plain, wrong: Bits]]
    ## The blocks of one MCU of a scan. `wrong` is empty in a block without a fault.

  Source = object
    layout: Layout
    interval: int
    head: seq[byte] ## everything before the first scan header
    scans: seq[seq[int]] ## the components of each scan

func add(bits: var Bits, v, n: int) =
  ## The low `n` bits of `v`, the highest first.
  for i in countdown(n - 1, 0):
    bits.add (v shr i and 1) == 1

func add(bits: var Bits, codes: HuffCodes, symbol: int) =
  let code = codes[byte(symbol)]
  doAssert code.length > 0, "symbol without a code"
  bits.add(int(code.bits), int(code.length))

func packed(bits: Bits): seq[byte] =
  ## The bytes of one interval, filled up with ones, with a zero behind each 0xFF.
  var i = 0
  while i < bits.len:
    var b = 0
    for j in i ..< i + 8:
      b = b * 2 + ord(j >= bits.len or bits[j])
    result.add byte(b)
    if b == 0xFF:
      result.add 0
    i += 8

func lumaDc(): HuffSpec =
  ## The standard table and `OddSymbol`, with the code of ten bits that is still free.
  result = AnnexKLumaDc
  result.values[12] = OddSymbol
  inc result.counts[10]

proc initTables(): array[2, Table] =
  ## The codes for luma and for chroma.
  doAssert buildCodes(lumaDc(), result[0].dc) and buildCodes(AnnexKLumaAc, result[0].ac) and
    buildCodes(AnnexKChromaDc, result[1].dc) and buildCodes(
    AnnexKChromaAc, result[1].ac
  )

let tables = initTables()

func segment(code: int, body: seq[byte]): seq[byte] =
  marker(code) & @[byte((body.len + 2) shr 8), byte((body.len + 2) and 255)] & body

proc initSource(layout: Layout, interval: int): Source =
  ## The headers are the encoder's, with the standard tables.
  result = Source(layout: layout, interval: interval)
  let side = if layout in {ycc420, ycc420Scans}: 16 else: 8
  let (w, h) = (Cols * side, Rows * side)
  let comps = if layout == grey: 1 else: 3
  var data: seq[byte] = @[]
  let opts = JpegEncodeOptions(
    layout: (if layout == grey: jlGrey else: jlRgb),
    subsampling: (if side == 16: jss420 else: jss444),
    huffman: jhStandard,
    restartInterval: interval,
  )
  doAssert encodeJpeg(newSeq[byte](w * h * comps), w, h, data, opts) == jsOk
  result.head = data[0 ..< scanSpans(data)[0].start]
  result.scans =
    case layout
    of grey:
      @[@[0]]
    of ycc420Scans:
      @[@[0], @[1], @[2]]
    else:
      @[@[0, 1, 2]]

func lumaBlocks(s: Source): int =
  ## Luma blocks along one side of an MCU.
  if s.layout in {ycc420, ycc420Scans}: 2 else: 1

func units(s: Source, scan: int): int =
  ## The MCUs of a scan. In a scan of one component each is a block.
  if s.layout == ycc420Scans and scan == 0:
    Mcus * 4
  else:
    Mcus

func pictureMcu(s: Source, scan, unit: int): int =
  ## The MCU of the picture that holds a scan's unit.
  if s.layout == ycc420Scans and scan == 0:
    (unit div (2 * Cols) div 2) * Cols + unit mod (2 * Cols) div 2
  else:
    unit

func put(bits: var Bits, codes: HuffCodes, run, value, size: int) =
  ## A coefficient of `size` bits behind `run` zeros.
  bits.add(codes, run * 16 + size)
  bits.add(
    if value > 0:
      value
    else:
      value + (1 shl size) - 1,
    size,
  )

proc coded(rng: var Lcg, t: Table): tuple[dc, ac: Bits] =
  ## Random codes for one block, without its end.
  result.dc.put(t.dc, 0, [-7, -5, 4, 6][rng.next() mod 4], 3)
  for _ in 0 .. rng.next() mod 4:
    result.ac.put(t.ac, rng.next() mod 5, [-3, -2, 2, 3][rng.next() mod 4], 2)

proc initBlock(
    rng: var Lcg, comp: int, fault: Fault, faulty: bool
): tuple[comp: int, plain, wrong: Bits] =
  ## A block. With `faulty` it has a second form with the fault, for which `plain` is what
  ## libjpeg reads there.
  let t = tables[min(comp, 1)]
  var (dc, ac) = coded(rng, t)
  result.comp = comp
  if not faulty or fault == acCode:
    result.plain = dc & ac
    result.plain.add(t.ac, 0)
    if faulty:
      result.wrong = dc & ac
      result.wrong.add(BadPattern, 17)
  elif fault == acRun:
    # three times sixteen zeros and one coefficient, so that the next is number 60
    for _ in 1 .. 3:
      dc.add(t.ac, 0xF0)
    dc.put(t.ac, 10, 1, 1)
    result.plain = dc
    result.plain.put(t.ac, 3, -3, 2)
    result.wrong = dc
    result.wrong.put(t.ac, 15, -3, 2)
  else:
    result.plain.add(t.dc, 0)
    if fault == dcCode:
      result.wrong.add(BadPattern, 17)
    else:
      result.wrong.add(t.dc, int(OddSymbol))
    for bits in [addr result.plain, addr result.wrong]:
      bits[].add ac
      bits[].add(t.ac, 0)

proc initUnits(
    s: Source, scan: int, faults: openArray[int], fault: Fault, rng: var Lcg
): seq[Unit] =
  ## The units of a scan, with a fault in the first block of those that `faults` names,
  ## for `acCode` in the last block.
  for u in 0 ..< s.units(scan):
    var comps: seq[int] = @[]
    for c in s.scans[scan]:
      let n =
        if c == 0 and s.scans[scan].len > 1:
          s.lumaBlocks * s.lumaBlocks
        else:
          1
      comps.add newSeqWith(n, c)
    var unit: Unit = @[]
    for i, c in comps:
      let here =
        if fault == acCode:
          i == comps.high
        else:
          i == 0
      unit.add initBlock(rng, c, fault, here and u in faults)
    result.add unit

func body(
    s: Source,
    units: openArray[Unit],
    mended: bool,
    tail: Bits = @[],
    drop: seq[bool] = @[],
): seq[byte] =
  ## The entropy-coded data of `units`, with the bits `tail` behind the last. A unit that
  ## `drop` names is left out; the restart markers stay.
  var bits: Bits = @[]
  for u, unit in units:
    if s.interval > 0 and u > 0 and u mod s.interval == 0:
      result.add packed(bits) & marker(0xD0 + ((u div s.interval - 1) and 7))
      bits.setLen(0)
    if u >= drop.len or not drop[u]:
      for b in unit:
        bits.add(if mended or b.wrong.len == 0: b.plain else: b.wrong)
  bits.add tail
  result.add packed(bits)

func scanHeader(s: Source, scan: int): seq[byte] =
  var body = @[byte(s.scans[scan].len)]
  for c in s.scans[scan]:
    body.add [byte(c + 1), (if c == 0: 0x00'u8 else: 0x11'u8)]
  segment(0xDA, body & @[0'u8, 63, 0])

func stream(s: Source, bodies: openArray[seq[byte]], oddTable = false): seq[byte] =
  ## The whole file. Only with `oddTable` does it define a code for `OddSymbol`, because
  ## libjpeg refuses the table: it reads the other streams, and gives the same samples.
  result = s.head
  if oddTable:
    let spec = lumaDc()
    result.add segment(0xC4, @[0'u8] & spec.counts[1 .. 16] & spec.values[0 .. 12])
  for i, body in bodies:
    result.add s.scanHeader(i) & body
  result.add marker(0xD9)

var dec: JpegDecoder ## used for every decode, so its planes hold other pictures' samples

proc check(
    faulty, mended: seq[byte], status, mendedStatus: JpegStatus, mcus: int, note: string
) =
  ## Both streams give the same picture in every way it can be asked for.
  for scale in JpegScale:
    for fancy in [false, true]:
      for output in [joRgb, joRgba, joStored]:
        let opts = JpegOptions(
          output: output, scale: scale, fancy: fancy, fill: Fill, fillAlpha: FillAlpha
        )
        let where = note & ", " & $scale & " " & $output & " fancy " & $fancy
        var got = newSeq[byte](outputSize(peekJpeg(faulty).info, opts))
        let r = decodeJpeg(dec, faulty, got, opts)
        let (sound, want) = decode(mended, opts, got.len)
        doAssert sound.status == mendedStatus, where & ": mended " & $sound.status
        doAssert r.status == status, where & ": " & $r.status
        doAssert r.mcus == mcus and r.mcusTotal == Mcus,
          where & ": " & $r.mcus & " good MCUs, not " & $mcus
        doAssert got == want, where & ": picture differs"

proc nothingMissing(s: Source, data: seq[byte], note: string) =
  ## Every MCU is decoded or guessed, and nothing behind the last scan is read. Only a store
  ## of all rows still has the state of each at the end.
  var whole: JpegDecoder
  var pixels = newSeq[byte](outputSize(peekJpeg(data).info, JpegOptions()))
  let r =
    decodeImpl(whole, data, JpegTables(), pixels, JpegOptions(), wholeStore = true)
  doAssert r.written == pixels.len
  doAssert whole.rowValid.len == whole.mcusY and whole.rowValid.allIt(it),
    note & ": a row counts as missing"
  doAssert not whole.eoi, note & ": read on behind a whole picture"

func lostUnits(s: Source, scan: int, faults: openArray[int]): seq[bool] =
  ## The units of a scan from a fault to the next marker.
  result = newSeq[bool](s.units(scan))
  for at in faults:
    var u = at
    while u < s.units(scan) and (u == at or s.interval == 0 or u mod s.interval != 0):
      result[u] = true
      inc u

func goodMap(s: Source, scan: int, faults: openArray[int]): seq[bool] =
  ## Which MCUs of the picture have no lost unit.
  result = newSeqWith(Mcus, true)
  for u, lost in s.lostUnits(scan, faults):
    if lost:
      result[s.pictureMcu(scan, u)] = false

func goodMcus(s: Source, scan: int, faults: openArray[int]): int =
  s.goodMap(scan, faults).count(true)

proc goesOn(s: Source, rng: var Lcg) =
  ## Each fault in each scan: in the first unit, in the middle, in the last, and several.
  for fault in Fault:
    for scan in 0 ..< s.scans.len:
      let last = s.units(scan) - 1
      # only the luma table has a code for the symbol that is not allowed
      if fault != dcSymbol or 0 in s.scans[scan]:
        for faults in [@[0], @[9], @[last], @[2, 4, 15]]:
          var wrong, right: seq[seq[byte]] = @[]
          for i in 0 ..< s.scans.len:
            let units = initUnits(s, i, (if i == scan: faults else: @[]), fault, rng)
            wrong.add s.body(units, mended = false)
            right.add s.body(units, mended = true)
          let note =
            $s.layout & " interval " & $s.interval & ", " & $fault & " at " & $faults &
            " of scan " & $scan
          check(
            s.stream(wrong, oddTable = fault == dcSymbol),
            s.stream(right, oddTable = fault == dcSymbol),
            jsDamaged,
            jsOk,
            s.goodMcus(scan, faults),
            note,
          )
          s.nothingMissing(s.stream(wrong, oddTable = fault == dcSymbol), note)

proc filledFrom(s: Source, data: seq[byte], first: int, note: string) =
  ## The MCUs from `first` on are filled, and those before it are opaque.
  let opts = JpegOptions(output: joRgba, fill: Fill, fillAlpha: FillAlpha)
  let (_, pixels) = decodeFull(data, opts)
  let side = 8 * s.lumaBlocks
  for i in 0 ..< pixels.len div 4:
    let (x, y) = (i mod (Cols * side), i div (Cols * side))
    let pixel = pixels[4 * i ..< 4 * i + 4]
    if y div side * Cols + x div side >= first:
      doAssert pixel == @[Fill, Fill, Fill, FillAlpha], note & ": MCU not filled"
    else:
      doAssert pixel[3] == 255, note & ": guess not opaque"

proc dataEnds(s: Source, rng: var Lcg) =
  ## The data ends behind a bad code, some MCUs later, and inside the bad code itself.
  if s.scans.len == 1:
    let note = $s.layout & " interval " & $s.interval
    let units = initUnits(s, 0, [Mcus - 5], acCode, rng)
    let stop = Mcus - 2
    let faulty = s.stream([s.body(units[0 ..< stop], mended = false)])
    let mended = s.stream([s.body(units[0 ..< stop], mended = true)])
    # the last marker is before the fault, so nothing behind it is good
    check(faulty, mended, jsDamaged, jsTruncated, Mcus - 5, note & ", cut")
    s.filledFrom(faulty, stop, note & ", cut")
    # Sixteen ones are bad whatever follows. At one of eight places in their byte the
    # data ends right behind them, and the 17th bit is not there.
    for n in 16 .. 23:
      var sound = initUnits(s, 0, [], acCode, rng)
      let tail = newSeqWith(n, true)
      let ended = s.stream([s.body(sound[0 ..< stop], mended = false, tail)])
      let (r, _) = decodeFull(ended, JpegOptions())
      doAssert r.status == jsDamaged and r.mcus == stop,
        note & ", ends in the code: " & $r.status & " " & $r.mcus

proc byRows(data: openArray[byte], opts: JpegOptions, size: int): seq[byte] =
  ## The picture read in batches of three rows.
  var rows: JpegRows
  let started = startRows(rows, data, opts)
  doAssert started.status == jsOk, $started.status
  let row =
    outputSize(started.info, opts) div
    ((started.info.height + (1 shl ord(opts.scale)) - 1) shr ord(opts.scale))
  var batch = newSeq[byte](3 * row)
  while true:
    let r = nextRows(rows, data, batch)
    if r.written == 0:
      break
    result.add batch[0 ..< r.written]
  doAssert result.len == size

proc checkPixels(
    s: Source, good: seq[bool], shown, left: seq[byte], opts: JpegOptions, note: string
) =
  ## The MCUs that are not good hold the fill, and the good ones away from them have the
  ## pixels they have with the guesses shown.
  let chans =
    case opts.output
    of joRgba, joBgra:
      4
    of joStored:
      (if s.layout == grey: 1 else: 3)
    else:
      3
  let cut = 1 shl ord(opts.scale)
  let mcu = 8 * s.lumaBlocks div cut
  let (w, h) = (Cols * mcu, Rows * mcu)
  doAssert left.len == w * h * chans, note
  for y in 0 ..< h:
    for x in 0 ..< w:
      let at = (y * w + x) * chans
      let pixel = left[at ..< at + chans]
      let (mx, my) = (x div mcu, y div mcu)
      var far = true
      for ny in max(my - 1, 0) .. min(my + 1, Rows - 1):
        for nx in max(mx - 1, 0) .. min(mx + 1, Cols - 1):
          far = far and good[ny * Cols + nx]
      if not good[my * Cols + mx]:
        for j, v in pixel:
          let want = if j == 3: opts.fillAlpha else: opts.fill
          doAssert v == want, note & ": not filled at " & $x & "," & $y
      else:
        doAssert chans < 4 or pixel[3] == 255, note & ": good MCU not opaque"
        if far:
          doAssert pixel == shown[at ..< at + chans], note & ": good MCU differs"

proc checkLeftOut(s: Source, faulty, cut: seq[byte], good: seq[bool], note: string) =
  ## With `fillGuesses`, `faulty` gives the picture of `cut`, at once and by rows.
  let (tabs, rest) = splitTables(faulty)
  var tables: JpegTables
  doAssert readJpegTables(tabs, tables) == jsOk
  for scale in JpegScale:
    for fancy in [false, true]:
      for output in [joRgb, joRgba, joBgra, joStored]:
        var opts = JpegOptions(output: output, scale: scale, fancy: fancy, fill: Fill)
        let where = note & ", " & $scale & " " & $output & " fancy " & $fancy
        let size = outputSize(peekJpeg(faulty).info, opts)
        let (shownResult, shown) = decode(faulty, opts, size)
        let (_, want) = decode(cut, opts, size)
        opts.fillGuesses = true
        let (r, left) = decode(faulty, opts, size)
        doAssert r.status == shownResult.status and r.mcus == shownResult.mcus,
          where & ": " & $r.status & " " & $r.mcus
        doAssert left == want, where & ": guesses not left out"
        s.checkPixels(good, shown, left, opts, where)
        doAssert byRows(faulty, opts, size) == want, where & ": by rows differs"
        let (_, shared) = decode(rest, opts, size, tables, useTables = true)
        doAssert shared == want, where & ": with shared tables differs"
        doAssert decodeJpeg(faulty, opts).pixels == want, where & ": JpegPicture"
  var whole: JpegDecoder
  let opts = JpegOptions(fill: Fill, fillGuesses: true)
  var pixels = newSeq[byte](outputSize(peekJpeg(faulty).info, opts))
  discard decodeImpl(whole, faulty, JpegTables(), pixels, opts, wholeStore = true)
  doAssert pixels == decode(cut, opts, pixels.len)[1], note & ": whole store differs"
  doAssert not whole.eoi, note & ": read on behind a whole picture"
  let path = getTempDir() / "tjpegbadcode.jpg"
  writeFile(path, faulty)
  doAssert readJpeg(path, opts).pixels == pixels, note & ": readJpeg differs"
  removeFile(path)

proc leavesOut(s: Source, rng: var Lcg) =
  for scan in 0 ..< s.scans.len:
    for faults in [@[9], @[2, 4, 15]]:
      var wrong, short: seq[seq[byte]] = @[]
      for i in 0 ..< s.scans.len:
        let here =
          if i == scan:
            faults
          else:
            @[]
        let units = initUnits(s, i, here, acCode, rng)
        wrong.add s.body(units, mended = false)
        short.add s.body(units, mended = true, drop = s.lostUnits(i, here))
      let note =
        $s.layout & " interval " & $s.interval & ", left out at " & $faults & " of scan " &
        $scan
      s.checkLeftOut(s.stream(wrong), s.stream(short), s.goodMap(scan, faults), note)

proc sameEitherWay() =
  ## A file without damage and a progressive one, sound or damaged, have no guesses.
  var streams: seq[seq[byte]] = @[]
  for name in ["grey_1x1_q75", "ycc420_17x33_q75", "progressive_420_7x5"]:
    streams.add fixture(name)
  let progressive = fixture("progressive_420_7x5")
  streams.add progressive[0 ..< progressive.len - 20]
  for at in countdown(progressive.len - 3, progressive.len - 30, 3):
    streams.add patched(progressive, at, 0xFE)
  var damaged = 0
  for i, data in streams:
    if peekJpeg(data).status == jsOk:
      var opts = JpegOptions(output: joRgba, fill: Fill, fillAlpha: FillAlpha)
      let (shown, want) = decodeFull(data, opts)
      opts.fillGuesses = true
      let (r, got) = decodeFull(data, opts)
      doAssert r.status == shown.status and r.mcus == shown.mcus and got == want,
        "stream " & $i & " differs with fillGuesses"
      damaged += ord(r.status != jsOk)
  doAssert damaged > 0, "no damaged progressive stream"

proc main*() =
  sameEitherWay()
  var rng = Lcg(s: 25)
  for layout in Layout:
    for interval in [0, Interval]:
      let s = initSource(layout, interval)
      goesOn(s, rng)
      dataEnds(s, rng)
      leavesOut(s, rng)

when isMainModule:
  main()
