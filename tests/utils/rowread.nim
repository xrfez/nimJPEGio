## Reads a picture with `startRows` and `nextRows` and holds every call against the picture
## that one call of `decodeJpeg` gives.

import std/assertions
import nimJPEGio
import ./pitchrows

{.push raises: [].}

const
  Blank = 0x3C'u8 ## what a buffer holds before a call
  Edge = 0xA5'u8 ## what lies on both sides of it
  Guard = 16

type Whole* = object ## A picture from one call, its rows packed from the top.
  result*: JpegResult
  pixels*: seq[byte]

func packed*(opts: JpegOptions): JpegOptions =
  ## The options with tightly packed rows from the top.
  result = opts
  result.stride = 0
  result.bottomUp = false

proc wholePicture*(
    data: openArray[byte], tables: JpegTables, opts: JpegOptions
): Whole =
  ## What the rows of the picture have to be. A picture that `opts` refuse has none.
  var dec: JpegDecoder
  var none: array[0, byte]
  result = Whole(result: decodeJpeg(dec, data, tables, none, opts))
  if result.result.status == jsBufferSize: # nothing else is wrong
    result.pixels = newSeq[byte](outputSize(result.result.info, packed(opts)))
    result.result = decodeJpeg(dec, data, tables, result.pixels, packed(opts))

proc checkBatch(
    rows: var JpegRows,
    data: openArray[byte],
    opts: JpegOptions,
    packedRows: openArray[byte],
    rowBytes, size: int,
    note: string,
): JpegResult =
  ## One call with a buffer of `size` bytes, which `packedRows` must come out of. No byte
  ## beside them may change, in the buffer or around it.
  var buf = newSeq[byte](size + 2 * Guard)
  for i, b in buf.mpairs:
    b = if i in Guard ..< Guard + size: Blank else: Edge
  result = rows.nextRows(data, buf.toOpenArray(Guard, Guard + size - 1))
  doAssert result.written == packedRows.len,
    note & ": " & $result.written & " bytes written, not " & $packedRows.len
  let expected =
    placedRows(packedRows, rowBytes, opts.stride, size, opts.bottomUp, Blank)
  for i, b in buf:
    if i in Guard ..< Guard + size:
      doAssert b == expected[i - Guard],
        note & ": a wrong row, or a byte beside the rows"
    else:
      doAssert b == Edge, note & ": wrote outside the buffer"

proc checkRows(
    rows: var JpegRows,
    data: openArray[byte],
    opts: JpegOptions,
    whole: Whole,
    batches: openArray[int],
    note: string,
) =
  ## All calls for a picture that was started.
  let
    height = outputHeight(whole.result.info, opts.scale)
    rowBytes = whole.result.written div height
    step = if opts.stride == 0: rowBytes else: opts.stride
  var
    done, turn = 0 # rows written, and calls made
    last = JpegResult()
  while done < height:
    # A stride without end leaves room for one row, whatever the buffer.
    let
      (fit, room) =
        if step > 1 shl 20:
          (1, 7)
        else:
          (batches[turn mod batches.len], [0, step - 1, step div 2][turn mod 3])
      size = (fit - 1) * step + rowBytes + room
      count = min(fit, height - done)
      where = note & ", " & $count & " rows from " & $done
      now = rows.checkBatch(
        data,
        opts,
        whole.pixels.toOpenArray(done * rowBytes, (done + count) * rowBytes - 1),
        rowBytes,
        size,
        where,
      )
    doAssert now.status in {jsOk, whole.result.status}, where & ": " & $now.status
    doAssert last.ok or now.status == last.status, where & ": the fault was forgotten"
    doAssert now.mcus in last.mcus .. whole.result.mcus, where & ": " & $now.mcus
    doAssert now.info == whole.result.info, where & ": info"
    doAssert now.mcusTotal == whole.result.mcusTotal, where & ": mcusTotal"
    last = now
    done += count
    inc turn
  # Behind the last row the size of the buffer does not matter.
  var ended = whole.result
  ended.written = 0
  for size in [0, rowBytes * 2]:
    let now = rows.checkBatch(data, opts, [], rowBytes, size, note & ", behind the end")
    doAssert now == ended, note & ": ends with " & $now & "\nnot " & $ended

proc checkByRows*(
    rows: var JpegRows,
    data: openArray[byte],
    tables: JpegTables,
    opts: JpegOptions,
    whole: Whole,
    batches: openArray[int],
    note: string,
) =
  ## Starts the picture and reads all of it. The buffers hold as many rows as `batches`
  ## say, one after the other and over again, often with room behind them that is too short
  ## for one more. `whole` is what `wholePicture` gives for the same arguments.
  let started = rows.startRows(data, tables, opts)
  var expected = whole.result
  expected.written = 0
  expected.mcus = 0
  expected.info.incomplete = false # no scan is read yet
  if whole.result.written > 0:
    expected.status = jsOk
  doAssert started == expected,
    note & ": starts with " & $started & "\nnot " & $expected
  if whole.result.written > 0:
    rows.checkRows(data, opts, whole, batches, note)
  else:
    let refused = rows.checkBatch(data, opts, [], 1, 5, note & ", refused")
    doAssert refused.status == jsRowState, note & ": rows of a refused picture"
