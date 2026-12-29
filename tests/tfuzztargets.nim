## Guard test: every fuzz target, `tests/fuzz/f*.nim`, passes `nim check` in each build that its
## header tells of. Nothing else compiles the targets, so a change in src/ could break one
## unnoticed. Needs no clang: nothing is built. A project without tests/fuzz passes.
##
## The builds of a target, each checked by itself, with the switches that the checker sees:
## - each `nim c ...` command of the header; it goes on in the next line after a `\`, or when that
##   line begins with a switch;
## - the target proper: the command with the fuzzer (`-fsanitize=fuzzer` or `--noMain`). When no
##   command has it (a task builds it), a check without any define stands for it, with the other
##   switches of the first command: so a target that needs a define needs its command in the header;
## - for a define that stands in the text only ("use -d:fuzzStandalone to replay files"): the target
##   proper with that define added.
##
## Seen to fail with a target that uses a record field which is gone; with a wrong name put into a
## target, old or new; with a folder without a target; on a target that refuses to build without a
## define of its command, without that command's switches; with a wrong name in the branch of the
## target proper, of a second command and of a define told in the text, when all the header's
## defines went into one check; with `-d=` or `--define` not read as `-d:`;
## with a line not taken on after a `\`.

import std/[algorithm, assertions, os, osproc, sequtils, strutils]

const
  Root = currentSourcePath().parentDir.parentDir
  Seen = [
    "-d", "--define", "-p", "--path", "--cc", "--mm", "--threads", "--panics",
    "--noMain",
  ] ## The switches that change what the checker sees.
  MostJobs = 8

type Check = object
  target: string ## The path from the project root.
  switches: seq[string]
  output: string
  code: int

proc seen(words: seq[string]): seq[string] =
  ## The switches among `words` that the checker sees, without the text's quotes and full stops.
  for word in words:
    let switch = word.strip(chars = {'`', '(', ')', ',', '.', ';'})
    for name in Seen:
      # nim takes `-d:x`, `-d=x` and `--define:x` for the same.
      if switch.startsWith(name & ":") or switch.startsWith(name & "="):
        let short = if name == "--define": "-d" else: name
        result.add short & ":" & switch[name.len + 1 .. ^1]

proc builds(source: seq[string]): seq[seq[string]] =
  ## The switches of each build that the header of a target, `source`, tells of.
  var commands: seq[seq[string]]
  var text: seq[string]
  var inCommand = false
  for line in source:
    if not line.startsWith("##"):
      break
    let words = line[2 .. ^1].splitWhitespace
    if words.len > 1 and words[0] == "nim" and words[1] in ["c", "cpp", "r"]:
      commands.add words
      inCommand = true
    elif inCommand and words.len > 0 and
        (commands[^1][^1] == "\\" or words[0].startsWith("-")):
      commands[^1].add words
    else:
      inCommand = false
      text.add words
  var proper: seq[string]
  let fuzzers = commands.filterIt(it.anyIt("fuzzer" in it or it.startsWith("--noMain")))
  if fuzzers.len > 0:
    proper = fuzzers[0].seen
  elif commands.len > 0:
    proper = commands[0].seen.filterIt(not it.startsWith("-d:"))
  result.add proper
  for command in commands:
    result.add command.seen
  let told = commands.mapIt(it.seen).concat
  for switch in text.seen:
    if switch.startsWith("-d:") and switch notin told:
      result.add proper & switch
  result = result.deduplicate

proc checkBuilds() =
  ## The reading of a header, on one that has every form of it.
  let header = """
## A target. Use `-d=replay` to replay files.
##   nim c --path=src -d:one --define:two --define=three \
##     tests/fuzz/fx.nim --passC:-fsanitize=fuzzer
## or the seeds:
##   nim c -d=seeds
##     --cc:clang tests/fuzz/fx.nim
import x # nim c -d:never
"""
  let proper = @["--path:src", "-d:one", "-d:two", "-d:three"]
  let found = header.splitLines.builds
  doAssert found == @[proper, @["-d:seeds", "--cc:clang"], proper & "-d:replay"], $found
  # No command has the fuzzer: a check without any define stands for the target proper.
  let told = @["## nim c -p:src -d:replay fx.nim"].builds
  doAssert told == @[@["-p:src"], @["-p:src", "-d:replay"]], $told

proc run(check: ptr Check) {.thread.} =
  let args =
    @[getCurrentCompilerExe(), "check", "--hints:off", "--warnings:off"] & check.switches &
    check.target
  (check.output, check.code) =
    execCmdEx(quoteShellCommand(args), {poStdErrToStdOut, poUsePath}, workingDir = Root)
  # ORC keeps a thread's buffer of possible cycles until a collection; a thread that ends
  # with it still allocated leaves it to LeakSanitizer as a leak.
  GC_fullCollect()

proc runEvery(checks: var seq[Check], jobs: int) =
  ## `jobs` at a time: a thread waits for its compiler, so no pipe fills up unread.
  var threads = newSeq[Thread[ptr Check]](jobs)
  for first in countup(0, checks.high, jobs):
    let past = min(first + jobs, checks.len)
    for i in first ..< past:
      createThread(threads[i - first], run, addr checks[i])
    for i in first ..< past:
      joinThread(threads[i - first])

func firstError(output: string): string =
  let found = output.splitLines.filterIt("Error:" in it)
  if found.len > 0:
    found[0]
  else:
    output.strip

proc main() =
  checkBuilds()
  var checks: seq[Check]
  for file in walkFiles(Root / "tests" / "fuzz" / "f*.nim"):
    let target = file.relativePath(Root)
    for switches in toSeq(lines(file)).builds:
      checks.add Check(target: target, switches: switches)
  if checks.len == 0 and not dirExists(Root / "tests" / "fuzz"):
    quit(0) # a project without fuzz targets
  doAssert checks.len > 0, "no fuzz target in tests/fuzz"
  checks.sort(
    proc(a, b: Check): int =
      cmp(a.target, b.target)
  )
  # The tester says how many it runs at once. By hand, its default.
  let jobs = parseInt(getEnv("NIM_TEST_JOBS", $(countProcessors() div 2)))
  runEvery(checks, clamp(jobs, 1, MostJobs))
  let failed = checks.filterIt(it.code != 0)
  if failed.len > 0:
    for check in failed:
      echo check.output
    # Last, one line each: the tester shows only the end of a log.
    for check in failed:
      echo check.target, " ", check.switches.join(" "), ": ", firstError(check.output)
    quit(1)

main()
