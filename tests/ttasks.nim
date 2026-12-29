## Guard test for the test tasks of config.nims, run on a copy beside a copy of tests/tester.nim
## and throwaway test files: `nim test` passes names and options on, a value with a space too,
## exits 1 when a file fails and 2 for an unknown name or a wrong NIM_DEV_MIN_GB, and does not
## link an unchanged tester again; the tester lies in the checkout's bin/, under a name no other
## build uses, and runs that start at once, or after a change of it, do not take it from each
## other; one that does not compile leaves nothing behind, and a checkout inside another one
## builds in its own bin/; called in a folder within the checkout `nim test` says so and makes
## nothing there; a copied checkout, a changed tests/config.nims or tests/tester.nim.cfg and
## another compiler each get a tester of their own; `nim testRelease` runs the named file as
## release and as danger, each from a program and a cache folder of its own, with the caller's
## --flags before the task's; so does `nim asan`; the log that a failed `nim test` names is there
## afterwards. The tester itself is guarded by ttester.nim.
##
## Seen to fail: with the checkout, tests/config.nims, tests/tester.nim.cfg or the compiler left
## out of the hash; with one cache folder for all flags; with the --check-args question taken out
## of config.nims, or its answer ignored; without a hash in the program's name, or with the build
## in a folder that two runs share; with `mkdir` and `ln` given paths that begin at the current
## folder; with the look for tests/tester.nim or for config.nims taken out, in `nim fmt` too;
## with the folder of a failed build left; with a second --flags replacing the first; with the
## tester built as bin/tester; with the task's --flags before the caller's, in `testRelease` and
## in `asan`; with old logs removed before --check-args leaves; with a task's name compared
## letter by letter; with NIM_DEV_MIN_GB read when the first file starts; with the error of the
## last removal not caught, which hid the check that failed.

import std/[os, osproc, sequtils, streams, strutils, times]

proc checkAsanFlags(checkout: string, task: proc(args, dir: string): (string, int)) =
  ## `nim asan` in a checkout whose tester only prints its arguments, so that no clang is needed.
  createDir(checkout / "tests")
  copyFile(
    currentSourcePath().parentDir.parentDir / "config.nims", checkout / "config.nims"
  )
  writeFile(
    checkout / "tests" / "tester.nim",
    "import std/os\nfor arg in commandLineParams(): echo \"argument \", arg\n",
  )
  let (o, code) = task("asan tquoted --flags:-d:extra", checkout)
  doAssert code == 0, o
  let given = o.splitLines.filterIt(it.startsWith("argument "))
  doAssert given.len == 3 and given[0] == "argument tquoted" and
    given[1] == "argument --flags:-d:extra" and
    given[2].startsWith("argument --flags:--cc:clang "),
    "the task's flags do not come last: " & $given
  doAssert given[2].splitWhitespace.anyIt(
    it.startsWith("--passL:") and "-fsanitize=address" in it
  ), $given
  # nim takes a task's name in any spelling; the names after it must not be lost.
  let (other, otherCode) = task("as_An tquoted", checkout)
  doAssert otherCode == 0 and "argument tquoted" in other.splitLines, other

proc testerPrograms(checkout: string): seq[string] =
  ## The testers that the tasks have built in `checkout`; nothing of a build may be left there.
  for _, path in walkDir(checkout / "bin"):
    doAssert not path.lastPathPart.startsWith("tester-build-"), "left behind: " & path
    if path.lastPathPart.startsWith("tester-task-"):
      result.add path

proc checkAtOnce(checkout: string) =
  ## Three `nim test` at once in a checkout without a built tester, and a fourth that has to build
  ## a changed one while they run: none takes the program of another away.
  createDir(checkout / "tests")
  let here = currentSourcePath().parentDir
  copyFile(here.parentDir / "config.nims", checkout / "config.nims")
  for name in ["tester.nim", "tester.nims"]:
    copyFile(here / name, checkout / "tests" / name)
  # It waits until the changed tester is there, 60 s at most.
  writeFile(
    checkout / "tests" / "twaits.nim",
    """
import std/[os, sequtils]
let bin = currentSourcePath().parentDir.parentDir / "bin"
writeFile(bin / "waits", "")
for _ in 1 .. 600:
  if toSeq(walkFiles(bin / "tester-task-*")).len > 1: quit 0
  sleep 100
quit "no second tester"
""",
  )
  writeFile(checkout / "tests" / "tquick.nim", "echo 1\n")
  # The folder of a build that was killed, or of one at work: nobody else may use it.
  let others = checkout / "bin" / "tester-build-0"
  createDir(others)
  writeFile(others / "theirs", "")
  proc start(args: varargs[string]): Process =
    startProcess(
      getCurrentCompilerExe(),
      workingDir = checkout,
      args = @["--skipParentCfg", "test"] & @args,
      options = {poStdErrToStdOut},
    )

  var running: seq[Process]
  for i in 1 .. 3: # each with a cache of its own for the test files
    running.add start("twaits", "--once", "--flags:-d:run" & $i)
  let started = epochTime()
  while not fileExists(checkout / "bin" / "waits") and epochTime() - started < 120:
    sleep 50
  let tester = checkout / "tests" / "tester.nim"
  writeFile(tester, readFile(tester) & "# changed\n")
  running.add start("tquick", "--once")
  var failed: seq[string]
  for p in running:
    var output = ""
    while true: # not `readAll`: on Windows that stops at a short read
      let part = p.outputStream.readStr(4096)
      if part.len == 0:
        break
      output.add part
    if p.waitForExit != 0 or "1 of 1 passed" notin output:
      failed.add output
    p.close
  doAssert failed.len == 0,
    "runs at once: " & $failed.len & " failed:\n" & failed.join("\n")
  doAssert toSeq(walkDir(others)).mapIt(it.path) == @[others / "theirs"],
    "a build worked in another's folder"
  removeDir(others)
  let programs = testerPrograms(checkout)
  doAssert programs.len == 2, "not one program for each tester: " & $programs

proc checkBroken(checkout: string) =
  ## A tester that does not compile, in a checkout that lies in another one: exit 1 with the
  ## compiler's words, nothing left of the build, and nothing made in the outer checkout.
  let inner = checkout / "inner"
  createDir(inner / "tests")
  let config = currentSourcePath().parentDir.parentDir / "config.nims"
  for folder in [checkout, inner]:
    copyFile(config, folder / "config.nims")
  writeFile(inner / "tests" / "tester.nim", "echo undeclared\n")
  let command = quoteShell(getCurrentCompilerExe()) & " test"
  let (broken, code) = execCmdEx(command, workingDir = inner)
  doAssert code == 1 and "undeclared identifier" in broken, broken
  doAssert testerPrograms(inner).len == 0
  writeFile(inner / "tests" / "tester.nim", "echo \"it runs\"\n")
  let (whole, wholeCode) = execCmdEx(command, workingDir = inner)
  doAssert wholeCode == 0 and "it runs" in whole, whole
  doAssert testerPrograms(inner).len == 1
  doAssert not dirExists(checkout / "bin"), "built in the outer checkout"
  createDir(inner / "src")
  let (within, withinCode) = execCmdEx(command, workingDir = inner / "src")
  doAssert withinCode == 1 and "run this in the checkout's own folder" in within, within
  let (format, formatCode) =
    execCmdEx(quoteShell(getCurrentCompilerExe()) & " fmt", workingDir = inner / "src")
  doAssert formatCode == 1 and "run this in the checkout's own folder" in format, format
  doAssert not dirExists(inner / "src" / "bin"),
    "a bin/ in a folder within the checkout"
  # A project within the checkout that has a tests/tester.nim and no config.nims of its own.
  let foreign = checkout / "foreign"
  createDir(foreign / "tests")
  writeFile(foreign / "tests" / "tester.nim", "echo \"not a tester\"\n")
  let (stranger, strangerCode) = execCmdEx(command, workingDir = foreign)
  doAssert strangerCode == 1 and "run this in the checkout's own folder" in stranger,
    stranger
  doAssert not dirExists(foreign / "bin"), "a bin/ in a project without a config.nims"

proc checkHashed(checkout: string) =
  ## A built tester is not used where another would be built: in a copy of the checkout that has
  ## its bin/ too, after a change of tests/config.nims, and with a compiler in another place.
  let original = checkout / "original"
  let copy = checkout / "copy"
  createDir(original / "tests")
  copyFile(
    currentSourcePath().parentDir.parentDir / "config.nims", original / "config.nims"
  )
  writeFile(
    original / "tests" / "tester.nim",
    """
import std/os
echo "source ", currentSourcePath()
echo "compiler ", getCurrentCompilerExe()
echo "marked ", defined(marked)
echo "noted ", defined(noted)
""",
  )
  proc lines(dir: string, nim = getCurrentCompilerExe()): seq[string] =
    let (o, code) =
      execCmdEx(quoteShell(nim) & " --skipParentCfg test", workingDir = dir)
    doAssert code == 0, o
    o.splitLines

  # The path's end only: a temporary folder can have two names (macOS, Windows).
  proc has(output: seq[string], what, path: string): bool =
    output.anyIt(it.startsWith(what & " ") and it.endsWith(path))

  doAssert lines(original).has("source", "original" / "tests" / "tester.nim")
  copyDirWithPermissions(original, copy)
  let copied = lines(copy)
  doAssert copied.has("source", "copy" / "tests" / "tester.nim"),
    "a copy runs the original's tester: " & $copied
  doAssert "marked false" in copied, $copied
  writeFile(copy / "tests" / "config.nims", "switch(\"define\", \"marked\")\n")
  let marked = lines(copy)
  doAssert "marked true" in marked, "tests/config.nims is not looked at: " & $marked
  writeFile(copy / "tests" / "tester.nim.cfg", "define:noted\n")
  let noted = lines(copy)
  doAssert "noted true" in noted, "tests/tester.nim.cfg is not looked at: " & $noted
  when not defined(windows): # links need a right of their own there
    let prefix = getCurrentCompilerExe().parentDir.parentDir
    let moved = checkout / "moved"
    createDir(moved / "bin")
    for kind, path in walkDir(prefix):
      if path.lastPathPart != "bin":
        createSymlink(path, moved / path.lastPathPart)
    let nim = moved / "bin" / "nim"
    copyFileWithPermissions(getCurrentCompilerExe(), nim)
    let other = lines(copy, nim)
    doAssert other.has("compiler", "moved" / "bin" / "nim"),
      "the other compiler is not used: " & $other

proc removeAtEnd(dir: string) =
  ## Removes `dir` in the `finally` of a check. What stays is named in one line: an error raised
  ## there would take the place of the one that says what failed.
  try:
    removeDir(dir)
  except OSError as e:
    echo "LEFT   ", dir, " (", e.msg.splitLines.join(" "), ")"

proc main() =
  let fx = getTempDir() / "nimJPEGio-ttasks-" & $getCurrentProcessId()
  let tests = fx / "tests"
  let spaced = fx / "dir with space"
  let state = fx / "state"
  # Not in `fx`: the outermost config.nims is the one whose task runs, and there bin/ exists.
  let outer = fx & "-outer"
  removeDir(fx)
  removeDir(outer)
  for d in [tests, spaced, state]:
    createDir(d)
  let here = currentSourcePath().parentDir
  for name in ["tester.nim", "tester.nims"]:
    copyFile(here / name, tests / name)
  copyFile(here.parentDir / "config.nims", fx / "config.nims")
  writeFile(spaced / "spacemod.nim", "proc spaced*(): int = 7\n")
  writeFile(
    tests / "tquoted.nim",
    """
import std/[os, strutils]
import spacemod
doAssert spaced() == 7
let flags = parseCmdLine(getEnv("NIM_TEST_FLAGS"))
doAssert flags.len == 1 and flags[0].endsWith("dir with space"), $flags
""",
  )
  # It fails when it runs.
  writeFile(tests / "t124.nim", "quit 124\n")
  putEnv("FX_STATE", state)
  putEnv("XDG_CACHE_HOME", fx / "cache")
  let pathFlag = quoteShell("--flags:--path:\"" & spaced & "\"")
  proc task(args: string, dir = fx): (string, int) =
    # Only the copied config.nims counts, wherever the temporary directory lies.
    execCmdEx(
      quoteShell(getCurrentCompilerExe()) & " --skipParentCfg " & args, workingDir = dir
    )

  try:
    # Through the task: the name, the option and a value with a space reach the tester.
    let (viaTask, viaTaskCode) = task("test tquoted --once " & pathFlag)
    doAssert viaTaskCode == 0 and "1 of 1 passed" in viaTask, viaTask
    let built = testerPrograms(fx)
    doAssert built.len == 1, "not one tester in the checkout's bin/: " & $built
    let linked = getLastModificationTime(built[0])
    let (failing, failingCode) = task("test t124 --once")
    doAssert failingCode == 1 and "FAIL   t124 (exit 124," in failing,
      "exit " & $failingCode & ":\n" & failing
    let log = failing.split("(exit 124, log ")[1].split(')')[0]
    doAssert fileExists(log), "the log of a failed run is gone: " & log
    let (unknown, unknownCode) = task("test nosuchtest")
    doAssert unknownCode == 2 and "tester: no test named nosuchtest" in unknown,
      "exit " & $unknownCode & ":\n" & unknown
    doAssert testerPrograms(fx) == built and getLastModificationTime(built[0]) == linked,
      "`nim test` linked an unchanged tester again: another run may be using it"
    # Release and danger: the named file only, each time from a program of its own, and with
    # the caller's --flags beside the task's.
    writeFile(
      tests / "tmode.nim",
      """
import std/os
let f = open(getEnv("FX_STATE") / "modes", fmAppend)
f.writeLine (if defined(danger): "danger " else: "release "), getAppFilename()
f.close
let g = open(getEnv("FX_STATE") / "flags", fmAppend)
g.writeLine getEnv("NIM_TEST_FLAGS")
g.close
doAssert defined(release) or defined(danger)
doAssert defined(extra)
""",
    )
    let (both, bothCode) = task("testRelease tmode --flags:-d:extra")
    doAssert bothCode == 0 and both.count("1 of 1 passed") == 2, both
    let modes = readFile(state / "modes").strip.splitLines
    doAssert modes.len == 2, $modes
    doAssert modes[0].startsWith("release ") and modes[1].startsWith("danger "), $modes
    doAssert modes[0].split(' ', 1)[1] != modes[1].split(' ', 1)[1],
      "release and danger share a program: " & $modes
    # The run folders differ anyway, by the tester's process id: the folders around them must too.
    let caches = modes.mapIt(it.split(' ', 1)[1].parentDir.parentDir)
    doAssert caches[0] != caches[1],
      "release and danger share a cache folder: " & $modes
    let flags = readFile(state / "flags").strip.splitLines
    doAssert flags == ["-d:extra -d:release", "-d:extra -d:danger"],
      "the task's flags do not come last: " & $flags
    checkAsanFlags(fx / "asan", task)
    checkAtOnce(fx / "at once")
    checkBroken(outer)
    checkHashed(fx / "hashed")
    putEnv("NIM_DEV_MIN_GB", "many")
    let (wrong, wrongCode) = task("test tquoted")
    doAssert wrongCode == 2 and "NIM_DEV_MIN_GB needs a whole number" in wrong,
      "exit " & $wrongCode & ":\n" & wrong
  finally:
    delEnv("NIM_DEV_MIN_GB")
    delEnv("FX_STATE")
    delEnv("XDG_CACHE_HOME")
    removeAtEnd(fx)
    removeAtEnd(outer)

main()
