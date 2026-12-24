## Counts instructions of warmed JPEG operations under Callgrind. See bench/README.md.
## Accepted lines live in one file per GCC under bench/counts/. A redundant loop in
## the YCbCr-to-RGB conversion trips the instruction limit with unchanged output.
## Editing an accepted hash also fails at an unchanged count.

import std/[os, osproc, streams, strformat, strutils, tables, tempfiles]
import nimJPEGio
import ./libjpeg
import ../tests/utils/jpegwrite

{.emit: "#include <valgrind/callgrind.h>".}

template counted(body: untyped) =
  {.emit: "CALLGRIND_START_INSTRUMENTATION;".}
  body
  {.emit: "CALLGRIND_STOP_INSTRUMENTATION;".}

template dumpCount() =
  {.emit: "CALLGRIND_DUMP_STATS;".}

type
  Case = object
    name: string
    encode, progressive, smooth, tiles: bool
    sampling: JpegSubsampling = jss420
    output: JpegOutput = joRgb
    scale: JpegScale
    huffman: JpegHuffman

  Job = object
    name, build, binary: string

const
  Side = 1024
  TileSide = 128
  TileCount = Side * Side div (TileSide * TileSide)
  Quality = 85
  ParallelCases = 4
  FnvOffset = 0xcbf29ce484222325'u64
  Columns = "case build Ir Ir/sample libjpeg-Ir/sample ratio output-hash"
  Cases = [
    Case(name: "decode-seq-420"),
    Case(name: "decode-seq-444", sampling: jss444),
    Case(name: "decode-seq-grey", sampling: jss444, output: joGrey),
    Case(name: "decode-prog-420", progressive: true),
    Case(name: "decode-seq-420-half", scale: jscHalf),
    Case(name: "decode-seq-420-eighth", scale: jscEighth),
    Case(name: "decode-seq-420-rgba", output: joRgba),
    Case(name: "decode-seq-420-smooth", smooth: true),
    Case(name: "tiles-decode-420", tiles: true),
    Case(name: "encode-420-standard", encode: true, huffman: jhStandard),
    Case(name: "encode-420-optimised", encode: true, huffman: jhOptimised),
    Case(name: "encode-420-progressive", encode: true, progressive: true),
    Case(
      name: "encode-444-standard", encode: true, sampling: jss444, huffman: jhStandard
    ),
  ]

func makePixels(side, components, seed: int, smooth: bool): seq[byte] =
  result = newSeq[byte](side * side * components)
  var
    state = 0x2545F4914F6CDD1D'u64 + uint64(seed)
    at = 0
  for y in 0 ..< side:
    for x in 0 ..< side:
      for c in 0 ..< components:
        state = state xor (state shl 13)
        state = state xor (state shr 7)
        state = state xor (state shl 17)
        let ramp = ((x + 2 * y) shr 3) + 40 * c + 16 * seed
        let noise =
          if smooth:
            0
          else:
            int(state shr 60)
        result[at] = byte((ramp + noise) and 255)
        inc at

proc hashBytes(hash: var uint64, bytes: openArray[byte]) =
  for b in bytes:
    hash = (hash xor uint64(b)) * 0x100000001b3'u64

func components(c: Case): int =
  if c.output == joGrey: 1 else: 3

func pictures(c: Case): int =
  if c.tiles: TileCount else: 1

func picturePath(c: Case, scratch: string, seed: int): string =
  scratch / (c.name & "-" & $seed & ".jpg")

proc writePictures(c: Case, scratch: string) =
  # Both builds must see identical JPEGs, including when the fixture writer's
  # floating-point operations could be fused in a v3 build.
  let
    side = if c.tiles: TileSide else: Side
    luma = if c.sampling == jss420: 2 else: 1
    spec = JpegSpec(
      width: side,
      height: side,
      comps: c.components,
      h: [luma, 1, 1],
      v: [luma, 1, 1],
      script: (if c.progressive: skProgressive else: skSequential),
      quality: Quality,
    )
  for seed in 0 ..< c.pictures:
    let jpeg =
      jpegwrite.encodeJpeg(spec, makePixels(side, c.components, seed, c.smooth))
    writeFile(c.picturePath(scratch, seed), jpeg)

proc measureDecode(c: Case, lib: LibJpeg, scratch: string): uint64 =
  var jpegs: seq[seq[byte]]
  for seed in 0 ..< c.pictures:
    let source = readFile(c.picturePath(scratch, seed))
    jpegs.add @(source.toOpenArrayByte(0, source.high))
  let
    opts = JpegOptions(output: c.output, scale: c.scale)
    header = peekJpeg(jpegs[0], opts)
  doAssert header.ok, c.name & ": " & describe(header.status)
  var
    decoder: JpegDecoder
    pixels = newSeq[byte](outputSize(header.info, opts))
  doAssert decodeJpeg(decoder, jpegs[0], pixels, opts).ok
  result = FnvOffset
  for jpeg in jpegs:
    counted:
      let decoded = decodeJpeg(decoder, jpeg, pixels, opts)
    doAssert decoded.ok, c.name & ": " & describe(decoded.status)
    hashBytes(result, pixels)
  dumpCount()

  if lib != nil:
    var
      rival: libjpeg.Decoder
      rivalPixels: seq[byte] = @[]
    lib.open(rival)
    defer:
      lib.close(rival)
    let
      grey = c.output == joGrey
      rgba = c.output == joRgba
      denominator = 1'u32 shl ord(c.scale)
    lib.decode(rival, jpegs[0], grey, rgba, denominator, rivalPixels)
    for jpeg in jpegs:
      counted:
        lib.decode(rival, jpeg, grey, rgba, denominator, rivalPixels)
    dumpCount()

proc measureEncode(c: Case, lib: LibJpeg): uint64 =
  let
    pixels = makePixels(Side, 3, 0, false)
    opts = JpegEncodeOptions(
      layout: jlRgb,
      quality: Quality,
      subsampling: c.sampling,
      huffman: c.huffman,
      progressive: c.progressive,
    )
  var
    encoder: JpegEncoder
    jpeg: seq[byte] = @[]
  doAssert encodeJpeg(encoder, pixels, Side, Side, jpeg, opts) == jsOk
  jpeg.setLen(0)
  counted:
    let status = encodeJpeg(encoder, pixels, Side, Side, jpeg, opts)
  doAssert status == jsOk, c.name & ": " & describe(status)
  dumpCount()
  result = FnvOffset
  hashBytes(result, jpeg)

  if lib != nil:
    var rival: libjpeg.Encoder
    lib.open(rival, pixels.len)
    defer:
      lib.close(rival)
    let
      sampling = if c.sampling == jss420: 2.cint else: 1.cint
      optimise = c.huffman == jhOptimised
    lib.encode(rival, pixels, Side, Quality, sampling, optimise, c.progressive)
    counted:
      lib.encode(rival, pixels, Side, Quality, sampling, optimise, c.progressive)
    dumpCount()

proc measure(name, scratch: string) =
  for c in Cases:
    if c.name == name:
      let lib = libjpeg.load()
      defer:
        libjpeg.close(lib)
      let hash =
        if c.encode:
          measureEncode(c, lib)
        else:
          measureDecode(c, lib, scratch)
      echo Side * Side * c.components, " ", toHex(hash)
      return
  quit "Unknown case " & name

proc instructions(path: string): int64 =
  for line in lines(path):
    if line.startsWith("totals: "):
      return parseBiggestInt(line.substr("totals: ".len))
  raise newException(IOError, "Callgrind did not write instruction totals to " & path)

proc collect(job: Job, process: Process, report: string): string =
  let output = process.outputStream.readAll()
  if process.waitForExit() != 0:
    raise newException(
      IOError, job.name & " " & job.build & " failed under Callgrind\n" & output
    )
  let fields = output.splitWhitespace()
  # Each CALLGRIND_DUMP_STATS writes PATH.1, PATH.2, ... with the counts of that
  # region alone (the first ours, the second libjpeg's). PATH itself stays 0.
  # PATH is `report`, the --callgrind-out-file.
  let
    samples = parseInt(fields[0])
    hash = fields[1]
    ours = instructions(report & ".1")
    rate = float(ours) / float(samples)
  result = &"{job.name} {job.build} {ours} {rate:.3f}"
  if fileExists(report & ".2"):
    let
      rival = instructions(report & ".2")
      rivalRate = float(rival) / float(samples)
      ratio = float(ours) / float(rival)
    result.add &" {rivalRate:.3f} {ratio:.3f}"
  else:
    result.add " - -"
  result.add " " & hash

proc measureBatch(jobs: openArray[Job], scratch: string): seq[string] =
  var processes: seq[Process]
  defer:
    for process in processes:
      discard process.waitForExit()
      process.close()
  for job in jobs:
    let report = scratch / (job.name & "-" & job.build)
    processes.add startProcess(
      "valgrind",
      args = [
        "--quiet",
        "--tool=callgrind",
        "--instr-atstart=no",
        "--callgrind-out-file=" & report,
        job.binary,
        "--measure",
        job.name,
        scratch,
      ],
      options = {poUsePath, poStdErrToStdOut},
    )
  for i, job in jobs:
    result.add collect(job, processes[i], scratch / (job.name & "-" & job.build))

proc version(command: string): string =
  let (output, code) = execCmdEx(command)
  if code != 0:
    raise newException(IOError, command & " failed\n" & output)
  result = output.strip()

proc reading(line: string): tuple[key: string, value: tuple[ir: int64, hash: string]] =
  let fields = line.splitWhitespace()
  if fields.len != 7:
    raise newException(ValueError, "Invalid count row " & line)
  result = (fields[0] & " " & fields[1], (parseBiggestInt(fields[2]), fields[6]))

func countsFile(gcc: string): string =
  "bench/counts/gcc-" & gcc & ".txt"

proc saySkip(path, why: string) =
  echo "Does not judge: ", path, " ", why, "."
  echo "Make it with `nim count -- --accept`, or save the `#` lines and rows above of a run without NAME."

proc compare(path, compiler: string, rows: seq[string]): bool =
  result = true
  if not fileExists(path):
    saySkip(path, "is missing")
  else:
    let saved = readFile(path).splitLines()
    if saved.len == 0 or saved[0] != compiler:
      let named =
        if saved.len == 0:
          "is empty"
        else:
          "names " & saved[0]
      saySkip(path, named)
    else:
      var accepted: Table[string, tuple[ir: int64, hash: string]]
      for line in saved:
        if line.len > 0 and not line.startsWith("#"):
          let (key, value) = reading(line)
          accepted[key] = value
      for line in rows:
        let
          (key, actual) = reading(line)
          expected = accepted[key]
          more = actual.ir * 100 > expected.ir * 103
          changed = actual.hash != expected.hash
          numbers = &"{key} Ir {expected.ir} -> {actual.ir}, hash {expected.hash} -> {actual.hash}"
        if more or changed:
          stderr.writeLine "FAIL ", numbers
          result = false
        elif actual.ir * 100 < expected.ir * 97:
          echo numbers, " (over 3% fewer instructions, consider accepting)"

proc count(filter: string, accept: bool): bool =
  let here = getAppDir()
  var jobs: seq[Job]
  for c in Cases:
    if filter in c.name:
      for build in ["release", "v3"]:
        jobs.add Job(name: c.name, build: build, binary: here / ("count-" & build))
  if jobs.len == 0:
    quit "No count case contains " & filter
  let scratch = createTempDir("callgrind-", "", here)
  defer:
    removeDir(scratch)
  for c in Cases:
    if filter in c.name and not c.encode:
      writePictures(c, scratch)
  let
    gcc = version("gcc -dumpfullversion")
    compiler = &"# gcc {gcc} nim {NimVersion}"
    valgrind = "# " & version("valgrind --version")
    baseline = countsFile(gcc)
  var rows: seq[string]
  for first in countup(0, jobs.high, ParallelCases):
    let last = min(first + ParallelCases - 1, jobs.high)
    for line in measureBatch(jobs.toOpenArray(first, last), scratch):
      rows.add line
  # Printed rows are the file's rows, so a run's output can be saved as the file.
  let body =
    compiler & "\n" & valgrind & "\n# " & Columns & "\n" & rows.join("\n") & "\n"
  stdout.write body
  flushFile(stdout)
  if accept:
    createDir("bench/counts")
    let staged = scratch / "counts.txt"
    writeFile(staged, body)
    moveFile(staged, baseline)
    echo "Accepted ", baseline
    result = true
  else:
    result = compare(baseline, compiler, rows)

when isMainModule:
  let args = commandLineParams()
  try:
    if args.len == 3 and args[0] == "--measure":
      measure(args[1], args[2])
    elif args.len <= 1:
      let
        arg =
          if args.len == 0:
            ""
          else:
            args[0]
        accept = arg == "--accept"
      quit ord(not count(if accept: "" else: arg, accept))
    else:
      quit "Run nim count [NAME | -- --accept]"
  except CatchableError as error:
    quit error.msg
