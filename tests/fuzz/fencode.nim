## Build from the project root with a writable directory in $W.
##
##   nim c --path:src --cc:clang --panics:on -d:jpegChecked -d:release -d:noSignalHandler \
##     -d:useMalloc --noMain:on -g --passC:-fsanitize=fuzzer,address,undefined \
##     --passL:-fsanitize=fuzzer,address,undefined -o:$W/fencode tests/fuzz/fencode.nim
##   mkdir -p $W/corpus
##   $W/fencode -max_len=700 -len_control=0 -max_total_time=60 $W/corpus
##
## Use -d=fuzzStandalone to replay files given on the command line.
## The other builds write `-d=`: tests/tfuzztargets.nim takes every `-d:` here for its one check,
## which is to see the libFuzzer target.

import ../utils/encodeprobe

when defined(fuzzStandalone):
  import std/os

  proc main*() =
    for i in 1 .. paramCount():
      let data = readFile(paramStr(i))
      discard probe(data.toOpenArrayByte(0, data.high))

  when isMainModule:
    main()
else:
  proc nimMain() {.importc: "NimMain", cdecl, raises: [].}

  proc initialize(
      argc: ptr cint, argv: ptr cstringArray
  ): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
    nimMain()
    result = 0

  proc testOneInput(
      data: ptr UncheckedArray[byte], size: csize_t
  ): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
    discard probe(data.toOpenArray(0, int(size) - 1))
    result = 0
