## Lays packed rows out as a decode with `stride` and `bottomUp` should leave them.

{.push raises: [].}

proc placedRows*(
    packed: openArray[byte], rowBytes, stride, size: int, bottomUp: bool, blank: byte
): seq[byte] =
  ## A buffer of `size` bytes, all `blank`, with the rows of `packed` put into it.
  ## A `stride` of 0 means `rowBytes`.
  result = newSeq[byte](size)
  for b in result.mitems:
    b = blank
  let
    height = packed.len div rowBytes
    step = if stride == 0: rowBytes else: stride
  for y in 0 ..< height:
    let line =
      if bottomUp:
        height - 1 - y
      else:
        y
    for x in 0 ..< rowBytes:
      result[line * step + x] = packed[y * rowBytes + x]
