## Guard test: contrib/devcontainer, the container for people who use this repository, keeps up with
## CI. It fails when the Dockerfile's Nim or nph differs from ci.yml's, when CI installs a system
## package the Dockerfile lacks (a line of ci.yml that ends in `# container: not needed` is left out:
## a job the container does not do), when a README no longer names what is there, when the
## Dockerfile lacks the Git line `RUN git config --system --add safe.directory '*'` before USER, or
## when no job of ci.yml runs `docker build` on the folder. CI's job `container` proves that the
## image builds and that the suite passes in it.
## The package scan assumes CI uses no folded `run:` blocks or redirections in its install
## commands, and no step names that look like `apt install` commands.
##
## Seen to fail: the Dockerfile's `ARG NIM_VERSION` changed by hand ("ci.yml uses Nim 2.4.2, the
## Dockerfile 2.4.0").
## Restoring the old `apt-get install` substring search misses other forms and includes comments.
## Disabling the comment cut counted the comment words and `git` in the clang case below.
## Joining continuations before dropping a `#` line returned no packages for the continued
## RUN below (`@[]`, expected `@["clang", "git"]`).
## Removing the Git configuration or moving it below USER fails the Dockerfile order check.
## Matching `#` only at the start of the line misses the packages after an indented comment.
## Dropping `/README.md` from the root README's link fails the link check.
## Commenting out the build step in ci.yml fails the build check.

import std/[os, strutils]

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
  ## True when a line of a workflow runs `docker build` on contrib/devcontainer outside a
  ## comment. The folder may stand anywhere behind the command, with `./` in front or `/` behind.
  const command = "docker build "
  for line in text.splitLines:
    let code = line.uncommented
    let at = code.find(command)
    if at >= 0:
      for word in code.substr(at + command.len).splitWhitespace:
        var folder = word.strip(leading = false, chars = {'/'})
        folder.removePrefix("./")
        if folder == "contrib/devcontainer":
          return true
  false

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
    ("      - run: docker build contrib/devcontainer/", true),
    ("      - run: docker build contrib/devcontainer -t nimjpegio-dev", true),
    ("run: |\n  docker build -t nimjpegio-dev contrib/devcontainer\n  echo done", true),
    ("      # - run: docker build -t nimjpegio-dev contrib/devcontainer", false),
    ("      - run: docker build -t nimjpegio-dev contrib/devcontainer-old", false),
    ("      - run: docker build -t nimjpegio-dev other/devcontainer", false),
    ("      - run: ls contrib/devcontainer && docker build -t nimjpegio-dev .", false),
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

  doAssert nim in page(folder / "README.md"),
    "contrib/devcontainer/README.md does not name Nim " & nim
  doAssert "contrib/devcontainer/README.md" in page(root / "README.md"),
    "README.md does not link to contrib/devcontainer/README.md"

  doAssert ci.buildsFolder,
    "no job of ci.yml runs `docker build` on contrib/devcontainer"

main()
