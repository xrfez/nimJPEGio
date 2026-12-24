## `yccToRgb` against the JFIF equations in 64-bit arithmetic, with and without `invert`:
## in an optimised build for all 2^24 values of Y, Cb and Cr, in a debug build for every
## pair of Cb and Cr at eight values of Y and for every Y at the extremes of the chroma.
## Rows of 1 to 40 samples leave the bytes behind them alone, and a row shorter than the
## width changes nothing. Run it also with `-d:jpegChecked`: the 16-bit arithmetic is then
## checked for overflow at the values of that build, at all of them only with `-d:release` too.
##
## It imports the internal colour module directly.
##
## Seen to fail: each of the three length conditions removed: "a row changed"; the loop one
## sample too long for rows of up to 40: "byte behind row 0 changed"; either limit of `sat8`
## removed, `xor flip` left off any one channel, any of the three rounding terms dropped,
## `cb` for `2 * cb`, one of the green factors changed by 1, or 26345 or -14942 by 100: the
## first differing Y, Cb and Cr is named. Changing 26345 or -14942 by 1 changes no output
## byte, so no test can tell.

import std/assertions
import nimJPEGio/colour

const
  Side = 256 ## values of one byte
  Guard = 0xA5'u8

func limited(v: int64): int64 =
  min(max(v, 0), 255)

func expected(y, cb, cr: int, invert: bool): array[3, byte] =
  ## The equations as the format states them, times 65536 and rounded.
  let
    luma = int64(y)
    blue = int64(cb) - 128
    red = int64(cr) - 128
    rgb = [
      limited(luma + ((91881 * red + 32768) shr 16)),
      limited(luma + ((-22554 * blue - 46802 * red + 32768) shr 16)),
      limited(luma + ((116130 * blue + 32768) shr 16)),
    ]
  for i, v in rgb:
    result[i] = byte(
      if invert:
        255 - v
      else:
        v
    )

proc checkRow(y, cb: int, invert: bool) =
  ## One row that holds every Cr at this Y and Cb.
  var r0, r1, r2: array[Side, byte]
  for cr in 0 ..< Side:
    r0[cr] = byte(y)
    r1[cr] = byte(cb)
    r2[cr] = byte(cr)
  yccToRgb(r0, r1, r2, Side, invert)
  for cr in 0 ..< Side:
    let want = expected(y, cb, cr, invert)
    if [r0[cr], r1[cr], r2[cr]] != want:
      doAssert false,
        "Y " & $y & " Cb " & $cb & " Cr " & $cr & " invert " & $invert & ": " &
          $[r0[cr], r1[cr], r2[cr]] & ", not " & $want

proc checkEquations() =
  for invert in [false, true]:
    for y in 0 ..< Side:
      let allChroma = defined(release) or y in [0, 1, 64, 127, 128, 191, 254, 255]
      for cb in 0 ..< Side:
        if allChroma or cb in [0, 1, 127, 128, 129, 255]:
          checkRow(y, cb, invert)

func sample(row, x: int): byte =
  byte((37 * x + 91 * row + 5) and 255)

func filled(row, len: int): seq[byte] =
  result = newSeq[byte](len)
  for x in 0 ..< len:
    result[x] = sample(row, x)

proc checkWidths() =
  for invert in [false, true]:
    for w in 1 .. 40:
      var rows: array[3, seq[byte]]
      for i in 0 ..< 3:
        rows[i] = filled(i, w)
        rows[i].add [Guard, Guard]
      yccToRgb(rows[0], rows[1], rows[2], w, invert)
      for x in 0 ..< w:
        let want =
          expected(int(sample(0, x)), int(sample(1, x)), int(sample(2, x)), invert)
        doAssert [rows[0][x], rows[1][x], rows[2][x]] == want,
          "sample " & $x & " of width " & $w
      for i in 0 ..< 3:
        doAssert rows[i][w ..< w + 2] == [Guard, Guard],
          "byte behind row " & $i & " changed at width " & $w

proc checkShortRows() =
  const Width = 20
  for invert in [false, true]:
    for short in 0 ..< 3:
      for len in [0, 1, Width - 1]:
        # The memory behind the short view belongs to the test, so a write there is seen.
        var rows, before: array[3, seq[byte]]
        for i in 0 ..< 3:
          rows[i] = filled(i, Width)
          before[i] = rows[i]
        template view(i: int): untyped =
          rows[i].toOpenArray(0, (if i == short: len else: Width) - 1)

        yccToRgb(view(0), view(1), view(2), Width, invert)
        doAssert rows == before,
          "row " & $short & " of " & $len & " samples: a row changed"

checkEquations()
checkWidths()
checkShortRows()
