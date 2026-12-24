# Build configuration and task orchestrator for nimJPEGio. Run tasks as `nim <task>`.
# -d:release is passed per task, never globally: a global define would make `nim test`
# and `nim nimDebug` release builds. Never use --incremental:on (segfaults on Nim 2.4.x).

import std/os

switch("outdir", "bin")

const
  main = "src/nimJPEGio.nim"
  zigcc = "tools/zigcc"
  zig = " --cc:clang --clang.exe:" & zigcc & " --clang.linkerexe:" & zigcc & " "

task nimRelease, "Native host-optimised binary (march=native)":
  selfExec "c -d:release -d:danger --opt:speed --passC:-march=native " & main

task nimPortable, "Portable binary for baseline x86-64 CPUs, stripped":
  selfExec "c -d:release --opt:speed --passC:-march=x86-64 --passC:-mtune=generic --passL:-s " & main

task nimDebug, "Debug binary: symbols, line and stack traces":
  selfExec "c --debugger:native --lineTrace:on --stackTrace:on " & main

task zigRelease, "Native binary through zig cc (-O3, native CPU)":
  selfExec "c" & zig & "-d:release -d:danger --opt:speed --passC:-O3 --passC:-mcpu=native " & main

task zigPortable, "Portable binary through zig cc (baseline CPU, stripped)":
  selfExec "c" & zig & "-d:release --opt:speed --passC:-mcpu=baseline --passL:-s " & main

task zigDebug, "Debug binary through zig cc":
  selfExec "c" & zig & "--debugger:native " & main

task winRelease, "Cross-compile the Windows .exe with zig cc (no MinGW)":
  selfExec "c" & zig & "--os:windows --cpu:amd64 -d:release --opt:speed " &
    "--passC:'-target x86_64-windows-gnu' --passL:'-target x86_64-windows-gnu' " &
    "-o:bin/nimJPEGio.exe " & main

proc testerArgs(taskName: string): string =
  var seen = false
  for i in 1 .. paramCount():
    if seen:
      result.add " " & quoteShell(paramStr(i))
    elif paramStr(i) == taskName:
      seen = true

task test, "Run the test suite (tests/t*.nim, in parallel; names narrow it)":
  selfExec "c -r --hints:off --warnings:off -o:tests/tester tests/tester.nim" &
    testerArgs("test")

task compare, "Compare a folder of JPEGs with libjpeg (add --scales for reduced sizes)":
  selfExec "c -r -d:release --hints:off -o:bin/compare tools/compare.nim" &
    testerArgs("compare")

task asan, "Run the tests under AddressSanitizer (clang; names narrow it)":
  selfExec "c -r --hints:off --warnings:off -o:tests/tester tests/tester.nim" &
    testerArgs("asan") &
    " --flags:'--cc:clang -d:useMalloc -d:noSignalHandler --debugger:native " &
    "--passC:-fsanitize=address --passC:-fno-omit-frame-pointer --passL:-fsanitize=address'"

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

task fmt, "Format every Nim file with nph (only when no one is editing them)":
  exec "nph src tests tools"

task apidoc, "Write docs/api.md from the doc comments (tests/tpages.nim checks it)":
  selfExec "r --hints:off --warnings:off tools/apidoc.nim"

task docs, "HTML documentation into htmldocs/":
  selfExec "doc --project --outdir:htmldocs " & main

task depsStatus, "Each locked dependency: locked vs checked-out commit, mounts, local changes":
  selfExec "r --hints:off --warnings:off tools/deps.nim status"

task depsSync, "Check out every unmounted dependency at its locked commit":
  selfExec "r --hints:off --warnings:off tools/deps.nim sync"

task depsCheck, "nim.cfg, atlas.lock, the nimble file and deps/ agree":
  selfExec "r --hints:off --warnings:off tools/deps.nim check"
