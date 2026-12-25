# Read a picture larger than memory

A picture of 24 megapixels takes 69 MiB as RGB, one of 200 megapixels 572 MiB. With
`startRows` and `nextRows` you read it a few rows at a time into a small buffer, and write
or use each part before the next. The rows are the same as those of `decodeJpeg`. The JPEG
file itself stays in memory: its bytes are passed to every call.

## Write a large picture strip by strip

This example turns `large.jpg` into the PPM file `large.ppm`, 64 rows at a time. For a sound
picture of 64 by 48 pixels it prints `64 x 48: no problem`.

```nim
import nimJPEGio

proc convert(source, target: string): JpegResult =
  ## Writes the JPEG file `source` as the PPM file `target`, 64 rows at a time.
  let data = readFile(source)
  let opts = JpegOptions(maxSamples: 2_000_000_000)
  var rows: JpegRows
  result = rows.startRows(data.toOpenArrayByte(0, data.high), opts)
  if result.ok:
    let width = outputWidth(result.info, opts.scale)
    let height = outputHeight(result.info, opts.scale)
    var strip = newSeq[byte](64 * width * 3)
    let ppm = open(target, fmWrite)
    defer: ppm.close()
    ppm.write("P6\n", width, " ", height, "\n255\n")
    while true:
      result = rows.nextRows(data.toOpenArrayByte(0, data.high), strip)
      if result.written == 0: break
      if ppm.writeBytes(strip, 0, result.written) != result.written:
        raise newException(IOError, "cannot write " & target)

let last = convert("large.jpg", "large.ppm")
echo last.info.width, " x ", last.info.height, ": ", describe(last.status)
```

- `startRows` reads the headers and gives the size. With `jsOk` the rows will come. With
  any other status there is no picture, and the example ends with `written` 0 and no PPM.
- `nextRows` writes as many whole rows as fit into the buffer, from its start, and says in
  `written` how many bytes that is. The last part is often shorter.
- `written` 0 is the end. Go by that and not by `ok`: a cut or damaged picture has all its
  rows too, and its `status` tells of the fault from the call that finds it. The last call
  gives the status and the `mcus` that `decodeJpeg` gives. See
  [partial pictures](../limits.md#partial-pictures).

A buffer of any size will do from one row up. A shorter one gives `jsBufferSize` with
nothing written, and you can go on with a longer one. `data` must hold the same bytes in
every call, but may move in memory between them. For `jsRowState` see
[what a status means](../limits.md#what-a-status-means).

## Raise the sample limit

`maxSamples` counts the whole picture, not the rows you read at a time. The default refuses
more than 89 megapixels in RGB with `jsTooLarge`. The example admits 666 megapixels. For
files you do not trust, choose the largest picture you want to spend time on. A JPEG is at
most 65,535 pixels wide and high.

## What still needs the whole picture

A sequential JPEG whose first scan holds every component is decoded with one or two rows of
MCUs in memory. Most baseline files are of this kind. For the others `startRows` takes
memory for the whole picture, though never for its RGB pixels:

- progressive files (`info.progressive` after a `peekJpeg`): one byte for each stored sample
  and 128 bytes for each 8x8 block. At 4:2:0 that is 4.5 bytes a pixel;
- sequential files of several scans: one byte for each stored sample, 1.5 a pixel at 4:2:0.

Lower `maxSamples` for progressive files if that is too much. A smaller
[`scale`](thumbnails.md) saves the samples but not the 128 bytes a block.

## Measured memory

| Program | 0.5.0 | This version |
| --- | --- | --- |
| `readJpeg`, then write a PPM | 112.0 MiB | 77.8 MiB |
| The example above, by rows | not there | 5.3 MiB |
| `decodeJpeg` into a buffer of one's own | 107.4 MiB | 72.8 MiB |
| `readJpeg`, then write a PPM, progressive file | 180.8 MiB | 180.8 MiB |
| The example above, by rows, progressive file | not there | 108.6 MiB |

Each figure is the peak resident memory (`VmHWM`) of a `-d:release` program on Linux, the
smallest of three runs in fresh processes, on a synthetic 4:2:0 picture of 6000 x 4000
pixels, a gradient with noise at quality 85, whose file is 2.3 MiB, sequential or progressive.

## Rows for a surface or a bitmap

`stride` sets the distance between the rows within your buffer, as for
[`decodeJpeg`](reading.md#read-into-a-surface). It is set in the options that `startRows`
gets, before the first call, so call `peekJpeg` first and size the rows from
`outputWidth(info, opts.scale)`. `outputChannels(info, opts.output)` gives the bytes of a pixel, 3 for `joBgr`;
the example above writes `* 3` for that. With `bottomUp` the rows of one call lie in
reverse order: the first of them in the picture comes last. For a file whose rows start at
the bottom, such as most BMP files, write the parts from the end of the file to its
beginning.

The rows come in stored order. An EXIF orientation in `info.orientation` is still to be
applied, which `orientPixels` can only do with the whole picture in memory.
