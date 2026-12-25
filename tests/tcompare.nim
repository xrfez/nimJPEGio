## Worker records at each scale and the report from the real comparison tool.
## Seen to fail with the path sort removed, a half record left to raise ValueError,
## and the files printed in reverse order. The cut-file damaged label assertions fail if
## the label is removed from the comparison summary. Seen to fail with compareFile moved
## out of the handler: the injected failure after our record then exits 1, not 3.
## Not on Windows: the comparison uses a POSIX shell and links to the fixtures.

import std/[assertions, os, osproc, strtabs, strutils, tempfiles]
import ../tools/compare

const
  Ours =
    """ours {"frame":{"marker":0,"components":1,"bits":8,"restart":0,""" &
    """"sampling":[],"expected":[]},"size":{"width":1,"height":1,"components":1},""" &
    """"status":0,"inputError":""}""" & "\n"
  Reference =
    """reference {"size":{"width":1,"height":1,"components":1},""" &
    """"diff":{"count":0,"maxDelta":0,"row":0,"column":0,"component":0}}"""
  Refused = Ours.multiReplace(
    ("\"width\":1", "\"width\":0"),
    ("\"height\":1", "\"height\":0"),
    ("\"components\":1", "\"components\":0"),
    ("\"status\":0", "\"status\":2"),
  )
  Different = Reference.replace("\"count\":0", "\"count\":1")

proc checkReply(output: string, code: int, expected: Outcome, detail: string) =
  let reply = readReply(output, code)
  doAssert reply.outcome == expected, $reply.outcome & " for " & output
  for scale, denominator in [1, 2, 4, 8]:
    let text = reply.replyText(expected, scale)
    doAssert text.startsWith("1/" & $denominator & " " & $expected), text
    doAssert detail in text, text

block workerResults:
  checkReply("", 134, coFailed, "worker=exit(134)")
  checkReply("", 3, coFailed, "worker=exit(3)")
  let unreadable =
    Refused.replace("\"inputError\":\"\"", "\"inputError\":\"read error\"")
  checkReply(unreadable, 0, coFailed, "libjpeg=skipped")
  checkReply(Refused & Reference, 0, coOurRefusal, "libjpeg=ok")
  checkReply(Refused, 1, coBothRefuse, "libjpeg=exit(1)")
  checkReply(Ours & "first\nmiddle\nlast\n", 1, coTheirRefusal, "\"first\" \"last\"")
  checkReply(Ours, 134, coFailed, "libjpeg=exit(134)")
  checkReply(Ours & Reference, 134, coFailed, "libjpeg=exit(134)")
  checkReply(Ours & Reference, 0, coEqual, "libjpeg=ok")
  checkReply(Ours & Different, 0, coPixels, "differing=1")
  let warning = readReply(Ours & "first\nlast\n" & Reference, 0)
  doAssert "\"last\"" notin warning.replyText(warning.outcome, 0)

block incompleteRecords:
  checkReply("ours {\"frame\":", 0, coFailed, "comparison failed")
  checkReply(Ours & "reference {", 1, coFailed, "comparison failed")

block sortedPathsWithLinks:
  let dir = createTempDir("tcompare-links", "")
  defer:
    removeDir(dir)
  let
    file = dir / "z.jpg"
    link = dir / "a" / "link.JPE"
  createDir(link.parentDir)
  writeFile(file, "not a picture")
  createSymlink(file, link)
  writeFile(dir / "c.txt", "not a picture")
  let paths = jpegPaths(dir)
  doAssert paths == @[link, file], $paths

proc wideFrame(data: string): string =
  result = data
  var
    position = 2
    sof = -1
  while sof < 0 and position + 3 < data.len:
    if data[position] == '\xFF':
      let marker = ord(data[position + 1])
      let length = ord(data[position + 2]) * 256 + ord(data[position + 3])
      if marker in {0xC0 .. 0xC3, 0xC5 .. 0xC7, 0xC9 .. 0xCB, 0xCD .. 0xCF}:
        sof = position
      else:
        position += 2 + length
    else:
      inc position
  doAssert sof >= 0, "fixture has no frame header"
  result[sof + 7] = chr(255)
  result[sof + 8] = chr(221)

proc buildTool(root, output: string, defines: seq[string] = @[]) =
  let build = execCmdEx(
    quoteShellCommand(
      @[getCurrentCompilerExe(), "c", "--hints:off", "--warnings:off"] & defines &
        @[
          "--nimcache:" & output & ".cache",
          "-o:" & output,
          root / "tools" / "compare.nim",
        ]
    )
  )
  doAssert build.exitCode == 0, build.output

block realTool:
  let
    dir = createTempDir("tcompare-tool", "")
    root = currentSourcePath().parentDir.parentDir
    tool = dir / "compare"
    faulty = dir / "compare-faulty"
  defer:
    removeDir(dir)
  buildTool(root, tool)

  let exception =
    execCmdEx(quoteShellCommand([tool, "--compare-file", "missing.jpg", "bad"]))
  doAssert exception.exitCode == 3, exception.output

  # Built with the seam that fails after our record: the handler must end the worker
  # with exit 3 and the outcome coFailed, not a crash or a refusal.
  buildTool(root, faulty, @["-d:compareFailAfterOurs"])
  let picture = jpegPaths(root / "tests" / "data" / "jpeg")[0]
  let halfway = execCmdEx(quoteShellCommand([faulty, "--compare-file", picture, "0"]))
  doAssert halfway.exitCode == 3, halfway.output
  doAssert halfway.output.startsWith("ours "), halfway.output
  doAssert readReply(halfway.output, halfway.exitCode).outcome == coFailed,
    halfway.output

  let command = quoteShellCommand([tool, dir, "--scales"])
  let missing = execCmdEx(command, env = {"LIBJPEG": dir / "missing.so"}.newStringTable)
  doAssert missing.exitCode == 1 and "No compatible libjpeg" in missing.output,
    missing.output

  if execCmdEx(quoteShellCommand([tool, "--probe"])).exitCode != 0:
    echo "skipped: no compatible libjpeg v62 found (set LIBJPEG to one)"
  else:
    let
      fixtures = jpegPaths(root / "tests" / "data" / "jpeg")
      cut = dir / "z cut's.jpg"
      link = dir / "a.jpeg"
      largeDir = createTempDir("tcompare-large", "")
    defer:
      removeDir(largeDir)
    let large = largeDir / "large.jpg"
    writeFile(large, wideFrame(readFile(fixtures[0])))
    let largeReport = execCmdEx(quoteShellCommand([tool, largeDir]))
    doAssert largeReport.exitCode == 0 and
      "expected=over 65500 pixels" in largeReport.output, largeReport.output
    for path in fixtures:
      createSymlink(path, dir / path.extractFilename)
    writeFile(cut, readFile(fixtures[0]).substr(0, 1))
    createSymlink(cut, link)
    let report = execCmdEx(command)
    doAssert report.exitCode == 0, report.output
    let lines = report.output.splitLines()
    for i, path in [link, cut]:
      doAssert lines[i].startsWith(escape(path)), lines[i]
      doAssert "expected=damaged" in lines[i], lines[i]
      for scale in ["1/1", "1/2", "1/4", "1/8"]:
        doAssert scale & " both refuse" in lines[i], lines[i]
    let n = fixtures.len
    doAssert lines[2] ==
      "Summary: " & $(n + 2) & " files, " & $n & " equal, 2 with differences",
      report.output
    doAssert lines[^2].endsWith("damaged=2"), lines[^2]
