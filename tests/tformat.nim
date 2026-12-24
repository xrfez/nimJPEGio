## Guard test: every Nim file is formatted as `nim fmt` leaves it (nph). It only checks and never
## writes: fix a failure with `nim fmt`. nph 0.7 cannot read syntax new in Nim 2.4: name such a
## file under `extend-exclude` in `.nph.toml`.
## Hiding nph from PATH on x86-64 Linux fails with installation instructions.

import std/[os, osproc, strutils]

proc main*() =
  if findExe("nph").len == 0:
    # CI installs nph on Linux only; x86-64 Linux is enough for a check of the text. nph 0.7.0 has
    # no program for arm64 (contrib/devcontainer on a computer with an Apple processor).
    doAssert not (defined(linux) and defined(amd64)),
      "nph, the formatter, is not installed: version 0.7.0 from " &
        "https://github.com/arnetheduck/nph/releases, or use contrib/devcontainer"
    echo "nph is not installed: formatting not checked here"
    return
  let root = currentSourcePath().parentDir.parentDir
  var dirs: seq[string]
  for dir in ["src", "tests", "tools"]:
    if dirExists(root / dir):
      dirs.add dir
  let (output, code) = execCmdEx("nph --check " & dirs.join(" "), workingDir = root)
  doAssert code == 0, "not formatted (run `nim fmt`):\n" & output

when isMainModule:
  main()
