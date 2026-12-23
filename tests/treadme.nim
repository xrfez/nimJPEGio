## The README's example compiles and runs.
##
## Seen to fail: `describe` misspelt in the example ("undeclared identifier").

import std/[assertions, os, osproc, strutils, tempfiles]

const Root = currentSourcePath().parentDir.parentDir

proc example(readme: string): string =
  ## The text of the first `nim` block.
  var inBlock = false
  for line in readme.splitLines:
    if inBlock:
      if line == "```":
        break
      result.add line
      result.add '\n'
    elif line == "```nim":
      inBlock = true

proc main*() =
  let code = example(readFile(Root / "README.md"))
  doAssert code.len > 0, "the README has no nim example"
  let dir = createTempDir("readme", "")
  defer:
    removeDir(dir)
  writeFile(dir / "example.nim", code)
  copyFile(Root / "tests" / "data" / "jpeg" / "grey_7x5_q75.jpg", dir / "picture.jpg")
  let (output, exitCode) = execCmdEx(
    quoteShell(getCurrentCompilerExe()) & " c -r --hints:off --warnings:off --path:" &
      quoteShell(Root / "src") & " --nimcache:" & quoteShell(dir / "cache") &
      " example.nim",
    workingDir = dir,
  )
  doAssert exitCode == 0, output
  doAssert "7 x 5: no problem" in output, output

when isMainModule:
  main()
