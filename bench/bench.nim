## Times decoding, encoding and orientation on pictures made in memory.
## `bench/README.md` says how to run it and how to read its lines.

import std/[algorithm, monotimes, os, sequtils, strformat, strutils, times]
import nimJPEGio
import ./libjpeg
import ../tests/utils/jpegwrite

const
  only {.strdefine.} = "" ## run the cases whose name holds this text
  Side = 2048 ## pixels along each side of a large picture
  TileSide = 256
  TileCount = 64
  Quality = 85
  Rounds = 7 ## an odd number, so that the median is one of the rounds
  RoundNs = 100_000_000 ## a round repeats its case for about this long
  BuildMode =
    when defined(danger):
      "danger"
    elif defined(release):
      "release"
    else:
      "debug"
  Scales = [
    (jscFull, "full"), (jscHalf, "half"), (jscQuarter, "quarter"), (jscEighth, "eighth")
  ]

type
  Shape = object ## The layout of a picture: what a case name calls it.
    name: string
    comps: int
    subsampling: JpegSubsampling

  EncodeChoice = object
    name: string
    huffman: JpegHuffman

const
  Shapes = [
    Shape(name: "444", comps: 3, subsampling: jss444),
    Shape(name: "420", comps: 3, subsampling: jss420),
    Shape(name: "grey", comps: 1, subsampling: jss444),
  ]
  Choices = [
    EncodeChoice(name: "optimised", huffman: jhOptimised),
    EncodeChoice(name: "standard", huffman: jhStandard),
  ]

func selected(name: string, wanted: seq[string]): bool =
  wanted.len == 0 or wanted.anyIt(it in name)

func makePixels(side, comps, seed: int): seq[byte] =
  ## A sawtooth gradient with four bits of noise, the same on every run. Another
  ## `seed` gives another picture.
  result = newSeq[byte](side * side * comps)
  var
    state = 0x2545F4914F6CDD1D'u64 + uint64(seed)
    at = 0
  for y in 0 ..< side:
    for x in 0 ..< side:
      for c in 0 ..< comps:
        state = state xor (state shl 13)
        state = state xor (state shr 7)
        state = state xor (state shl 17)
        let ramp = (x + 2 * y) shr 3 + 40 * c + 16 * seed
        result[at] = byte((ramp + int(state shr 60)) and 255)
        inc at

func encodeOptions(shape: Shape, huffman = jhOptimised): JpegEncodeOptions =
  JpegEncodeOptions(
    layout: if shape.comps == 1: jlGrey else: jlRgb,
    quality: Quality,
    subsampling: shape.subsampling,
    huffman: huffman,
  )

proc sequentialJpeg(pixels: seq[byte], side: int, shape: Shape): seq[byte] =
  let status = encodeJpeg(pixels, side, side, result, encodeOptions(shape))
  doAssert status == jsOk, describe(status)

proc progressiveJpeg(pixels: seq[byte], side: int, shape: Shape): seq[byte] =
  let luma = if shape.subsampling == jss420: 2 else: 1
  let spec = JpegSpec(
    width: side,
    height: side,
    comps: shape.comps,
    h: [luma, 1, 1],
    v: [luma, 1, 1],
    script: skProgressive,
    quality: Quality,
  )
  jpegwrite.encodeJpeg(spec, pixels)

proc elapsedNs(start: MonoTime): int64 =
  (getMonoTime() - start).inNanoseconds

proc measure(name: string, samples: int, work: proc()) =
  ## Prints the line of one case. `work` handles `samples` samples a call.
  # The warm-up is not measured; it also finds how many calls fill a round.
  var calls = 0
  let warmUp = getMonoTime()
  while true:
    work()
    inc calls
    if elapsedNs(warmUp) >= RoundNs:
      break

  var rounds: array[Rounds, float] # nanoseconds a sample
  for round in rounds.mitems:
    let start = getMonoTime()
    for _ in 1 .. calls:
      work()
    round = float(elapsedNs(start)) / (float(calls) * float(samples))
  sort(rounds)

  let
    median = rounds[Rounds div 2]
    spread = 100 * (rounds[^1] - rounds[0]) / median
  echo &"{name:<24}{median:9.3f} ns/sample{1000 / median:10.1f} Msample/s" &
    &"  spread {spread:5.1f}%"

proc measurePair(name: string, samples: int, work, rivalWork: proc()) =
  let workBySide = [work, rivalWork]
  var calls = 0
  let warmUp = getMonoTime()
  while true:
    work()
    rivalWork()
    inc calls
    if elapsedNs(warmUp) >= RoundNs:
      break

  var fastest = [high(int64), high(int64)]
  for round in 0 ..< Rounds:
    let first = round mod 2
    for side in [first, 1 - first]:
      let run = workBySide[side]
      let start = getMonoTime()
      for _ in 1 .. calls:
        run()
      fastest[side] = min(fastest[side], elapsedNs(start))
  let
    divisor = float(calls) * float(samples)
    ours = float(fastest[0]) / divisor
    theirs = float(fastest[1]) / divisor
  echo &"{name:<24} nimJPEGio={ours:.3f} libjpeg={theirs:.3f} ns/sample  " &
    &"nimJPEGio/libjpeg={ours / theirs:.3f}x"

proc benchDecode(
    name: string,
    pictures: seq[seq[byte]],
    shape: Shape,
    scale: JpegScale,
    samples: int,
    lib: LibJpeg,
) =
  let
    grey = shape.comps == 1
    opts = JpegOptions(output: if grey: joGrey else: joRgb, scale: scale)
    header = peekJpeg(pictures[0], opts)
  doAssert header.ok, name & ": " & describe(header.status)
  var
    decoder: JpegDecoder
    pixels = newSeq[byte](outputSize(header.info, opts))
  proc decodeOne(jpeg: seq[byte]) =
    let decoded = decodeJpeg(decoder, jpeg, pixels, opts)
    doAssert decoded.status == jsOk, name & ": " & describe(decoded.status)

  proc work() =
    for jpeg in pictures:
      decodeOne(jpeg)

  if lib == nil:
    measure(name, samples, work)
  else:
    var
      rival: libjpeg.Decoder
      rivalPixels: seq[byte]
    lib.open(rival)
    defer:
      lib.close(rival)
    let denominator = 1'u32 shl ord(scale)
    proc rivalWork() =
      for jpeg in pictures:
        lib.decode(rival, jpeg, grey, denominator, rivalPixels)

    let matched = pictures.allIt(
      block:
        decodeOne(it)
        lib.decode(rival, it, grey, denominator, rivalPixels)
        pixels == rivalPixels
    )
    if matched:
      measurePair(name, samples, work, rivalWork)
    else:
      echo name, " skipped (decoded samples differ)"

proc benchDecodes(wanted: seq[string], lib: LibJpeg, ran: var int) =
  for progressive in [false, true]:
    let mode = if progressive: "prog" else: "seq"
    for shape in Shapes:
      let prefix = &"decode-{mode}-{shape.name}-"
      # Making a progressive picture takes a while: only do it if a case needs it.
      if Scales.anyIt(selected(prefix & it[1], wanted)):
        let
          pixels = makePixels(Side, shape.comps, 0)
          jpeg =
            if progressive:
              progressiveJpeg(pixels, Side, shape)
            else:
              sequentialJpeg(pixels, Side, shape)
        for (scale, scaleName) in Scales:
          if selected(prefix & scaleName, wanted):
            benchDecode(prefix & scaleName, @[jpeg], shape, scale, pixels.len, lib)
            inc ran

proc benchEncode(
    name: string,
    pictures: seq[seq[byte]],
    side: int,
    shape: Shape,
    huffman: JpegHuffman,
    lib: LibJpeg,
) =
  let
    opts = encodeOptions(shape, huffman)
    samples = pictures.len * pictures[0].len
  var
    encoder: JpegEncoder
    jpeg: seq[byte]
  proc encodeOne(pixels: seq[byte]) =
    jpeg.setLen(0)
    let status = encodeJpeg(encoder, pixels, side, side, jpeg, opts)
    doAssert status == jsOk, name & ": " & describe(status)

  proc work() =
    for pixels in pictures:
      encodeOne(pixels)

  if lib == nil:
    measure(name, samples, work)
  else:
    var rival: libjpeg.Encoder
    lib.open(rival, pictures[0].len)
    defer:
      lib.close(rival)
    let sampling = if shape.subsampling == jss420: 2.cint else: 1.cint
    proc rivalWork() =
      for pixels in pictures:
        lib.encode(rival, pixels, side, Quality, sampling, huffman == jhOptimised)

    let matched = pictures.allIt(
      block:
        encodeOne(it)
        lib.encode(rival, it, side, Quality, sampling, huffman == jhOptimised)
        rival.matches(jpeg)
    )
    if matched:
      measurePair(name, samples, work, rivalWork)
    else:
      echo name, " skipped (encoded files differ)"

proc benchEncodes(wanted: seq[string], lib: LibJpeg, ran: var int) =
  for shape in Shapes:
    for choice in Choices:
      let name = &"encode-{shape.name}-{choice.name}"
      if shape.comps == 3 and selected(name, wanted):
        let pixels = makePixels(Side, shape.comps, 0)
        benchEncode(name, @[pixels], Side, shape, choice.huffman, lib)
        inc ran

proc benchTiles(wanted: seq[string], lib: LibJpeg, ran: var int) =
  let shape = Shapes[1] # 4:2:0, what photographs usually are
  if selected("tiles-decode-420", wanted):
    var tiles: seq[seq[byte]]
    for i in 0 ..< TileCount:
      let pixels = makePixels(TileSide, shape.comps, i)
      tiles.add sequentialJpeg(pixels, TileSide, shape)
    let samples = TileCount * TileSide * TileSide * shape.comps
    benchDecode("tiles-decode-420", tiles, shape, jscFull, samples, lib)
    inc ran
  if selected("tiles-encode-420", wanted):
    var tiles: seq[seq[byte]]
    for i in 0 ..< TileCount:
      tiles.add makePixels(TileSide, shape.comps, i)
    benchEncode("tiles-encode-420", tiles, TileSide, shape, jhOptimised, lib)
    inc ran

proc benchOrientations(wanted: seq[string], ran: var int) =
  const
    Width = 4000
    Height = 3000
  for channels in [3, 4]:
    let names = toSeq(0 .. 8).mapIt(&"orient-{channels}ch-{it}")
    if names.anyIt(selected(it, wanted)):
      let size = Width * Height * channels
      var src = newSeq[byte](size)
      var dst = newSeq[byte](size)
      for i in 0 ..< size:
        src[i] = byte(i and 255)
      for orientation, name in names:
        if selected(name, wanted):
          doAssert orientPixels(src, Width, Height, channels, orientation, dst) == jsOk
          var fastest = high(int64)
          for _ in 0 ..< Rounds:
            let start = getMonoTime()
            doAssert orientPixels(src, Width, Height, channels, orientation, dst) == jsOk
            fastest = min(fastest, elapsedNs(start))
          echo &"{name:<24}{float(fastest) / 1_000_000:9.3f} ms  best of {Rounds}"
          inc ran

proc main() =
  let args = commandLineParams()
  var
    lib: LibJpeg = nil
    wanted = args.filterIt(it != "--libjpeg")
  if "--libjpeg" in args:
    lib = libjpeg.load()
    if lib == nil:
      echo "No libjpeg v62 with the memory API found"
  defer:
    libjpeg.close(lib)
  if wanted.len == 0 and only.len > 0:
    wanted = @[only]
  let statistic = if lib == nil: "median of" else: "fastest of"
  echo &"nimJPEGio benchmark: {BuildMode} build, Nim {NimVersion} " &
    &"(decoding and encoding use the {statistic} {Rounds} rounds)"
  var ran = 0
  benchDecodes(wanted, lib, ran)
  benchEncodes(wanted, lib, ran)
  benchTiles(wanted, lib, ran)
  benchOrientations(wanted, ran)
  if ran == 0:
    quit "no case has a name holding " & wanted.join(" or ")

main()
