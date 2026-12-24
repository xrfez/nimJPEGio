## Compares stored JPEG samples with the machine's libjpeg.
## From the repository's root: `nim r -d:release tools/compare.nim FOLDER [--scales]`.
## The `compare` command in config.nims passes FOLDER to `nim` as well, and `nim` takes
## a last argument for the project, which can fail for a folder outside the repository;
## this form runs the tool itself.

import std/[json, jsonutils, os, osproc, streams, strformat, strutils, times]
import ../bench/libjpeg
import ../src/nimJPEGio
from ../src/nimJPEGio/files import readJpegBytes

when defined(posix):
  from std/posix import
    FD_SET, FD_ZERO, RLimit, TFdSet, Timeval, read, select, setrlimit
  var RlimitCore {.importc: "RLIMIT_CORE", header: "<sys/resource.h>".}: cint

type
  Expected = enum
    ex12Bit = "12 bits"
    exArithmetic = "arithmetic"
    exLossless = "lossless"
    exSampling = "non-integer sampling ratios"
    exDamaged = "damaged"

  Sampling = tuple[h, v: int]

  Frame = object
    marker, components, bits, restart: int
    sampling: seq[Sampling]
    expected: set[Expected]

  LocalDecode = object
    frame: Frame
    size: StoredSize
    status: JpegStatus
    inputError: string

  SampleDiff = object
    count, maxDelta: int
    row, column, component: int

  ReferenceDecode = object
    size: StoredSize
    diff: SampleDiff

  Reply* = object
    ours: LocalDecode
    reference: ReferenceDecode
    receivedOurs, receivedReference: bool
    diagnostic: string
    lastDiagnostic: string
    exitCode: int
    stopped: bool

  Outcome* = enum
    coEqual = "equal"
    coPixels = "pixels differ"
    coSize = "dimensions differ"
    coStatus = "status differs"
    coOurRefusal = "we refuse and they open"
    coTheirRefusal = "they refuse and we open"
    coBothRefuse = "both refuse"
    coPartial = "both partial and different"
    coFailed = "comparison failed"

  Job = object
    process: Process
    path: string
    scale: int
    started: float
    output: string
    stopped: bool
    frame: Frame
    expected: set[Expected]
    details: seq[string]

  Summary* = object
    differing: int
    byScale*: array[JpegScale, array[Outcome, int]]
    expected: array[Expected, int]

const
  Denominators = [1, 2, 4, 8]
  MaxBytes = 1 shl 29
  MaxSamples = 1 shl 29
  MaxSourceBlocks = MaxSamples div 64
  # A legal progressive script can send each bit of each coefficient separately.
  MaxScans = 4096
  # A worker that runs longer is stopped: a libjpeg that loops must not stop the run.
  WorkerSeconds = 300.0
  # A worker that writes more than this is stopped: its records are a few hundred bytes.
  MaxWorkerOutput = 1 shl 20
  OursPrefix = "ours "
  ReferencePrefix = "reference "
  Usage = "Usage: nim compare FOLDER [--scales]"

func fractionalSampling(sampling: seq[Sampling]): bool =
  var hMax, vMax: int
  for factor in sampling:
    hMax = max(hMax, factor.h)
    vMax = max(vMax, factor.v)
  for factor in sampling:
    if factor.h > 0 and factor.v > 0:
      if hMax mod factor.h != 0 or vMax mod factor.v != 0:
        return true

proc readFrameSegment(frame: var Frame, marker: int, body: openArray[byte]) =
  frame.marker = marker
  if body.len >= 6:
    frame.bits = int(body[0])
    frame.components = int(body[5])
    for i in 0 ..< min(frame.components, (body.len - 6) div 3):
      let hv = int(body[7 + 3 * i])
      frame.sampling.add (hv shr 4, hv and 15)
    if frame.bits == 12:
      frame.expected.incl ex12Bit
    if fractionalSampling(frame.sampling):
      frame.expected.incl exSampling
  if marker in {0xC9 .. 0xCB, 0xCD .. 0xCF}:
    frame.expected.incl exArithmetic
  if marker in {0xC3, 0xC7, 0xCB, 0xCF}:
    frame.expected.incl exLossless

proc readFrame(data: openArray[byte]): Frame =
  for segment in jpegSegments(data):
    let body = segment.body
    case segment.marker
    of 0xC0 .. 0xC3, 0xC5 .. 0xC7, 0xC9 .. 0xCB, 0xCD .. 0xCF:
      if result.marker == 0:
        result.readFrameSegment(segment.marker, data.toOpenArray(body.a, body.b))
    of 0xDD:
      if body.len == 2:
        result.restart = int(data[body.a]) * 256 + int(data[body.a + 1])
    of 0xCC:
      result.expected.incl exArithmetic
    else:
      discard

proc decodeLocal(
    data: seq[byte], scale: JpegScale, pixels: var seq[byte]
): LocalDecode =
  let opts = JpegOptions(
    output: joStored,
    scale: scale,
    fancy: true,
    maxSamples: MaxSamples,
    maxSourceBlocks: MaxSourceBlocks,
    maxScans: MaxScans,
  )
  var
    dec: JpegDecoder
    decoded = decodeJpeg(dec, data, pixels, opts)
  if decoded.status == jsBufferSize:
    pixels = newSeq[byte](outputSize(decoded.info, opts))
    decoded = decodeJpeg(dec, data, pixels, opts)
  result = LocalDecode(frame: readFrame(data), status: decoded.status)
  pixels.setLen(decoded.written)
  if decoded.written != 0:
    result.size = StoredSize(
      width: outputWidth(decoded.info, scale),
      height: outputHeight(decoded.info, scale),
      components: outputChannels(decoded.info, joStored),
    )
  case decoded.status
  of jsArithmetic:
    result.frame.expected.incl exArithmetic
  of jsLossless:
    result.frame.expected.incl exLossless
  of jsDamaged, jsTruncated, jsNotJpeg, jsBadMarker, jsBadFrame, jsBadTable,
      jsMissingTable, jsBadScan, jsNoScan, jsNoFrame, jsBadSampling:
    result.frame.expected.incl exDamaged
  else:
    discard

proc compareRow(
    diff: var SampleDiff, size: StoredSize, y: int, ours, theirs: openArray[byte]
) =
  let start = y * theirs.len
  for x, sample in theirs:
    let delta = abs(int(ours[start + x]) - int(sample))
    if delta != 0:
      if diff.count == 0:
        diff.row = y
        diff.column = x div size.components
        diff.component = x mod size.components
      inc diff.count
      diff.maxDelta = max(diff.maxDelta, delta)

proc compareFile(path: string, scale: JpegScale) =
  var
    data, pixels: seq[byte]
    ours: LocalDecode
  try:
    let status = readJpegBytes(path, MaxBytes, data)
    if status == jsOk:
      ours = decodeLocal(data, scale, pixels)
    else:
      ours = LocalDecode(status: status, inputError: describe(status))
  except IOError:
    ours = LocalDecode(inputError: getCurrentExceptionMsg())
  stdout.writeLine OursPrefix, toJson(ours)
  stdout.flushFile()
  if ours.inputError.len == 0:
    let lib = libjpeg.load()
    if lib == nil:
      quit("No compatible libjpeg v62 with the memory API found", 2)
    defer:
      libjpeg.close(lib)
    var diff: SampleDiff
    proc checkRow(size: StoredSize, y: int, row: openArray[byte]) =
      if size == ours.size:
        diff.compareRow(size, y, pixels, row)

    let size = lib.decodeStored(data, cuint(Denominators[ord(scale)]), checkRow)
    echo ReferencePrefix, toJson(ReferenceDecode(size: size, diff: diff))

proc launch(exe: string, args: openArray[string]): Process =
  startProcess(exe, args = args, options = {poStdErrToStdOut})

proc probeLibjpeg() =
  let lib = libjpeg.load()
  if lib == nil:
    quit(2)
  defer:
    libjpeg.close(lib)
  var decoder: libjpeg.Decoder
  lib.open(decoder)
  lib.close(decoder)

proc libjpegAvailable(exe: string): bool =
  let probe = launch(exe, ["--probe"])
  defer:
    probe.close()
  let diagnostic = probe.outputStream.readAll().strip()
  result = probe.waitForExit() == 0
  if not result:
    echo "No compatible libjpeg v62 with the memory API found (set LIBJPEG)"
    if diagnostic.len != 0:
      echo diagnostic

proc readReply*(output: string, code: int, stopped: bool): Reply =
  ## Reads a worker's output: its records, the first diagnostic line, and with a
  ## nonzero exit code the last one too.
  result = Reply(exitCode: code, stopped: stopped)
  # The workers emit two short records and libjpeg's standard handler emits at
  # most the first warning and the fatal error. No pixel data go through the pipe.
  var last: string
  for line in output.splitLines():
    if line.startsWith(OursPrefix):
      result.ours = jsonTo(parseJson(line.substr(OursPrefix.len)), LocalDecode)
      result.receivedOurs = true
    elif line.startsWith(ReferencePrefix):
      result.reference =
        jsonTo(parseJson(line.substr(ReferencePrefix.len)), ReferenceDecode)
      result.receivedReference = true
    else:
      let text = line.strip()
      if text.len != 0:
        if result.diagnostic.len == 0:
          result.diagnostic = text
        else:
          # After a warning, the last line is the error that ended the decode.
          last = text
  if code != 0:
    result.lastDiagnostic = last

func outcome*(reply: Reply): Outcome =
  ## Classifies a file by what each side made of it.
  let
    oursOpen = reply.ours.size.width != 0
    oursPartial = reply.ours.status != jsOk
    referencePartial = reply.diagnostic.len != 0
    differentSize = reply.ours.size != reply.reference.size
  # Exit 1 is libjpeg's own error exit; any other code is a crash or a worker that failed.
  if reply.exitCode notin {0, 1} or not reply.receivedOurs or
      reply.ours.inputError.len != 0:
    result = coFailed
  elif reply.exitCode == 1:
    result = if oursOpen: coTheirRefusal else: coBothRefuse
  elif not reply.receivedReference:
    result = coFailed
  elif not oursOpen:
    result = coOurRefusal
  elif oursPartial and referencePartial and
      (differentSize or reply.reference.diff.count != 0):
    result = coPartial
  elif differentSize:
    result = coSize
  elif reply.reference.diff.count != 0:
    result = coPixels
  elif oursPartial != referencePartial:
    result = coStatus
  else:
    result = coEqual

func frameText(frame: Frame): string =
  var kind: string
  case frame.marker
  of 0:
    kind = "unknown"
  of 0xC2, 0xC6, 0xCA, 0xCE:
    kind = "progressive"
  of 0xC3, 0xC7, 0xCB, 0xCF:
    kind = "lossless"
  else:
    kind = "sequential"
  var sampling: seq[string]
  for factor in frame.sampling:
    sampling.add &"{factor.h}x{factor.v}"
  let factors =
    if sampling.len == 0:
      "?"
    else:
      sampling.join("/")
  let bits =
    if frame.bits == 0:
      "?"
    else:
      $frame.bits
  let components =
    if frame.components == 0:
      "?"
    else:
      $frame.components
  result = &"{kind} components={components} sampling={factors} restart={frame.restart} bits={bits}"

func sizeText(size: StoredSize): string =
  if size.width != 0:
    result = &" {size.width}x{size.height}x{size.components}"

func replyText*(reply: Reply, kind: Outcome, scale: int): string =
  ## The line printed for a file that differs at one scale.
  result = &"1/{Denominators[scale]} {kind}"
  if reply.receivedOurs:
    if reply.ours.inputError.len != 0:
      result.add " ours=" & escape(reply.ours.inputError) & " libjpeg=skipped"
    else:
      result.add " ours=" & $reply.ours.status & sizeText(reply.ours.size)
      if reply.stopped:
        result.add " libjpeg=stopped"
      elif reply.exitCode != 0:
        result.add &" libjpeg=exit({reply.exitCode})"
      elif reply.receivedReference:
        let status = if reply.diagnostic.len == 0: "ok" else: "warning"
        result.add " libjpeg=" & status & sizeText(reply.reference.size)
      else:
        result.add " libjpeg=no result"
  elif reply.stopped:
    result.add " worker=stopped"
  else:
    result.add &" worker=exit({reply.exitCode})"
  if reply.diagnostic.len != 0:
    result.add " " & escape(reply.diagnostic)
  if reply.lastDiagnostic.len != 0:
    result.add " " & escape(reply.lastDiagnostic)
  let d = reply.reference.diff
  if d.count != 0:
    result.add &" max={d.maxDelta} differing={d.count}" &
      &" first=(row={d.row},column={d.column},component={d.component})"

proc record(job: var Job, summary: var Summary, reply: Reply) =
  let
    kind = reply.outcome()
    scale = JpegScale(job.scale)
  inc summary.byScale[scale][kind]
  if job.scale == 0:
    job.frame = reply.ours.frame
  job.expected = job.expected + reply.ours.frame.expected
  if reply.receivedReference and reply.diagnostic.len != 0:
    job.expected.incl exDamaged
  if kind != coEqual:
    job.details.add reply.replyText(kind, job.scale)

proc printFile(summary: var Summary, job: Job) =
  if job.details.len != 0:
    inc summary.differing
    var reasons: seq[string]
    for reason in job.expected:
      inc summary.expected[reason]
      reasons.add $reason
    let expected =
      if reasons.len == 0:
        ""
      else:
        " expected=" & reasons.join(",")
    echo escape(job.path),
      " [", frameText(job.frame), expected, "] ", job.details.join(" | ")

when defined(posix):
  proc readChunk(job: var Job): int =
    ## Appends the next bytes the worker has written; 0 at the end of its output.
    var chunk = newString(4096)
    result = read(job.process.outputHandle, addr chunk[0], chunk.len)
    if result < 0:
      raiseOSError(osLastError(), "reading the output of a worker")
    if result > 0:
      job.output.add chunk[0 ..< result]

  proc readReady(job: var Job) =
    ## Appends one chunk of what the worker has written, if any is there, without
    ## waiting: a full pipe must not hold the worker while the others run.
    var
      ready: TFdSet
      nowait: Timeval
    let fd = job.process.outputHandle
    FD_ZERO(ready)
    FD_SET(fd, ready)
    if select(fd + 1, addr ready, nil, nil, addr nowait) > 0:
      discard job.readChunk()

  proc readRest(job: var Job) =
    ## Reads to the end of the output of a worker that has ended.
    while job.readChunk() != 0:
      discard

else:
  proc readReady(job: var Job) =
    discard

  proc readRest(job: var Job) =
    job.output.add job.process.outputStream.readAll()

proc compareAll*(
    exe: string, paths: seq[string], scales: int, limit = WorkerSeconds
): Summary =
  ## Runs a worker per file and scale, at most four at a time. A worker that runs
  ## longer than `limit` seconds, or writes more than `MaxWorkerOutput` bytes, is stopped.
  var
    slots = newSeq[Job](min(paths.len, clamp(countProcessors(), 1, 4)))
    next, finished: int
  defer:
    for job in slots:
      if job.process != nil:
        if job.process.running:
          job.process.kill()
          discard job.process.waitForExit()
        job.process.close()
  while finished < paths.len:
    var progressed = false
    for job in slots.mitems:
      if job.process != nil:
        job.readReady()
        if job.process.running and
            (epochTime() - job.started > limit or job.output.len >= MaxWorkerOutput):
          job.process.kill()
          job.stopped = true
        if job.stopped or not job.process.running:
          let code = job.process.waitForExit()
          job.readRest()
          job.record(result, readReply(job.output, code, job.stopped))
          job.process.close()
          job.process = nil
          inc job.scale
          if job.scale == scales:
            result.printFile(job)
            inc finished
            job = Job()
          progressed = true
      if job.process == nil:
        if job.scale == 0 and next < paths.len:
          job.path = paths[next]
          inc next
        if job.path.len != 0:
          job.process = launch(exe, ["--compare-file", job.path, $job.scale])
          job.started = epochTime()
          job.output = ""
          job.stopped = false
          progressed = true
    if not progressed:
      sleep(10)

proc printSummary(summary: Summary, files, scales: int) =
  let equal = files - summary.differing
  echo &"Summary: {files} files, {equal} equal, {summary.differing} with differences"
  for i in 0 ..< scales:
    var counts: seq[string]
    let scale = JpegScale(i)
    for kind in Outcome:
      counts.add &"{kind}={summary.byScale[scale][kind]}"
    echo &"  1/{Denominators[i]} ", counts.join(", ")
  var counts: seq[string]
  for reason in Expected:
    counts.add &"{reason}={summary.expected[reason]}"
  echo "  Expected differences by file: ", counts.join(", ")

proc jpegPaths*(folder: string): seq[string] =
  ## The .jpg, .jpeg and .jpe files below folder, links to files included.
  for path in walkDirRec(
    folder, {pcFile, pcLinkToFile}, checkDir = true, skipSpecial = true
  ):
    let lower = path.toLowerAscii
    if lower.endsWith(".jpg") or lower.endsWith(".jpeg") or lower.endsWith(".jpe"):
      result.add path

proc compareFolder*(exe, folder: string, scales: int): int =
  ## Prints the report for the JPEG files below folder. Returns 1 without a usable libjpeg.
  if libjpegAvailable(exe):
    let paths = jpegPaths(folder)
    compareAll(exe, paths, scales).printSummary(paths.len, scales)
    result = 0
  else:
    result = 1

proc main(args: seq[string]) =
  var folder: string
  var scales = 1
  for arg in args:
    if arg == "--scales":
      scales = Denominators.len
    elif folder.len == 0:
      folder = arg
    else:
      quit(Usage, 1)
  if folder.len == 0:
    quit(Usage, 1)
  if not dirExists(folder):
    quit("No such folder " & escape(folder), 1)
  quit compareFolder(getAppFilename(), folder, scales)

when isMainModule:
  let args = commandLineParams()
  when defined(posix):
    # A crashing worker may contain both file names and image data.
    var limits: RLimit
    discard setrlimit(RlimitCore, limits)
  if args == @["--probe"]:
    probeLibjpeg()
  elif args.len == 3 and args[0] == "--compare-file":
    compareFile(args[1], JpegScale(parseInt(args[2])))
  else:
    main(args)
