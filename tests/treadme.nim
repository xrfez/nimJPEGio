## The README's decode, ICC profile, metadata writing and copying examples compile
## and run.
##
## Seen to fail when `describe` was misspelt ("undeclared identifier"), when the
## copying example skipped the density swap, and when it omitted `opts` from `encodeJpeg`.

import std/[assertions, os, osproc, strutils, tempfiles]
import nimJPEGio

const Root = currentSourcePath().parentDir.parentDir

proc examples(readme: string): seq[string] =
  ## The text of each `nim` block.
  var inBlock = false
  for line in readme.splitLines:
    if inBlock:
      if line == "```":
        inBlock = false
      else:
        result[^1].add line & "\n"
    elif line == "```nim":
      inBlock = true
      result.add ""

proc checkCopiedPicture(dir: string) =
  let
    path = dir / "upright.jpg"
    picture = readJpeg(path)
  doAssert picture.status == jsOk, "upright.jpg decode"
  doAssert picture.info.density == JpegDensity(x: 240, y: 300, unit: juInch),
    "upright.jpg JFIF density"
  doAssert picture.orientation == 1, "upright.jpg EXIF orientation"
  let
    jpeg = readFile(path)
    expected = readFile(dir / "profile.icc")
  var profile: seq[byte]
  doAssert readIccProfile(jpeg.toOpenArrayByte(0, jpeg.high), profile) == jsOk,
    "upright.jpg ICC profile"
  doAssert profile == @(expected.toOpenArrayByte(0, expected.high)),
    "upright.jpg ICC profile bytes"

proc run(code, printed: string, checkCopy = false) =
  let dir = createTempDir("readme", "")
  defer:
    removeDir(dir)
  writeFile(dir / "example.nim", code)
  copyFile(Root / "tests" / "data" / "jpeg" / "grey_7x5_q75.jpg", dir / "picture.jpg")
  copyFile(Root / "tests" / "data" / "meta" / "camera.icc", dir / "profile.icc")
  copyFile(Root / "tests" / "data" / "meta" / "camera.jpg", dir / "camera.jpg")
  let (output, exitCode) = execCmdEx(
    quoteShell(getCurrentCompilerExe()) & " c -r --hints:off --warnings:off --path:" &
      quoteShell(Root / "src") & " --nimcache:" & quoteShell(dir / "cache") &
      " example.nim",
    workingDir = dir,
  )
  doAssert exitCode == 0, output
  doAssert printed in output, output
  if checkCopy:
    checkCopiedPicture(dir)

proc main*() =
  let code = examples(readFile(Root / "README.md"))
  doAssert code.len == 5, "the README should have five Nim examples"
  run(code[0], "7 x 5: no problem")
  run(code[1], "the stream does not hold what was asked for")
  run(code[2], "1 x 1: no problem")
  run(code[3], "no problem")
  run(code[4], "16 x 24 at 240.0 x 300.0: no problem", checkCopy = true)

when isMainModule:
  main()
