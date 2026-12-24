## A progressive scan with restart markers goes on after damage at the next one: what was
## not hit equals the sound decode, a lost interval keeps what the scans before gave it,
## and status and count are exact, at every scale. Every scan of the script is damaged in
## turn as the last one of its stream.
##
## Seen to fail, each with one part of the decoder broken: predictors kept across a restart
## ("empty 0 of scan 0: MCU 3 differs"); an end-of-band run kept across one ("empty 0 of scan 2: MCU 5 differs"); a
## later fault put in place of the first ("two in a scan: jsTruncated").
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
  for scan in [s.scans.high]:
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
  for scan in [s.scans.high]:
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
  ## A later fault in the scan does not replace the first.
  let last = s.scans.high
  var parts = s.parts(last)
  parts[2] = @[]
  parts[^1] = @[]
  let (r, _) = decode(s.withData(last, join(parts)), Plain, s.sound[jscFull].len)
  doAssert r.status == jsDamaged, "two in a scan: " & $r.status

proc main*() =
  for grey in [true, false]:
    let whole = progressive(grey, Interval)
    for n in 1 .. whole.scans.len:
      let stream = whole.stream[0 ..< whole.scans[n - 1].stop] & marker(0xD9)
      let s = initSource(whole.name & ", " & $n & " scans", stream)
      damagedInterval(s)
      cutInterval(s)
      firstFault(s)
      if grey and n > 1:
        keptBlocks(s)

when isMainModule:
  main()
