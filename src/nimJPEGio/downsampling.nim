## Averages pairs of columns in edge-extended chroma rows. Short buffers
## leave the destination intact. Libjpeg's alternating biases, 0 and 1 for
## pairs and 1 and 2 for boxes, avoid a rounding bias.

{.push raises: [].}

# n <= input length div 2 bounds both 2*x and 2*x+1. The largest
# biased sum is 4*255+2, well within int16. Nonpositive n runs no iterations.
when not defined(jpegChecked):
  {.push boundChecks: off, overflowChecks: off.}

proc h2v1*(src: openArray[byte], dst: var openArray[byte], n: int) =
  ## Writes `n` horizontal pair averages from the first `2*n` samples.
  if n <= src.len div 2 and n <= dst.len:
    for x in 0 ..< n:
      let pair = int16(src[2 * x]) + int16(src[2 * x + 1])
      dst[x] = byte((pair + int16(x and 1)) shr 1)

proc h2v2*(top, bottom: openArray[byte], dst: var openArray[byte], n: int) =
  ## Writes `n` averages of 2x2 boxes from the first `2*n` samples of both rows.
  if n <= min(top.len, bottom.len) div 2 and n <= dst.len:
    for x in 0 ..< n:
      let a = int16(top[2 * x]) + int16(top[2 * x + 1])
      let b = int16(bottom[2 * x]) + int16(bottom[2 * x + 1])
      dst[x] = byte((a + b + 1 + int16(x and 1)) shr 2)

when not defined(jpegChecked):
  {.pop.}
