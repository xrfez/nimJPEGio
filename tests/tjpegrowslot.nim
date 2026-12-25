## A picture read through a store of a few MCU rows is the picture read with all of them:
## the same bytes, good MCUs and first fault. The test drives the store itself, band by
## band: it takes a row, decodes it with the scan cursor, judges it and writes the picture
## rows that are ready. Stores of 1, 2, 3 and all MCU rows, every sampling of the list in
## utils/samplings.nim at every scale, smooth and plain, odd sizes and one MCU row alone; sound, with a
## bad code, cut, and with a jump over four MCU rows.
##
## A slot is filled with other samples, and its MCUs are called good, before each use, so
## that anything read from a row that is gone or not there yet shows.
##
## Seen to fail, each with one part broken. The place of a row: its own number taken for its
## slot ("index out of bounds"), the padding told by the slot ("states differ"), a row of
## the scan's MCUs kept for the next one ("index 6"), a neighbour clamped at the store's
## edge and not at the picture's ("accepted"). The last picture row of a band not held back,
## or a missing MCU in the row above or below not looked for ("picture differs"); that row
## held back at the end of the picture too ("rows held back"). A row that is not held:
## decoded (`decodeUntil` ends), marked ("states differ"), transformed ("samples differ"),
## judged ("was judged"), written ("was written"), or enlarged, for each kind and for each
## of its two rows ("accepted").
## Run it also with `-d:jpegChecked` and `-d:danger`.

import std/[assertions, importutils, sequtils]
import nimJPEGio
import nimJPEGio/[decoderstate, layout, markers, scanheader, upsampling]
import nimJPEGio/decoder {.all.}
import nimJPEGio/output {.all.}
import nimJPEGio/progressive {.all.}
import nimJPEGio/sequential {.all.}
import utils/[jpegread, samplings]

privateAccess(JpegDecoder)
privateAccess(RowPlan)
privateAccess(ScanCursor)
privateAccess(SequentialScan)

const
  Seed = 20261226'u64
  Stale = 0xA5'u8 ## what a slot holds before its row is decoded
  Untouched = 0x5A'u8 ## what the output holds before a row is written

# ------------------------------------------------------------------ the store

proc start(data: openArray[byte], opts: JpegOptions): JpegDecoder =
  ## A decoder that stands before the first scan, without a store.
  reset(result, JpegTables(), opts)
  result.pos = 2
  doAssert admitPicture(result, data, high(int)) == jsOk

func slotBytes(d: JpegDecoder, i, row: int): Slice[int] =
  ## Where the samples of MCU row `row` of component `i` have to lie: slots are counted
  ## here in whole MCU rows.
  let c = d.comps[i]
  let size = c.v * c.side * c.stride
  let first = row mod d.mcuRows.count * size
  first .. first + size - 1

proc spoil(d: var JpegDecoder, row: int) =
  ## Leaves the slot of `row` as a row before it might have left it.
  for i in 0 ..< d.ncomp:
    for at in d.slotBytes(i, row):
      d.planes[i][at] = Stale
  let slot = row mod d.mcuRows.count
  d.rowValid[slot] = true
  for mx in 0 ..< d.mcusX:
    d.mcuStates[slot * d.mcusX + mx] = good

proc readByRows(
    data: openArray[byte], opts: JpegOptions, held, size: int, note: string
): tuple[status: JpegStatus, mcus: int, pixels: seq[byte]] =
  ## Reads the picture through a store of `held` MCU rows.
  var d = start(data, opts)
  let plan = planRows(d)
  allocatePicture(d, held)
  prepareRows(d, plan)
  for row in 0 ..< held:
    d.spoil(row)
  var scan: SequentialScan
  doAssert parseSequentialScan(d, data, scan) == jsOk
  var cursor = startScan(d, scan)
  let across = d.mcusPerRow(scan.sel)
  result.pixels = newSeqWith(size, Untouched)
  var written = 0
  for row in 0 ..< d.mcusY:
    if row >= held:
      takeMcuRow(d, row)
      d.spoil(row)
    discard decodeUntil(d, data, cursor, (row + 1) * across)
    result.mcus += judgeMcuRow(d, row)
    let ready = d.readyRows(plan, row + 1)
    doAssert ready >= min((row + 1) * d.mcuH - 1, d.outH), note & ": rows held back"
    emitRows(d, plan, written, ready, result.pixels)
    written = ready
  doAssert written == d.outH, note & ": " & $written & " rows ready at the end"
  doAssert cursor.m >= cursor.total, note & ": the scan has not ended"
  result.status = cursor.fault

func needsTwo(d: JpegDecoder, plan: RowPlan): bool =
  plan.reachesOver and d.mcusY > 1

proc check(data: openArray[byte], opts: JpegOptions, status: JpegStatus, note: string) =
  ## Every size of the store that the picture can be read with.
  let size = outputSize(peekJpeg(data).info, opts)
  let (whole, pixels) = decode(data, opts, size)
  doAssert whole.status == status, note & ": " & $whole.status
  var d = start(data, opts)
  let least = if d.needsTwo(planRows(d)): 2 else: 1
  for held in deduplicate([1, 2, 3, d.mcusY]):
    if held in least .. d.mcusY:
      let where = note & ", " & $held & " of " & $d.mcusY & " rows held"
      let got = readByRows(data, opts, held, size, where)
      doAssert got.status == status, where & ": " & $got.status
      doAssert got.mcus == whole.mcus,
        where & ": " & $got.mcus & " good MCUs, not " & $whole.mcus
      doAssert got.pixels == pixels, where & ": picture differs"

proc checkScales(data: openArray[byte], comps: int, status: JpegStatus, note: string) =
  ## Every scale, smooth and plain. The damaged ones show their fill, and go bottom-up.
  for scale in JpegScale:
    for fancy in [false, true]:
      var opts = JpegOptions(scale: scale, fancy: fancy, output: joStored)
      if status != jsOk:
        opts.fill = 0x33
        opts.fillAlpha = 0x77
        opts.bottomUp = true
        if comps == 3:
          opts.output = joRgba
      check(data, opts, status, note & ", " & $scale & " fancy " & $fancy)

proc sameByRows() =
  ## Three MCUs across, the last cut; the last row whole but one pixel, or one pixel high.
  var rng = Lcg(s: Seed)
  for (name, sampling) in Samplings:
    let (hMax, vMax) = sampling.maxima
    let width = 8 * hMax * 3 - 5
    let mcuH = 8 * vMax
    for height in [mcuH - 1, 2 * mcuH - 1, 3 * mcuH + 1, 5 * mcuH - 7]:
      let data = stream(sampling, width, height, 0, rng)
      checkScales(data, sampling.len, jsOk, name & " " & $width & "x" & $height)

proc sameWithDamage() =
  ## Eleven MCU rows of three MCUs. The intervals of a jump are two MCU rows of a scan
  ## that interleaves, the others end inside a row.
  const Rows = 11
  var rng = Lcg(s: Seed)
  for (name, sampling) in Samplings:
    let (hMax, vMax) = sampling.maxima
    let (width, height) = (8 * hMax * 3 - 5, 8 * vMax * Rows - 3)
    let plain = stream(sampling, width, height, 0, rng)
    checkScales(plain.withBadCode, sampling.len, jsDamaged, name & ", bad code")
    checkScales(plain.cut, sampling.len, jsTruncated, name & ", cut")
    let marked = stream(sampling, width, height, 5, rng)
    checkScales(marked.withBadCode, sampling.len, jsDamaged, name & ", bad code healed")
    checkScales(marked.cut, sampling.len, jsTruncated, name & ", cut with markers")
    let units =
      if sampling.len > 1:
        6
      else:
        6 * hMax * vMax
    let jump = stream(sampling, width, height, units, rng).withoutIntervals(1, 2)
    checkScales(jump, sampling.len, jsDamaged, name & ", jump")

# ------------------------------------------------------------------ rows not held

proc planeRows(d: JpegDecoder, row: int): array[4, seq[byte]] =
  for i in 0 ..< d.ncomp:
    result[i] = d.planes[i][d.slotBytes(i, row)]

proc stateRows(d: JpegDecoder, row: int): array[4, seq[BlockState]] =
  for i in 0 ..< d.ncomp:
    let size = d.comps[i].v * d.comps[i].gridW
    let first = row mod d.mcuRows.count * size
    result[i] = d.states[i][first ..< first + size]

proc decodeStops() =
  ## The scan stops before a row that is not held, whatever the limit, and a row that is
  ## gone is neither judged nor written.
  var rng = Lcg(s: Seed)
  let data = stream(@[(2, 2), (1, 1), (1, 1)], 43, 16 * 5, 0, rng)
  let opts = JpegOptions(output: joStored, fancy: false)
  var whole = start(data, opts)
  allocatePicture(whole, whole.mcusY)
  doAssert runScan(whole, data) == jsOk
  var d = start(data, opts)
  allocatePicture(d, 2)
  let plan = planRows(d)
  prepareRows(d, plan)
  var scan: SequentialScan
  doAssert parseSequentialScan(d, data, scan) == jsOk
  var cursor = startScan(d, scan)
  for row in 2 .. d.mcusY:
    doAssert decodeUntil(d, data, cursor, high(int)) == (row == d.mcusY)
    doAssert cursor.m == row * d.mcusX,
      "held to " & $row & ": cursor at MCU " & $cursor.m
    for at in [row - 2, row - 1]:
      doAssert d.planeRows(at) == whole.planeRows(at),
        "row " & $at & " was written over"
      doAssert judgeMcuRow(d, at) == d.mcusX
    if row < d.mcusY:
      let states = d.mcuStates
      doAssert judgeMcuRow(d, row) == 0 and judgeMcuRow(d, row - 3) == 0,
        "a row that is not held was judged"
      doAssert d.mcuStates == states
      takeMcuRow(d, row)
  var dst = newSeqWith(outputSize(d.info, opts), Untouched)
  emitRows(d, plan, 0, d.outH, dst)
  let kept = 3 * d.mcuH * d.outW * 3
  doAssert dst[0 ..< kept].allIt(it == Untouched), "a row that is not held was written"
  let (_, pixels) = decode(data, opts, dst.len)
  doAssert dst[kept .. ^1] == pixels[kept .. ^1], "the rows held differ"

proc scanBehind() =
  ## A cursor before the first row held decodes nothing.
  var rng = Lcg(s: Seed)
  let data = stream(@[(1, 1)], 24, 40, 0, rng)
  var d = start(data, Stored)
  allocatePicture(d, 1)
  takeMcuRow(d, 1)
  let planes = d.planes
  var scan: SequentialScan
  doAssert parseSequentialScan(d, data, scan) == jsOk
  var cursor = startScan(d, scan)
  doAssert not decodeUntil(d, data, cursor, cursor.total)
  doAssert cursor.m == 0 and d.planes == planes, "a row above the store was decoded"

proc progressiveBand(data: openArray[byte], opts: JpegOptions, held, first: int): auto =
  ## A progressive picture of which the planes hold `held` MCU rows from `first` on.
  var d = start(data, opts)
  allocatePicture(d, held)
  for row in held ..< first + held:
    takeMcuRow(d, row)
  var more = true
  while more:
    discard runProgScan(d, data)
    more = not d.progressiveComplete and walk(d, data) == jsOk and not d.eoi
  finishProgressive(d)
  result = d

proc progressiveRows() =
  ## The coefficients of all rows are there. States and samples are kept for the rows held.
  var pixels: seq[byte] = @[]
  var rng = Lcg(s: Seed)
  const (Width, Height) = (43, 16 * 4 + 5)
  for _ in 1 .. Width * Height * 3:
    pixels.add byte(rng.next() and 255)
  var data: seq[byte] = @[]
  let write = JpegEncodeOptions(progressive: true)
  doAssert encodeJpeg(pixels, Width, Height, data, write) == jsOk
  let spans = data.scanSpans
  # cut in the first scan, which gives the blocks their state: the lower rows are missing
  for stream in [data, data[0 ..< (spans[0].hdrEnd + spans[0].stop) div 2]]:
    for scale in JpegScale:
      let opts = JpegOptions(scale: scale, output: joStored)
      let whole = progressiveBand(stream, opts, peekJpeg(data).mcusTotal div 3, 0)
      for held in 1 .. whole.mcusY:
        for first in 0 .. whole.mcusY - held:
          let d = progressiveBand(stream, opts, held, first)
          let where = "progressive, " & $scale & ", " & $held & " rows from " & $first
          for row in first ..< first + held:
            doAssert d.stateRows(row) == whole.stateRows(row), where & ": states differ"
            for i in 0 ..< d.ncomp:
              # samples of missing blocks are what the store held before
              if missing notin whole.stateRows(row)[i]:
                doAssert d.planeRows(row)[i] == whole.planeRows(row)[i],
                  where & ": samples differ"

func sources(c: Comp, kind, y, mcuH: int): seq[int] =
  ## The rows of the component that output row `y` is made of.
  let last = c.ch - 1
  case kind
  of KindCopy:
    @[y]
  of KindH2V1:
    @[min(y, last)]
  of KindRepeat:
    @[min(y * c.v * c.side div mcuH, last)]
  else:
    let near = min(y div 2, last)
    let far =
      if y mod 2 == 0:
        near - 1
      else:
        near + 1
    @[near, far.clamp(0, last)]

proc enlargedRows() =
  ## Four MCU rows of four sample rows each, of which 13 rows are the picture's. A row is
  ## made only when the plane holds every row it takes samples from, and is then the row
  ## made from the whole plane.
  const (McuRows, V, Side, Stride, GridW) = (4, 2, 2, 8, 4)
  var rng = Lcg(s: Seed)
  let plane = newSeqWith(McuRows * V * Side * Stride, byte(rng.next() and 255))
  let states = newSeqWith(McuRows * V * GridW, BlockState(rng.next() mod 3))
  let xmap = toSeq(0 ..< 10).mapIt(int32(it div 2))
  let mcuH = 2 * V * Side
  var whole = Comp(
    h: 2,
    v: V,
    side: Side,
    stride: Stride,
    gridW: GridW,
    gridH: McuRows * V,
    cw: 5,
    ch: 13,
  )
  whole.resident = residentRows(RowBand(count: McuRows), V, Side)
  for held in 1 .. McuRows:
    for first in 0 .. McuRows - held:
      var c = whole
      c.resident = residentRows(RowBand(first: first, count: held), V, Side)
      var ring = newSeqWith(held * V * Side * Stride, Stale)
      var ringStates = newSeqWith(held * V * GridW, good)
      for row in first ..< first + held:
        const (Samples, Blocks) = (V * Side * Stride, V * GridW)
        for i in 0 ..< Samples:
          ring[row mod held * Samples + i] = plane[row * Samples + i]
        for i in 0 ..< Blocks:
          ringStates[row mod held * Blocks + i] = states[row * Blocks + i]
      let rows = first * V * Side ..< (first + held) * V * Side
      for kind in [KindCopy, KindH2V1, KindH2V2, KindH1V2, KindRepeat]:
        let w = if kind in {KindCopy, KindH1V2}: 5 else: 10
        for y in 0 ..< mcuH * McuRows:
          let where = "kind " & $kind & ", row " & $y & " of rows " & $rows
          let made = c.sources(kind, y, mcuH).allIt(it in rows)
          for guarded in [false, true]:
            if not guarded or kind in {KindH2V1, KindH2V2, KindH1V2}:
              var got, want = newSeqWith(10, Untouched)
              var accepted: bool
              if guarded:
                accepted = upsampleGuarded(c, ring, ringStates, y, kind, got)
                discard upsampleGuarded(whole, plane, states, y, kind, want)
              else:
                accepted = upsampleRow(c, ring, xmap, mcuH, w, y, kind, got)
                discard upsampleRow(whole, plane, xmap, mcuH, w, y, kind, want)
              doAssert accepted == made,
                where & (if accepted: " accepted" else: " refused")
              if made:
                doAssert got == want, where & ": samples differ"
              else:
                doAssert got.allIt(it == Untouched), where & ": refused but written"

when isMainModule:
  enlargedRows()
  decodeStops()
  scanBehind()
  progressiveRows()
  sameByRows()
  sameWithDamage()
