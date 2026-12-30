# Share JPEG tables across tiles

Use a tables-only stream when a TIFF or PDF container stores the JPEG tables
separately from the image streams. Write the tables once, encode each tile
with the same settings, and store the tables and tiles in the container.

This example uses one JPEG as a tile, then reads its tables and decodes the
tile. It prints `no problem`.

```nim
import nimJPEGio

let picture = readJpeg("picture.jpg")
if not picture.ok: quit describe(picture)
let opts = JpegEncodeOptions(quality: 85, sharedTables: true, huffman: jhStandard)

var tableBytes: seq[byte]
var status = writeJpegTables(opts, tableBytes)
if not status.ok: quit describe(status)

var encoder: JpegEncoder
var tile: seq[byte]
status = encodeJpeg(encoder, picture.pixels, picture.width, picture.height, tile, opts)
if not status.ok: quit describe(status)

var tables: JpegTables
status = readJpegTables(tableBytes, tables)
if not status.ok: quit describe(status)
var pixels = newSeq[byte](picture.pixels.len)
var decoder: JpegDecoder
let decoded = decodeJpeg(decoder, tile, tables, pixels)
if not decoded.status.ok: quit describe(decoded)
echo describe(decoded)
```

Reuse the encoder for the next tile and read the shared tables only once.
Keep one encoder and decoder per thread. The pixel buffer above uses the
known size of the original RGB tile. A tile keeps the stored pixel order, so the
picture's EXIF orientation is not applied to it. For a tile that must show upright,
encode `upright(picture)` and take its pixels and dimensions. For dimensions from an
image header, check `peekJpeg` and pass its `info` to `outputSize` with the same decode options.

With `sharedTables`, tiles share quantisation tables. Baseline tiles with
`jhStandard` also share Huffman tables. Optimised baseline and progressive
tiles carry their own Huffman tables.
Tiles omit the JFIF and Adobe markers, so keep density at its default and
leave metadata segments empty. A mismatched table can give wrong colours
with a success status. See [common mistakes](../limits.md#common-mistakes)
for CMYK, YCCK and missing Huffman tables.

## Add a tile to an existing TIFF

Pass the bytes of the TIFF's JPEGTables tag and the replacement tile's RGB
pixels to this procedure.

```nim
import nimJPEGio

proc encodeReplacement(
    tag, rgb: openArray[byte], width, height: int
): tuple[status: JpegStatus, tile: seq[byte]] =
  var tables: JpegTables
  result.status = readJpegTables(tag, tables)
  if result.status.ok:
    var encoder: JpegEncoder
    result.status = encodeJpeg(encoder, rgb, width, height, tables, result.tile)
```

Each call returns a new tile, so a tile from an earlier call is never mixed into
the next one. On success, store `tile` in the TIFF and keep its JPEGTables tag. For multiple
tiles, reuse the parsed tables and the encoder. Set the encoder's colour and
subsampling to match the TIFF. The supplied quantisation tables determine the
steps, independently of `quality`. If a shared Huffman code is missing for a
symbol in the tile, the tile carries a replacement Huffman table. A tag with
quantisation tables alone also works. Baseline encoding returns `jsBadTable`
for a 16-bit DQT. Use `progressive: true` if your container reader supports
progressive tiles.
