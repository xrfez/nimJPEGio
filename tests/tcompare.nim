## Worker records at each scale and the report from the real comparison tool.
## Seen to fail with the path sort removed, a half record left to raise ValueError,
## and the files printed in reverse order.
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

block realTool:
  let
    dir = createTempDir("tcompare-tool", "")
    root = currentSourcePath().parentDir.parentDir
    tool = dir / "compare"
  defer:
    removeDir(dir)
  let build = execCmdEx(
    quoteShellCommand(
      [
        getCurrentCompilerExe(),
        "c",
        "--hints:off",
        "--warnings:off",
        "--nimcache:" & dir / "cache",
        "-o:" & tool,
        root / "tools" / "compare.nim",
      ]
    )
  )
  doAssert build.exitCode == 0, build.output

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
    for path in fixtures:
      createSymlink(path, dir / path.extractFilename)
    writeFile(cut, readFile(fixtures[0]).substr(0, 1))
    createSymlink(cut, link)
    let report = execCmdEx(command)
    doAssert report.exitCode == 0, report.output
    let lines = report.output.splitLines()
    for i, path in [link, cut]:
      doAssert lines[i].startsWith(escape(path)), lines[i]
      for scale in ["1/1", "1/2", "1/4", "1/8"]:
        doAssert scale & " both refuse" in lines[i], lines[i]
    let n = fixtures.len
    doAssert lines[2] ==
      "Summary: " & $(n + 2) & " files, " & $n & " equal, 2 with differences",
      report.output
