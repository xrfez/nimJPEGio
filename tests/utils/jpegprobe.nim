## Shared decoder checks for arbitrary input and generated pictures.

import std/assertions
import nimJPEGio

proc probe*(
    dec: var JpegDecoder,
    data: openArray[byte],
    opts: JpegOptions,
    tables = JpegTables(),
    shortBy = 0,
): JpegStatus {.raises: [].} =
  ## Check the reported size and both edges of the caller's output slice.
  const Guard = 64
  let header = peekJpeg(data, opts)
  let needed =
    if header.ok:
      outputSize(header.info, opts.output)
    else:
      0
  doAssert needed in 0 .. opts.maxSamples
  let size = max(0, needed - shortBy)
  var buf = newSeq[byte](size + 2 * Guard)
  for i in 0 ..< Guard:
    buf[i] = 0xA5
    buf[Guard + size + i] = 0x5A
  let decoded =
    decodeJpeg(dec, data, tables, buf.toOpenArray(Guard, Guard + size - 1), opts)
  for i in 0 ..< Guard:
    doAssert buf[i] == 0xA5, "wrote before the buffer"
    doAssert buf[Guard + size + i] == 0x5A, "wrote past the buffer"
  doAssert decoded.written in 0 .. size
  doAssert decoded.written == 0 or decoded.written == needed
  doAssert not decoded.ok or decoded.written > 0
  result = decoded.status

proc exercise*(data: openArray[byte]) {.raises: [].} =
  ## Try the bytes as an image and as a stream of shared tables.
  var dec: JpegDecoder
  var tables: JpegTables
  discard readJpegTables(data, tables)
  discard probe(dec, data, JpegOptions(maxSamples: 1 shl 20))
  discard
    probe(dec, data, JpegOptions(output: joRgba, maxSamples: 1 shl 20), shortBy = 1)
