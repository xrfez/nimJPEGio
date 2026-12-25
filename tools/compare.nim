## Compares stored JPEG samples with the machine's libjpeg.
## From the repository's root: `nim r -d:release tools/compare.nim FOLDER [--scales]`.
## If a worker hangs, find its path with `ps -ef` and kill that worker so the run can finish.

import std/[algorithm, json, jsonutils, os, osproc, streams, strformat, strutils]
import ../bench/libjpeg
import ../src/nimJPEGio
from ../src/nimJPEGio/files import readJpegBytes

type
  Expected = enum
    ex12Bit = "12 bits"
    exArithmetic = "arithmetic"
    exLossless = "lossless"
    exSampling = "non-integer sampling ratios"
    exLarge = "over 65500 pixels"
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

  Reply* = object ## Records and diagnostics from a single decode at one scale.
    ours: LocalDecode ## Local status and output dimensions.
    reference: ReferenceDecode ## libjpeg dimensions and sample differences.
    receivedOurs, receivedReference: bool ## Which records the worker completed.
    diagnostic: string ## First diagnostic or a record parsing error.
    lastDiagnostic: string ## Final error after a warning on a nonzero exit.
    exitCode: int ## Worker exit status.

  Outcome* = enum
    ## Comparison result for a single file at one scale.
    coEqual = "equal" ## Samples, dimensions and completion status agree.
    coPixels = "pixels differ" ## Same dimensions, different sample values.
    coSize = "dimensions differ" ## Widths, heights or component counts differ.
    coStatus = "status differs" ## Only one decoder reported damage.
    coOurRefusal = "we refuse and they open" ## Only libjpeg returned pixels.
    coTheirRefusal = "they refuse and we open" ## Only the local decoder returned pixels.
    coBothRefuse = "both refuse" ## Neither decoder returned pixels.
    coPartial = "both partial and different"
      ## Both reported damage and their output differs.
    coFailed = "comparison failed"
      ## A read, worker or record error prevented comparison.

  Summary = object
    differing: int
    byScale: array[JpegScale, array[Outcome, int]]
    expected: array[Expected, int]

const
  Denominators = [1, 2, 4, 8]
  MaxBytes = 1 shl 29
  MaxSamples = 1 shl 29
  MaxSourceBlocks = MaxSamples div 64
  # A legal progressive script can send each bit of each coefficient separately.
  MaxScans = 4096
  OursPrefix = "ours "
  ReferencePrefix = "reference "
  Usage = "Usage: nim r -d:release tools/compare.nim FOLDER [--scales]"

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
    let
      height = int(body[1]) * 256 + int(body[2])
      width = int(body[3]) * 256 + int(body[4])
    frame.components = int(body[5])
    if width > 65500 or height > 65500:
      frame.expected.incl exLarge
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
    when defined(compareFailAfterOurs):
      # Test seam: tcompare builds the tool with this define to check that a failure
      # after our record still ends the worker as coFailed.
      raise newException(IOError, "injected failure after our record")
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

proc probeLibjpeg() =
  let lib = libjpeg.load()
  if lib == nil:
    quit(2)
  defer:
    libjpeg.close(lib)
  var decoder: libjpeg.Decoder
  lib.open(decoder)
  lib.close(decoder)

proc libjpegAvailable(): bool =
  let probe =
    startProcess(getAppFilename(), args = ["--probe"], options = {poStdErrToStdOut})
  defer:
    probe.close()
  let diagnostic = probe.outputStream.readAll().strip()
  result = probe.waitForExit() == 0
  if not result:
    echo "No compatible libjpeg v62 with the memory API found (set LIBJPEG)"
    if diagnostic.len != 0:
      echo diagnostic

proc readReply*(output: string, code: int): Reply =
  ## Reads both records and the first diagnostic, plus the last on a nonzero exit.
  ## An incomplete record makes the comparison fail.
  result = Reply(exitCode: code)
  var last: string
  try:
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
  except ValueError as error:
    # Not `return Reply(...)`: that leaks the strings already read (Nim 2.4.2).
    result = Reply(exitCode: code, diagnostic: error.msg)
    last = ""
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
      if reply.exitCode != 0:
        result.add &" libjpeg=exit({reply.exitCode})"
      elif reply.receivedReference:
        let status = if reply.diagnostic.len == 0: "ok" else: "warning"
        result.add " libjpeg=" & status & sizeText(reply.reference.size)
      else:
        result.add " libjpeg=no result"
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

proc printFile(summary: var Summary, path: string, replies: openArray[Reply]) =
  var
    expected: set[Expected]
    details: seq[string]
  for scale, reply in replies:
    let kind = reply.outcome()
    inc summary.byScale[JpegScale(scale)][kind]
    expected = expected + reply.ours.frame.expected
    # libjpeg's word, not ours: a sound file that we call damaged is a fault of ours.
    let refused = reply.exitCode == 1 and reply.ours.frame.expected == {}
    if refused or reply.receivedReference and reply.diagnostic.len != 0:
      expected.incl exDamaged
    if kind != coEqual:
      details.add reply.replyText(kind, scale)

  if details.len != 0:
    inc summary.differing
    var reasons: seq[string]
    for reason in expected:
      inc summary.expected[reason]
      reasons.add $reason
    let label =
      if reasons.len == 0:
        ""
      else:
        " expected=" & reasons.join(",")
    echo escape(path),
      " [", frameText(replies[0].ours.frame), label, "] ", details.join(" | ")

proc compareAll(paths: seq[string], scales: int): Summary =
  let tool = getAppFilename()
  var
    commands: seq[string]
    replies = newSeq[Reply](paths.len * scales)
  for path in paths:
    for scale in 0 ..< scales:
      commands.add "exec " & quoteShellCommand([tool, "--compare-file", path, $scale])

  proc collect(i: int, worker: Process) =
    # The two short records and libjpeg's diagnostics fit in the pipe until exit.
    replies[i] = readReply(worker.outputStream.readAll(), worker.peekExitCode())

  # A large picture can take a gigabyte in a worker, so not one for every processor.
  discard execProcesses(commands, {poStdErrToStdOut}, n = 4, afterRunEvent = collect)
  for i, path in paths:
    let first = i * scales
    result.printFile(path, replies.toOpenArray(first, first + scales - 1))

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
  ## Sorted .jpg, .jpeg and .jpe paths below folder, including links to files.
  for path in walkDirRec(
    folder, {pcFile, pcLinkToFile}, checkDir = true, skipSpecial = true
  ):
    let lower = path.toLowerAscii
    if lower.endsWith(".jpg") or lower.endsWith(".jpeg") or lower.endsWith(".jpe"):
      result.add path
  result.sort()

proc compareFolder(folder: string, scales: int): int =
  ## Prints the report for the JPEG files below folder. Returns 1 without a usable libjpeg.
  if libjpegAvailable():
    let paths = jpegPaths(folder)
    compareAll(paths, scales).printSummary(paths.len, scales)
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
  quit compareFolder(folder, scales)

when isMainModule:
  let args = commandLineParams()
  if args == @["--probe"]:
    probeLibjpeg()
  elif args.len == 3 and args[0] == "--compare-file":
    try:
      compareFile(args[1], JpegScale(parseInt(args[2])))
    except CatchableError as error:
      quit(error.msg, 3)
  else:
    main(args)
