# Build configuration and task orchestrator for nimJPEGio. Run tasks as `nim <task>`.
# -d:release is passed per task, never globally: a global define would make `nim test`
# and `nim nimDebug` release builds. Never use --incremental:on (segfaults on Nim 2.4.x).

import std/[hashes, os, strutils]

switch("outdir", "bin")

const
  main = "src/nimJPEGio.nim"
  zigcc = "tools/zigcc"
  zig = " --cc:clang --clang.exe:" & zigcc & " --clang.linkerexe:" & zigcc & " "

task nimRelease, "Native host-optimised binary (march=native)":
  selfExec "c -d:release -d:danger --opt:speed --passC:-march=native " & main

task nimPortable, "Portable binary for baseline x86-64 CPUs, stripped":
  selfExec "c -d:release --opt:speed --passC:-march=x86-64 --passC:-mtune=generic --passL:-s " &
    main

task nimDebug, "Debug binary: symbols, line and stack traces":
  selfExec "c --debugger:native --lineTrace:on --stackTrace:on " & main

task zigRelease, "Native binary through zig cc (-O3, native CPU)":
  selfExec "c" & zig &
    "-d:release -d:danger --opt:speed --passC:-O3 --passC:-mcpu=native " & main

task zigPortable, "Portable binary through zig cc (baseline CPU, stripped)":
  selfExec "c" & zig & "-d:release --opt:speed --passC:-mcpu=baseline --passL:-s " & main

task zigDebug, "Debug binary through zig cc":
  selfExec "c" & zig & "--debugger:native " & main

task winRelease, "Cross-compile the Windows .exe with zig cc (no MinGW)":
  selfExec "c" & zig & "--os:windows --cpu:amd64 -d:release --opt:speed " &
    "--passC:'-target x86_64-windows-gnu' --passL:'-target x86_64-windows-gnu' " &
    "-o:bin/nimJPEGio.exe " & main

proc namesAfter(task: string): string =
  ## Everything after the word `task` on the command line: test names and options for the tester.
  var seen = false
  for i in 1 .. paramCount():
    if seen:
      result.add " " & quoteShell(paramStr(i))
    elif cmpIgnoreStyle(paramStr(i), task) == 0:
      # as nim finds a task: `testrelease` too
      seen = true

proc testerHash(): string =
  ## Of everything that the program of tests/tester.nim is made of. It keeps the paths of its
  ## checkout and of its compiler: in a copied checkout it would run the tests of the original.
  ## Not in it: settings from outside the checkout (a config.nims or nim.cfg in a folder above, the
  ## user's own). After a change there clear bin/.
  let tests = getCurrentDir() / "tests"
  var source = [NimVersion, hostOS, hostCPU, selfExe(), tests].join("\n")
  for file in [
    "config.nims",
    "nim.cfg",
    "tests" / "config.nims",
    "tests" / "nim.cfg",
    "tests" / "tester.nim",
    "tests" / "tester.nim.cfg",
    "tests" / "tester.nims",
  ]:
    if fileExists(file):
      source.add readFile(file)
  result = toHex(hash(source))

proc newFolder(prefix: string): string =
  ## A folder `prefix<n>` that this call alone has made: `mkdir` fails for one that is there.
  const mkdir = when defined(windows): "cmd /c mkdir " else: "mkdir "
  for i in 0 .. 999:
    result = prefix & $i
    if gorgeEx(mkdir & quoteShell(result)).exitCode == 0:
      return
  quit "cannot make a folder " & prefix & "<n>: clear bin/"

proc needCheckout() =
  ## Ends the task in a folder within the checkout: nim has found the config.nims above it.
  if not (fileExists("config.nims") and fileExists("tests" / "tester.nim")):
    quit "no config.nims with tests/tester.nim here: run this in the checkout's own folder"

proc builtTester(): string =
  ## The program of tests/tester.nim, built when it is not there. Two `nim test` at once must not
  ## replace it under each other, nor under a run that uses it, so it is never written twice: its
  ## name holds a hash of what it is made of, and it is built in a folder of this build's own.
  ## A changed tester gets a new name; the old programs stay in bin/ until somebody clears it, and
  ## so does the folder of a build that was killed.
  needCheckout()
  # Whole paths: `gorgeEx` works in the folder of this file, `selfExec` in the current one. They
  # differ in a checkout inside another, where nim runs the task of the outer config.nims.
  let bin = getCurrentDir() / "bin"
  mkDir bin
  while true:
    let source = testerHash()
    result = bin / ("tester-task-" & source).addFileExt(ExeExt)
    if fileExists(result):
      return
    let own = newFolder(bin / "tester-build-")
    let built = own / "tester".addFileExt(ExeExt)
    var error = ""
    try:
      selfExec "c --hints:off --warnings:off --nimcache:" & quoteShell(own / "cache") &
        " -o:" & quoteShell(built) & " tests/tester.nim"
      # A source that changed meanwhile: nobody knows which one this is, so it is built again.
      if testerHash() == source:
        # `ln` fails when another build was first. Without links (Windows, some mounts) the
        # program is moved, when no other is there.
        let linked =
          not defined(windows) and
          gorgeEx("ln " & quoteShell(built) & " " & quoteShell(result)).exitCode == 0
        if not linked and not fileExists(result):
          mvFile(built, result)
    except OSError as e:
      error = e.msg
    rmDir own
    if error.len > 0 and not fileExists(result):
      quit error # the compiler has said what is wrong

proc runTests(args: string) =
  ## Builds and runs tests/tester.nim with `args`. Exits as the tester does: 1 when a file
  ## failed, 2 when the arguments are wrong.
  let exe = quoteShell(builtTester())
  try:
    exec exe & args
  except OSError:
    # `exec` does not tell the exit code, so the tester is asked about the arguments.
    let badArgs = gorgeEx(exe & args & " --check-args").exitCode == 2
    quit(if badArgs: 2 else: 1)

task test, "Run the tests: every tests/t*.nim, in parallel (names narrow it)":
  runTests namesAfter("test")

task testRelease, "Run the tests in -d:release and -d:danger builds (names narrow it)":
  # The task's own --flags come last, here and in `asan`: for the compiler a later flag wins.
  let names = namesAfter("testRelease")
  runTests names & " --flags:-d:release"
  runTests names & " --flags:-d:danger"

task asan, "Run the tests under AddressSanitizer (clang; names narrow it)":
  runTests namesAfter("asan") & " " &
    quoteShell(
      "--flags:--cc:clang -d:useMalloc -d:noSignalHandler --debugger:native " &
        "--passC:-fsanitize=address --passC:-fno-omit-frame-pointer --passL:-fsanitize=address"
    )

task count, "Count JPEG instructions under Callgrind (Linux x86-64-v3)":
  var args = ""
  var seen = false
  for i in 1 .. paramCount():
    if seen:
      if paramStr(i) != "--":
        args.add " " & quoteShell(paramStr(i))
    elif paramStr(i) == "count":
      seen = true
  # Object files may have been built by another GCC, for example outside a container.
  let flags = "c -f --hints:off --cc:gcc -d:release --debuginfo:on --linedir:on "
  selfExec flags &
    "--nimcache:bin/count-cache/release -o:bin/count-release bench/count.nim"
  selfExec flags & "--nimcache:bin/count-cache/v3 --passC:-march=x86-64-v3 " &
    "-o:bin/count-v3 bench/count.nim"
  try:
    exec "bin/count-release" & args
  except OSError:
    quit 1

task fmt,
  "Format config.nims and Nim files in src, tests, tools, bench (only when no one edits)":
  needCheckout()
  selfExec "r --hints:off --warnings:off tests/tformat.nim --write"

task apidoc, "Write docs/api.md from the doc comments (tests/tpages.nim checks it)":
  selfExec "r --hints:off --warnings:off tools/apidoc.nim"

task docs, "HTML documentation into htmldocs/":
  selfExec "doc --project --outdir:htmldocs " & main

task depsStatus,
  "Each locked dependency: locked vs checked-out commit, mounts, local changes":
  selfExec "r --hints:off --warnings:off tools/deps.nim status"

task depsSync, "Check out every unmounted dependency at its locked commit":
  selfExec "r --hints:off --warnings:off tools/deps.nim sync"

task depsCheck, "nim.cfg, atlas.lock, the nimble file and deps/ agree":
  selfExec "r --hints:off --warnings:off tools/deps.nim check"
