## Guard test for tests/tester.nim, run on a copy beside throwaway test files: a quoted
## --flags value with a space stays one compiler argument; a file that fails and then passes
## keeps the failing run's output; every compile and every run gets its own temporary
## directory, between files, retries and testers, and the tester removes them; only a file the
## tester killed is reported as timed out (one that exits 124 itself is not), and it is killed,
## not waited for; bad options and a -r in --flags are argument errors.
## Restoring the last-value assignment for --flags drops the define from the first group.

import std/[algorithm, os, osproc, sequtils, strutils]

proc main() =
  let fx = getTempDir() / "nimJPEGio-ttester-" & $getCurrentProcessId()
  let tests = fx / "tests"
  let spaced = fx / "dir with space"
  let state = fx / "state"
  removeDir(fx)
  for d in [tests, spaced, state]:
    createDir(d)
  copyFile(currentSourcePath().parentDir / "tester.nim", tests / "tester.nim")
  writeFile(spaced / "spacemod.nim", "proc spaced*(): int = 7\n")
  writeFile(
    tests / "tquoted.nim",
    "import spacemod\nstatic: doAssert defined(something), \"first --flags value was dropped\"\n" &
      "doAssert spaced() == 7\n",
  )
  # Records the temporary directory its compile saw (TMPDIR, read at compile time).
  const compiled = """
const compileTmp = getEnv("TMPDIR")
block:
  let f = open(getEnv("FX_STATE") / "cdirs", fmAppend)
  f.writeLine compileTmp
  f.close
"""
  # Each records its temporary directory; it must be empty, and is left with a file in it.
  for n in ["ta", "tb"]:
    writeFile(
      tests / n & ".nim",
      """
import std/[os, sequtils]
""" & compiled & """
let t = getTempDir()
doAssert toSeq(walkDir(t)).len == 0, "temporary directory not empty: " & t
writeFile(t / "probe", "x")
let f = open(getEnv("FX_STATE") / "dirs", fmAppend)
f.writeLine t
f.close
""",
    )
  writeFile(
    tests / "tflaky.nim",
    """
import std/os
""" & compiled & """
let mark = getEnv("FX_STATE") / "flaky.mark"
if not fileExists(mark):
  writeFile(mark, "")
  echo "FIRST-RUN-DIAGNOSTIC"
  quit 1
echo "second run ok"
""",
  )
  putEnv("FX_STATE", state)
  putEnv("XDG_CACHE_HOME", fx / "cache")
  let cache = fx / "cache" / "nim" / "nimJPEGio-tests"
  proc tester(args: string): (string, int) =
    execCmdEx(
      quoteShell(getCurrentCompilerExe()) & " c -r --hints:off --warnings:off -o:" &
        quoteShell(tests / "tester".addFileExt(ExeExt)) & " " &
        quoteShell(tests / "tester.nim") & " " & args
    )

  try:
    let (out1, code1) =
      tester("--flags:-d:something " & quoteShell("--flags:--path:\"" & spaced & "\""))
    doAssert code1 == 0, "first tester run failed:\n" & out1
    doAssert "PASS   tquoted" in out1, out1
    doAssert "FLAKY  tflaky" in out1, out1
    doAssert "FIRST-RUN-DIAGNOSTIC" in out1,
      "the failing run's output is not shown:\n" & out1
    doAssert "FIRST-RUN-DIAGNOSTIC" in readFile(cache / "tflaky.fail.log")
    doAssert "second run ok" in readFile(cache / "tflaky.log")
    let (out2, code2) =
      tester("ta tflaky") # tflaky passes now: its old failure log goes
    doAssert code2 == 0, "second tester run failed:\n" & out2
    doAssert not fileExists(cache / "tflaky.fail.log"), "a stale failure log was kept"
    let dirs = readFile(state / "dirs").strip.splitLines
    doAssert dirs.len == 3, $dirs # ta and tb, then ta again
    doAssert dirs.deduplicate.len == 3,
      "a temporary directory was shared: " & $dirs.sorted
    # Compiles: ta, tb, tflaky and its retry, then ta and tflaky again.
    let cdirs = readFile(state / "cdirs").strip.splitLines
    doAssert cdirs.len == 6, $cdirs
    doAssert (cdirs & dirs).deduplicate.len == 9,
      "a compile's temporary directory was shared: " & $cdirs.sorted
    for d in cdirs & dirs:
      doAssert d.len > 0 and not dirExists(d), "temporary directory left behind: " & d
    # Written only now, so the runs above do not pick them up.
    writeFile(tests / "t124.nim", "quit 124\n")
    # tslow leaves a marker if it ever wakes: a tester that waits for it instead of killing it
    # (or whose kill fails) is caught, at once or a few seconds later.
    writeFile(
      tests / "tslow.nim",
      "import std/os\nsleep 6_000\n" &
        "writeFile(getEnv(\"FX_STATE\") / \"woke\", \"\")\n",
    )
    let (out3, code3) = tester("t124 tslow --once --timeout:2")
    doAssert code3 == 1, out3
    doAssert "FAIL   t124 (exit 124," in out3,
      "an exit 124 reported as a timeout:\n" & out3
    doAssert "FAIL   tslow (timed out after 2s," in out3, out3
    doAssert not fileExists(state / "woke"), "the hung file ran to its end:\n" & out3
    sleep 5_000
    doAssert not fileExists(state / "woke"), "the hung file was left running"
    # Argument errors: exit 2 with the option named, nothing compiled or run.
    for (args, says) in [
      ("t124 --compile-only --flags:-r", "must not contain -r"),
      ("t124 --jobs:many", "--jobs needs a whole number"),
      ("t124 --timeout:", "--timeout needs a whole number"),
    ]:
      # The built tester itself, so its own exit code is seen (`nim c -r` turns it into 1).
      let (o, code) =
        execCmdEx(quoteShell(tests / "tester".addFileExt(ExeExt)) & " " & args)
      doAssert code == 2 and says in o, args & " (exit " & $code & "):\n" & o
      doAssert "tester: " in o and "Traceback" notin o, args & ":\n" & o
  finally:
    delEnv("FX_STATE")
    delEnv("XDG_CACHE_HOME")
    removeDir(fx)

main()
