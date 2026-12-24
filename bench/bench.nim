## Times decoding and encoding on pictures made in memory. `bench/README.md` says how to
## run it and how to read its lines.

import std/[algorithm, monotimes, os, sequtils, strformat, strutils, times]
import nimJPEGio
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

proc benchDecode(
    name: string, jpeg: seq[byte], shape: Shape, scale: JpegScale, samples: int
) =
  let opts = JpegOptions(output: if shape.comps == 1: joGrey else: joRgb, scale: scale)
  let header = peekJpeg(jpeg, opts)
  doAssert header.ok, name & ": " & describe(header.status)
  var
    decoder: JpegDecoder
    pixels = newSeq[byte](outputSize(header.info, opts))
  proc work() =
    let decoded = decodeJpeg(decoder, jpeg, pixels, opts)
    doAssert decoded.status == jsOk, name & ": " & describe(decoded.status)

  measure(name, samples, work)

proc benchDecodes(wanted: seq[string], ran: var int) =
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
            benchDecode(prefix & scaleName, jpeg, shape, scale, pixels.len)
            inc ran

proc benchEncode(name: string, shape: Shape, huffman: JpegHuffman) =
  let
    pixels = makePixels(Side, shape.comps, 0)
    opts = encodeOptions(shape, huffman)
  var
    encoder: JpegEncoder
    jpeg: seq[byte]
  proc work() =
    jpeg.setLen(0)
    let status = encodeJpeg(encoder, pixels, Side, Side, jpeg, opts)
    doAssert status == jsOk, name & ": " & describe(status)

  measure(name, pixels.len, work)

proc benchEncodes(wanted: seq[string], ran: var int) =
  for shape in Shapes:
    for choice in Choices:
      let name = &"encode-{shape.name}-{choice.name}"
      if shape.comps == 3 and selected(name, wanted):
        benchEncode(name, shape, choice.huffman)
        inc ran

proc benchTileDecode(name: string, shape: Shape) =
  var
    tiles: seq[seq[byte]]
    samples = 0
  for i in 0 ..< TileCount:
    let pixels = makePixels(TileSide, shape.comps, i)
    tiles.add sequentialJpeg(pixels, TileSide, shape)
    samples += pixels.len
  var
    decoder: JpegDecoder
    pixels = newSeq[byte](TileSide * TileSide * shape.comps)
  let opts = JpegOptions(output: joRgb)
  proc work() =
    for tile in tiles:
      let decoded = decodeJpeg(decoder, tile, pixels, opts)
      doAssert decoded.status == jsOk, name & ": " & describe(decoded.status)

  measure(name, samples, work)

proc benchTileEncode(name: string, shape: Shape) =
  var
    tiles: seq[seq[byte]]
    samples = 0
  for i in 0 ..< TileCount:
    tiles.add makePixels(TileSide, shape.comps, i)
    samples += tiles[i].len
  let opts = encodeOptions(shape)
  var
    encoder: JpegEncoder
    jpeg: seq[byte]
  proc work() =
    for tile in tiles:
      jpeg.setLen(0)
      let status = encodeJpeg(encoder, tile, TileSide, TileSide, jpeg, opts)
      doAssert status == jsOk, name & ": " & describe(status)

  measure(name, samples, work)

proc benchTiles(wanted: seq[string], ran: var int) =
  let shape = Shapes[1] # 4:2:0, what photographs usually are
  if selected("tiles-decode-420", wanted):
    benchTileDecode("tiles-decode-420", shape)
    inc ran
  if selected("tiles-encode-420", wanted):
    benchTileEncode("tiles-encode-420", shape)
    inc ran

proc main() =
  var wanted = commandLineParams()
  if wanted.len == 0 and only.len > 0:
    wanted = @[only]
  echo &"nimJPEGio benchmark: {BuildMode} build, Nim {NimVersion}, " &
    &"median of {Rounds} rounds"
  var ran = 0
  benchDecodes(wanted, ran)
  benchEncodes(wanted, ran)
  benchTiles(wanted, ran)
  if ran == 0:
    quit "no case has a name holding " & wanted.join(" or ")

main()
