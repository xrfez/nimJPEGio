## Gives a test the private step of `nimJPEGio/output` that interleaves converted rows.

include nimJPEGio/output

proc packStored*(
    rows: array[4, seq[byte]], count, width: int, dst: var openArray[byte], at: int
) =
  ## Writes `width` pixels of the first `count` rows, as stored, into `dst` at `at`.
  pack(rows, count, jcDefault, joStored, width, dst, at)
