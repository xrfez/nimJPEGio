## Reads a picture a few rows at a time: the calls over the driver in `decoder`.

import std/importutils
import ./[decoder, decoderstate, output, types]

{.push raises: [].}

privateAccess(JpegDecoder)

type JpegRows* = object
  ## A picture that is read a few rows at a time, with `startRows` and `nextRows`. Declare it
  ## with `var rows: JpegRows` and use it for one picture after the other. It keeps its
  ## working memory between them, and no address of the input. To stop early, start the
  ## next picture or drop the object. Use one per thread.
  dec: JpegDecoder
  picture: PictureRows
  open: bool ## there is a picture, which stays so behind its last row
  size: int ## the length of its data

proc startRows*(
    rows: var JpegRows,
    data: openArray[byte],
    tables: JpegTables,
    opts: JpegOptions = JpegOptions(),
): JpegResult =
  ## Starts to read the image stream `data` by rows, using `tables` for any table the stream
  ## does not define itself. A picture that `rows` was reading before is given up.
  ##
  ## Reads the headers up to the first scan and takes the working memory, but decodes no
  ## samples. With `jsOk` the rows will come: call `nextRows` until it writes nothing. The
  ## result has `info`, `mcusTotal`, and 0 for `written` and `mcus`. Every other status is
  ## a refusal, as `decodeJpeg` gives it, and `nextRows` then has no picture to read.
  ##
  ## The limits in `opts` count the whole picture, however few rows are read at a time.
  ## `maxSamples` refuses more than 89 megapixels in RGB until you raise it.
  ## A sequential picture whose first scan holds every component takes working memory for
  ## one or two rows of MCUs. A progressive picture, and one of several scans, takes it for
  ## the whole picture, though not for its pixels.
  let status = admitPicture(rows.dec, data, tables, opts)
  rows.picture = PictureRows(status: status)
  if status == jsOk:
    startPicture(rows.dec, data, wholeStore = false, rows.picture)
  rows.open = rows.picture.status == jsOk
  rows.size = data.len
  result = outcome(rows.dec, rows.picture)

proc startRows*(
    rows: var JpegRows, data: openArray[byte], opts: JpegOptions = JpegOptions()
): JpegResult =
  ## Starts to read a whole JPEG file or stream that carries its own tables; see the
  ## overload with `tables`.
  let none = JpegTables()
  result = startRows(rows, data, none, opts)

proc nextRows*(
    rows: var JpegRows, data: openArray[byte], dst: var openArray[byte]
): JpegResult =
  ## Writes the next rows of the picture to `dst`, as many whole ones as fit, from the start
  ## of `dst`. The rows of all calls together are those that `decodeJpeg` writes, from the
  ## top of the picture down. `data` is the same bytes that `startRows` got. They may have
  ## moved to another address in between.
  ##
  ## `written` counts the bytes of the pixels in this call. 0 with any status but
  ## `jsBufferSize` and `jsRowState` is the end of the picture, and so is every further call.
  ## Damage does not end the rows: go by `written`, not by `ok`. `status` has the first fault
  ## from the call on that finds it, and at the end what `decodeJpeg` gives. `mcus` counts
  ## the good MCUs found so far. Some can lie in rows still to come.
  ##
  ## The `stride` and `bottomUp` of the picture are those given to `startRows`: the
  ## distance between the rows in `dst`. The last row needs no padding behind it. With
  ## `bottomUp` the rows of each call stand in reverse order: the uppermost row of the
  ## picture among them comes last. The bytes between and behind the rows are never written.
  ##
  ## Two statuses speak of the call and not of the picture. Nothing is then written or lost,
  ## and the next call can go on:
  ## - `jsBufferSize`: `dst` is too short for one row, and rows are left.
  ## - `jsRowState`: `startRows` was not called or refused the picture, `data` has another
  ##   length than it had there, or `dst` shares memory with `data`. Other bytes of the same
  ##   length are not noticed. They give wrong samples, and no access out of bounds.
  if rows.open:
    let left = rows.dec.outH - rows.picture.written
    let count = min(left, rowsThatFit(rows.picture.plan, dst.len))
    var refusal = jsOk
    if data.len != rows.size or overlap(data, dst):
      refusal = jsRowState
    elif count == 0 and left > 0:
      refusal = jsBufferSize
    else:
      writeRows(rows.dec, data, rows.picture, count, dst)
    result = outcome(rows.dec, rows.picture)
    if refusal == jsOk:
      result.written = count * rows.picture.plan.rowBytes
    else:
      result.status = refusal
  else:
    result = JpegResult(status: jsRowState)
