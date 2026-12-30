# Read many JPEGs

Use reduced decoding for camera previews, batches of video frames and smaller
machine-learning inputs. This program reads `.jpg` and `.jpeg` files in
`frames` and reports one status per file. Its two workers use quarter-scale
RGB. They take paths from a bounded queue, so reports can arrive out of order.
Without a `frames` folder the program stops with a message and exit status 1.

```nim
import std/[os, strutils]
import nimJPEGio

const
  MaxSide = 4096
  QuarterSide = MaxSide div 4
  Options = JpegOptions(scale: jscQuarter, maxWidth: MaxSide, maxHeight: MaxSide)

var jobs: Channel[string]

proc decodeFrames() {.thread.} =
  var decoder: JpegDecoder
  var pixels = newSeq[byte](QuarterSide * QuarterSide * 3)
  while true:
    let path = jobs.recv()
    if path.len == 0:
      break
    try:
      let data = readFile(path)
      let decoded = decodeJpeg(decoder, data.toOpenArrayByte(0, data.high), pixels, Options)
      var report = path & ": " & $decoded.status
      if decoded.ok:
        let width = outputWidth(decoded.info, Options.scale)
        let height = outputHeight(decoded.info, Options.scale)
        # Consume pixels[0 ..< decoded.written] here before decoding another frame.
        report.add " " & $width & "x" & $height
      echo report
    except IOError as e:
      echo path & ": I/O error: " & e.msg

var workers: array[2, Thread[void]]
jobs.open(maxItems = 8)
for worker in workers.mitems:
  createThread(worker, decodeFrames)
try:
  for kind, path in walkDir("frames", checkDir = true):
    if kind in {pcFile, pcLinkToFile} and path.splitFile.ext.toLowerAscii in [".jpg", ".jpeg"]:
      jobs.send(path)
except OSError as e:
  quit "frames: " & e.msg
finally:
  for _ in workers:
    jobs.send("")
  joinThreads(workers)
  jobs.close()
```

Each worker owns its decoder and RGB buffer. The decoder resets the picture
state on each call and retains workspace for later calls. The RGB buffer is
allocated once. Each compressed file is held only while that worker decodes it.
Output bytes are reused on the next call, so copy them if another part of the
program needs to keep the frame. The buffer is sized for quarter-scale RGB
from sources up to 4096 pixels on either axis.

Split an MJPEG stream into individual JPEG frames before calling the decoder.
Sequential frames from webcams can omit the standard luminance and chrominance
Huffman tables. The decoder supplies those defaults for undefined slots 0
and 1. Other Huffman tables and all required quantisation tables must come
from the frame or matching shared tables. See [Share tables across tiles](shared-tables.md).

A truncated frame can write partial pixels and report `jsTruncated`.
This program reports it and skips those pixels. Each worker can decode
its next file with the same decoder and buffer. For a preview that can use
partial results, check `decoded.written` and keep the status with the pixels.

The queue holds at most eight paths and the workers keep only the current
frames. Memory can rise when a wider frame or a progressive frame needs more
decoder workspace, then that workspace is reused. The number of files does
not add to the retained buffers.

In a Nim 2.4.4 release build on x86-64 Linux (kernel 7.3.10), the two workers
read 400 copies of a baseline JPEG encoded from 640 × 480 RGB pixels. Process
RSS sampled from `/proc/self/status` every 20 reads per worker settled at about 8 MiB.
