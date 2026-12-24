## Checks the generated API reference and runs the Markdown examples.
## Seen to fail after editing the generated reference and misspelling `describe`.
## The copying example was also checked with its density swap, ICC segment and
## orientation update removed separately. Removing the `jsAbsent` table row
## fails the status coverage check.

import std/[assertions, os, osproc, strutils]
import nimJPEGio
import ../tools/apidoc

type Place = enum
  text ## an ordinary line
  fence ## the line that opens or closes a code block
  code ## a line of a block that is no whole Nim example
  example ## a line of a whole Nim example

iterator places(page: string): (Place, string) =
  ## Each line of `page` with where it stands. A block opens with three or more backticks or
  ## tildes and closes with at least as many of the same; its first word is the language.
  var open = ""
  var inside = text
  for line in readFile(page).splitLines:
    let bare = line.strip
    var mark = ""
    if bare.startsWith("```") or bare.startsWith("~~~"):
      mark =
        bare[0].repeat(bare.len - bare.strip(trailing = false, chars = {bare[0]}).len)
    let info = bare[mark.len .. ^1].splitWhitespace
    if open.len == 0 and mark.len > 0:
      open = mark
      inside = if info.len == 1 and info[0].toLowerAscii == "nim": example else: code
      yield (fence, line)
    elif open.len > 0 and mark.startsWith(open) and info.len == 0:
      open = ""
      yield (fence, line)
    elif open.len > 0:
      yield (inside, line)
    else:
      yield (text, line)

proc examples(page: string): string =
  ## The page's examples as one program; "" without any.
  var imports, body: string
  var before = text
  for place, line in page.places:
    if place == example:
      if before != example:
        body.add "\nblock:\n  discard\n"
      if line.startsWith("import ") or line.startsWith("from "):
        imports.add line & "\n"
      else:
        body.add "  " & line & "\n"
    before = place
  if body.len > 0:
    result = imports & body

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

proc checkStatuses(page: string) =
  var statuses: set[JpegStatus]
  for place, line in page.places:
    if place == text and line.startsWith("| `js"):
      let name = line.split('|', maxsplit = 2)[1].strip(chars = {' ', '`'})
      for status in JpegStatus:
        if name == $status:
          statuses.incl status
  for status in JpegStatus:
    doAssert status in statuses, page.extractFilename & " has no row for " & $status

proc main*() =
  let root = currentSourcePath().parentDir.parentDir
  var pages = @[root / "README.md"]
  for page in walkDirRec(root / "docs"):
    if page.endsWith(".md"):
      pages.add page

  when not defined(windows): # the compiler words some effects by platform
    doAssert readFile(root / "docs" / "api.md") == apiText(root),
      "docs/api.md is out of date: run `nim apidoc`"

  checkStatuses(root / "docs" / "limits.md")

  # The dependencies, as nim.cfg gives them.
  var paths = @["--path:" & root / "src"]
  for line in lines(root / "nim.cfg"):
    if line.startsWith("--path:"):
      paths.add "--path:" & root / line["--path:".len .. ^1].strip(chars = {'"', ' '})

  let scratch = getTempDir() / "nimJPEGio-pages-" & $getCurrentProcessId()
  createDir(scratch)
  defer:
    removeDir(scratch)
  for i, page in pages:
    let run = scratch / "run" & $i
    let program = page.examples
    if program.len == 0:
      continue
    createDir(run)
    copyFile(root / "tests/data/jpeg/grey_7x5_q75.jpg", run / "picture.jpg")
    copyFile(root / "tests/data/meta/camera.icc", run / "profile.icc")
    copyFile(root / "tests/data/meta/camera.jpg", run / "camera.jpg")
    let file = scratch / "page" & $i & ".nim"
    writeFile(file, program)
    let (output, code) = execCmdEx(
      quoteShellCommand(
        @[getCurrentCompilerExe(), "r", "--hints:off", "--warnings:off"] & paths &
          @["--nimcache:" & scratch / "cache" & $i, file]
      ),
      workingDir = run,
    )
    doAssert code == 0,
      "the examples of " & page.relativePath(root) & " fail:\n" & output
    if page == root / "README.md":
      checkCopiedPicture(run)
  doAssert examples(root / "README.md").len > 0, "README.md has no example"

when isMainModule:
  main()
