## Guard test: every fuzz target, `tests/fuzz/f*.nim`, passes `nim check` with the switches of its
## header's build command that the checker sees. Nothing else compiles the targets, so a change
## in src/ could break one unnoticed. Needs no clang: nothing is built.
## Seen to fail with a target that uses a record field which is gone, with a wrong name put into
## a target, old or new, with a folder without a target, and, on a target that refuses to build
## without a define of its header, without the header's switches.

import std/[algorithm, assertions, os, osproc, sequtils, strutils]

const
  Root = currentSourcePath().parentDir.parentDir
  Seen = [
    "-d:", "--define:", "-p:", "--path:", "--cc:", "--mm:", "--threads:", "--panics:",
    "--noMain:",
  ] ## How the switches begin that change what the checker sees.
  MostJobs = 8

type Check = object
  target: string ## The path from the project root.
  output: string
  code: int

proc switches(target: string): seq[string] =
  ## Taken from the whole header: a command may run over several lines, or be told in prose.
  for line in lines(Root / target):
    if not line.startsWith("##"):
      break
    for word in line.splitWhitespace:
      if Seen.anyIt(word.startsWith(it)):
        result.add word.strip(leading = false, chars = {',', '.'})

proc run(check: ptr Check) {.thread.} =
  let args =
    @[getCurrentCompilerExe(), "check", "--hints:off", "--warnings:off"] &
    switches(check.target) & check.target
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
  var checks: seq[Check]
  for file in walkFiles(Root / "tests" / "fuzz" / "f*.nim"):
    checks.add Check(target: file.relativePath(Root))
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
      echo check.target, ": ", firstError(check.output)
    quit(1)

main()
