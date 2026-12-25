## Writes what libjpeg gives for the streams of two components beside this file.
## From the repository's root, after `python3 tests/data/jpeg/make.py twocomp` has written
## the streams: `nim r tests/data/jpeg/twocomp/reference.nim`.
##
## The samples are those of the machine's libjpeg (`bench/libjpeg.nim`), never this
## library's: both components, interleaved, with no colour conversion (libjpeg's unknown
## colour space) and the accurate integer DCT. The files here are from libjpeg-turbo's
## libjpeg.so.62.3.0. NAME.stored has fancy upsampling and NAME.plain replication. Each
## holds the pictures at 1/1, 1/2, 1/4 and 1/8, one after the other.

import std/[os, strutils]
import ../../../../bench/libjpeg

proc samples(lib: LibJpeg, jpeg: seq[byte], fancy: bool): string =
  ## The four pictures, one after the other.
  var pixels = ""
  proc keep(size: StoredSize, y: int, row: openArray[byte]) =
    doAssert size.components == 2
    for sample in row:
      pixels.add char(sample)

  for denominator in [cuint 1, 2, 4, 8]:
    discard lib.decodeStored(jpeg, denominator, keep, fancy)
  result = pixels

proc main() =
  let lib = load()
  doAssert lib != nil, "no libjpeg v62 found (set LIBJPEG to one)"
  defer:
    lib.close()
  for path in walkFiles(currentSourcePath().parentDir / "*.jpg"):
    let jpeg = cast[seq[byte]](readFile(path))
    writeFile(path.changeFileExt("stored"), lib.samples(jpeg, fancy = true))
    writeFile(path.changeFileExt("plain"), lib.samples(jpeg, fancy = false))

main()
