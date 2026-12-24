## Guard test: contrib/devcontainer, the container for people who use this repository, keeps up with
## CI. It fails when the Dockerfile's Nim or nph differs from ci.yml's, when CI installs a system
## package the Dockerfile lacks (a line of ci.yml that ends in `# container: not needed` is left out:
## a job the container does not do), or when a README no longer names what is there. CI's job
## `container` proves that the image builds and that the suite passes in it.
## The package scan assumes CI uses no folded `run:` blocks or redirections in its install
## commands, and no step names that look like `apt install` commands.
##
## Seen to fail: the Dockerfile's `ARG NIM_VERSION` changed by hand ("ci.yml uses Nim 2.4.2, the
## Dockerfile 2.4.0").
## Restoring the old `apt-get install` substring search misses other forms and includes comments.
## Disabling the comment cut counted the comment words and `git` in the clang case below.
## Joining continuations before dropping a `#` line returned no packages for the continued
## RUN below (`@[]`, expected `@["clang", "git"]`).

import std/[os, strutils]

proc installed(text: string): seq[string] =
  ## The packages of every `apt-get install` and `apt install` in `text`, with options before or
  ## after `install`, continuation lines included and comments left out. A `#` line is dropped
  ## before continuations are joined: Docker allows one inside a continued RUN.
  var body = ""
  for line in text.splitLines:
    if not line.startsWith('#'):
      if body.len > 0:
        body.add '\n'
      body.add line
  for line in body.replace("\\\n", " ").splitLines:
    if "# container: not needed" in line:
      continue
    var commentStart = line.len
    for i, ch in line:
      if ch == '#' and (i == 0 or line[i - 1] in Whitespace + {';', '|', '&'}):
        commentStart = i
        break
    let uncommented = line.substr(0, commentStart - 1)
    for command in uncommented.multiReplace(("&&", ";"), ("|", ";")).split(';'):
      var manager, install = false
      for word in command.splitWhitespace:
        if install and not word.startsWith("-"):
          result.add word
        elif word in ["apt", "apt-get"]:
          manager = true
        elif manager and word == "install":
          install = true

block aptPackages:
  let cases = [
    ("sudo apt-get -y install libjpeg-dev", @["libjpeg-dev"]),
    ("sudo apt install -y libjpeg-dev", @["libjpeg-dev"]),
    ("sudo apt-get install -y clang # for asan && apt-get install git", @["clang"]),
    ("sudo apt-get install clang # container: not needed", newSeq[string]()),
    (
      "RUN apt-get show clang && apt install --no-install-recommends \\\n  git",
      @["git"],
    ),
    ("apt-get install -y \\\n# for asan\nclang \\\ngit", @["clang", "git"]),
  ]
  var failures: seq[string]
  for (command, expected) in cases:
    let packages = command.installed
    if packages != expected:
      failures.add(command & " returned " & $packages & ", expected " & $expected)
  doAssert failures.len == 0, "\n" & failures.join("\n")

proc main() =
  let root = currentSourcePath().parentDir.parentDir
  let folder = root / "contrib" / "devcontainer"
  let dockerfile = readFile(folder / "Dockerfile")
  let ci = readFile(root / ".github" / "workflows" / "ci.yml")

  var nim, nph = ""
  for line in dockerfile.splitLines:
    if line.startsWith("ARG NIM_VERSION="):
      nim = line.split('=')[1].strip
    elif line.startsWith("ARG NPH_VERSION="):
      nph = line.split('=')[1].strip
  doAssert nim.len > 0, "the Dockerfile has no ARG NIM_VERSION"
  doAssert nph.len > 0, "the Dockerfile has no ARG NPH_VERSION"
  doAssert "nph/releases/download/v" & nph & "/" in ci,
    "ci.yml does not use nph " & nph & ", the Dockerfile does"
  var seen = 0
  for line in ci.splitLines:
    let at = line.find("nim-version:")
    if at >= 0:
      let version =
        line[at + "nim-version:".len .. ^1].strip(chars = {' ', '\'', '"', '}'})
      doAssert version == nim, "ci.yml uses Nim " & version & ", the Dockerfile " & nim
      inc seen
  doAssert seen > 0, "ci.yml names no nim-version"

  let there = dockerfile.installed
  for package in ci.installed:
    doAssert package in there, "CI installs " & package & ", the Dockerfile does not"

  doAssert nim in readFile(folder / "README.md"),
    "contrib/devcontainer/README.md does not name Nim " & nim
  doAssert "contrib/devcontainer" in readFile(root / "README.md"),
    "README.md does not tell of contrib/devcontainer"
  doAssert "contrib/devcontainer" in ci, "CI does not build contrib/devcontainer"

main()
