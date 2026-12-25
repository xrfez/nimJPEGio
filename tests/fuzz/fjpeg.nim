## Build from the project root with a writable directory in $W.
##
##   nim c --path:src --cc:clang --panics:on -d:jpegChecked -d:noSignalHandler \
##     -d:useMalloc --noMain:on -g --passC:-fsanitize=fuzzer,address,undefined \
##     --passL:-fsanitize=fuzzer,address,undefined -o:$W/fjpeg tests/fuzz/fjpeg.nim
##   nim c --path:src -d=fuzzSeeds -o:$W/seeds tests/fuzz/fjpeg.nim
##   $W/seeds $W/corpus
##   $W/fjpeg -max_len=65536 -runs=1000 $W/corpus
##
## Use -d=fuzzStandalone to replay files given on the command line.
## The other builds write `-d=`: tests/tfuzztargets.nim takes every `-d:` here for its one check,
## which is to see the libFuzzer target.

when defined(fuzzSeeds):
  import std/os

  proc main*() =
    let dir = paramStr(1)
    createDir(dir)
    let fixtures = currentSourcePath().parentDir.parentDir / "data" / "jpeg"
    for folder in [fixtures, fixtures / "twocomp"]:
      for path in walkFiles(folder / "*.jpg"):
        copyFile(path, dir / path.extractFilename)

elif defined(fuzzStandalone):
  import std/os
  import ../utils/jpegprobe

  proc main*() =
    for i in 1 .. paramCount():
      let data = readFile(paramStr(i))
      exercise(data.toOpenArrayByte(0, data.high))

else:
  import ../utils/jpegprobe

  proc nimMain() {.importc: "NimMain", cdecl, raises: [].}

  proc initialize(
      argc: ptr cint, argv: ptr cstringArray
  ): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
    nimMain()
    result = 0

  proc testOneInput(
      data: ptr UncheckedArray[byte], size: csize_t
  ): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
    exercise(data.toOpenArray(0, int(size) - 1))
    result = 0

when isMainModule and (defined(fuzzSeeds) or defined(fuzzStandalone)):
  main()
