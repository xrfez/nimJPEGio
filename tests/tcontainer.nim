## Guard test: contrib/devcontainer, the container for people who use this repository, keeps up with
## CI. It fails when the Dockerfile's Nim (version, release, addresses, checksums) or nph (version,
## checksum) differs from ci.yml's, when CI installs a system package the Dockerfile lacks (a line
## of ci.yml that ends in `# container: not needed` is left out: a job the container does not do),
## when a README no longer names what is there, when the Dockerfile lacks the Git line
## `RUN git config --system --add safe.directory '*'` before USER, or when no job of ci.yml runs
## `docker build` on the folder. CI's job `container` proves that the image builds and that the
## suite passes in it.
## The builds matrix also tests the minimum Nim version declared in nimJPEGio.nimble.
## The package scan assumes CI uses no folded `run:` blocks or redirections in its install
## commands, and no step names that look like `apt install` commands.
## Both files name every checksum of Nim, with the same 64 hexadecimal digits, also where only one
## of them uses it (Linux arm64 the Dockerfile; macOS and Windows ci.yml). That it is the checksum
## of the file at either place, only the download itself proves.
##
## Seen to fail: one character changed in either file in NIM_VERSION, NIM_NIGHTLY, each checksum of
## Nim, nph's version or nph's checksum; one digit added to a checksum, or one made a `g`, in both
## files; one character changed in any address of Nim, and one job's second address commented out.
## Restoring the old `apt-get install` substring search misses other forms and includes comments.
## Disabling the comment cut counted the comment words and `git` in the clang case below.
## Joining continuations before dropping a `#` line returned no packages for the continued
## RUN below (`@[]`, expected `@["clang", "git"]`).
## Removing the Git configuration or moving it below USER fails the Dockerfile order check.
## Matching `#` only at the start of the line misses the packages after an indented comment.
## Dropping `/README.md` from the root README's link fails the link check.
## Commenting out the build step in ci.yml fails the build check.
## Misspelling the folder, keeping comments or not asking for `docker build` fails its cases.
## Changing the minimum version in nimJPEGio.nimble alone fails the builds matrix check.

import std/[os, sequtils, strutils]

proc page(path: string): string =
  ## Reads the file with LF line endings even in a CRLF checkout.
  readFile(path).replace("\r\n", "\n")

proc installed(text: string): seq[string] =
  ## The packages of every `apt-get install` and `apt install` in `text`, with options before or
  ## after `install`, continuation lines included and comments left out. A `#` line is dropped
  ## before continuations are joined: Docker allows one inside a continued RUN.
  var body = ""
  for line in text.splitLines:
    if not line.strip(trailing = false).startsWith('#'):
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

proc uncommented(line: string): string =
  ## The line up to the `#` that starts a comment: one at the start or after a space.
  var commentStart = line.len
  for i, ch in line:
    if ch == '#' and (i == 0 or line[i - 1] in Whitespace):
      commentStart = i
      break
  line.substr(0, commentStart - 1)

proc buildsFolder(text: string): bool =
  ## True when the workflow names both `docker build` and contrib/devcontainer outside comments.
  ## This only notices a job that was removed or commented out; the job itself proves the rest.
  var code = ""
  for line in text.splitLines:
    code.add line.uncommented
    code.add '\n'
  "docker build" in code and "contrib/devcontainer" in code

proc setting(text, start: string): string =
  ## What follows `start` on the first line that begins with it, without quotes; else "".
  result = ""
  for line in text.splitLines:
    if line.startsWith(start):
      result = line.substr(start.len).strip(chars = {' ', '\'', '"'})
      break

proc isSha256(text: string): bool =
  ## True for 64 hexadecimal digits.
  text.len == 64 and text.allCharsInSet(HexDigits)

proc addresses(text: string): seq[string] =
  ## The quoted addresses `text` gets an archive of Nim from, in their order, comments left out.
  result = @[]
  for line in text.splitLines:
    for part in line.uncommented.split('"'):
      if part.startsWith("https://") and "/nim-${NIM_VERSION}" in part:
        result.add part

proc checkNimValues(dockerfile, ci: string) =
  ## The version, the release and every checksum of Nim are the same in both files.
  let defaults = ci.multiReplace(("&nimVersion ", ""), ("&nimLinuxX64Sha256 ", ""))
  for name in [
    "NIM_VERSION", "NIM_NIGHTLY", "NIM_SHA256_LINUX_X64", "NIM_SHA256_LINUX_ARM64",
    "NIM_SHA256_MACOSX_ARM64", "NIM_SHA256_WINDOWS_X64",
  ]:
    let
      here = dockerfile.setting("ARG " & name & "=")
      used = defaults.setting("  " & name & ": ")
    doAssert here.len > 0, "the Dockerfile has no ARG " & name
    doAssert used == here, name & ": ci.yml has " & used & ", the Dockerfile " & here
    if "SHA256" in name:
      doAssert here.isSha256, name & " is not a SHA-256: " & here

proc checkNimAddresses(dockerfile, ci: string) =
  ## Each `Nim` step definition names the Dockerfile's two places, in the same order.
  let linux = dockerfile.addresses
  doAssert linux.len == 2, "the Dockerfile does not name two places for Nim"
  # macOS and Windows take the archive from the same places, under names of their own.
  let
    macos = linux.mapIt(it.replace("-${a}", "-macosx_arm64"))
    windows = @[
      linux[0].replace("-${a}.tar.xz", "_x64.zip"),
      linux[1].replace("-${a}.tar.xz", "-windows_x64.zip"),
    ]
  var found: seq[seq[string]] = @[]
  for step in ci.split("name: Nim\n")[1 .. ^1]:
    found.add step.addresses
    doAssert found[^1] in [linux, macos, windows],
      "ci.yml gets Nim from " & $found[^1] & ", the Dockerfile from " & $linux
  for places in [linux, macos, windows]:
    doAssert places in found, "no job of ci.yml gets Nim from " & $places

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
    (
      "RUN apt-get install -y \\\n      # for asan\n      clang \\\n      git",
      @["clang", "git"],
    ),
  ]
  var failures: seq[string]
  for (command, expected) in cases:
    let packages = command.installed
    if packages != expected:
      failures.add(command & " returned " & $packages & ", expected " & $expected)
  doAssert failures.len == 0, "\n" & failures.join("\n")

block dockerBuild:
  let cases = [
    ("      - run: docker build -t nimjpegio-dev contrib/devcontainer", true),
    ("      - run: docker build ./contrib/devcontainer", true),
    ("run: |\n  docker build -t nimjpegio-dev \\\n    contrib/devcontainer", true),
    ("      - run: docker build -t nimjpegio-dev \"contrib/devcontainer\"", true),
    # The step commented out, beside a build of something else.
    (
      "      # - run: docker build contrib/devcontainer\n      - run: docker build -t other .",
      false,
    ),
    # The step missing, the folder still named.
    ("      - run: ls contrib/devcontainer", false),
  ]
  var failures: seq[string]
  for (workflow, expected) in cases:
    let built = workflow.buildsFolder
    if built != expected:
      failures.add(workflow & " returned " & $built & ", expected " & $expected)
  doAssert failures.len == 0, "\n" & failures.join("\n")

proc main() =
  let root = currentSourcePath().parentDir.parentDir
  let folder = root / "contrib" / "devcontainer"
  let dockerfile = page(folder / "Dockerfile")
  let ci = page(root / ".github" / "workflows" / "ci.yml")

  let gitConfig =
    dockerfile.find("\nRUN git config --system --add safe.directory '*'\n")
  let user = dockerfile.find("\nUSER ")
  doAssert gitConfig >= 0 and gitConfig < user,
    "Dockerfile must have the line `RUN git config --system --add safe.directory '*'` " &
      "before USER"

  checkNimValues(dockerfile, ci)
  checkNimAddresses(dockerfile, ci)
  let
    minimum = page(root / "nimJPEGio.nimble").setting("requires \"nim >= ")
    tested = ci.setting("          - version: ")
  doAssert minimum.len > 0 and tested == minimum,
    "builds matrix minimum Nim is " & tested & ", nimJPEGio.nimble requires " & minimum

  let
    nim = dockerfile.setting("ARG NIM_VERSION=")
    nph = dockerfile.setting("ARG NPH_VERSION=")
    nphSum = dockerfile.setting("ARG NPH_SHA256=")
  doAssert nph.len > 0, "the Dockerfile has no ARG NPH_VERSION"
  doAssert "nph/releases/download/v" & nph & "/" in ci,
    "ci.yml does not use nph " & nph & ", the Dockerfile does"
  doAssert nphSum.isSha256 and "\"" & nphSum & "  $RUNNER_TEMP/nph.tar.gz\"" in ci,
    "ci.yml does not check nph against " & nphSum & ", the Dockerfile does"
  doAssert "nim-version:" notin ci,
    "a job of ci.yml gets Nim from an action, not from the places compared here"

  let there = dockerfile.installed
  for package in ci.installed:
    doAssert package in there, "CI installs " & package & ", the Dockerfile does not"

  doAssert nim in page(folder / "README.md"),
    "contrib/devcontainer/README.md does not name Nim " & nim
  doAssert "contrib/devcontainer/README.md" in page(root / "README.md"),
    "README.md does not link to contrib/devcontainer/README.md"

  doAssert ci.buildsFolder,
    "no job of ci.yml runs `docker build` on contrib/devcontainer"

main()
