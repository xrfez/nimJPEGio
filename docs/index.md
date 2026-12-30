# nimJPEGio documentation

| You want to | Read |
| --- | --- |
| Install nimJPEGio and run a first example | [README](../README.md) |
| Read a file, decode bytes or handle uploads and damaged JPEGs | [Read a JPEG](guide/reading.md) |
| Take a photo from a stranger in a web service or a bot | [Take a photo from a stranger](guide/uploads.md) |
| Make reduced sizes of a folder of photos for a site | [Make a site's images](guide/site-build.md) |
| Get a photo's dimensions, orientation and resolution by path | [Facts of a photo without decoding it](guide/reading.md#facts-of-a-photo-without-decoding-it) |
| Make a preview without the full-size picture | [Decode a thumbnail](guide/thumbnails.md) |
| Read camera or video frames and batches at reduced scale | [Read many JPEGs](guide/many-pictures.md) |
| Read a picture whose pixels do not fit in memory, a few rows at a time | [Read a large picture](guide/large-pictures.md) |
| Read into a window surface, or write a Windows bitmap (padded or bottom-up rows) | [Read into a surface](guide/reading.md#read-into-a-surface) and [Write a Windows bitmap](guide/writing.md#write-a-windows-bitmap) |
| Write a file or encode to memory, and choose quality, subsampling or progressive output | [Write a JPEG](guide/writing.md) |
| Strip private tags, replace a profile, read resolution or turn pixels upright | [JPEG metadata](guide/metadata.md) |
| Read and write the JPEGs inside a PDF | [JPEGs inside a PDF](guide/pdf.md) |
| Store and read tiles with one set of JPEG tables | [Share tables across tiles](guide/shared-tables.md) |
| Move pixels between JPEG and a Pixie image | [Use JPEG with Pixie](guide/pixie.md) |
| Look up a symbol or see what it raises | [API reference](api.md) |
| Check compatibility across releases or pin a version | [Stability](stability.md) |
| Check format limits, interpret a status or fix a common mistake | [Limits, errors and common mistakes](limits.md) |
| Find where the library does its work | [Architecture](architecture.md) |

Several calls take two byte buffers of the same type, so a swapped pair compiles.
The order of the arguments is: byte inputs, sizes and tables, then `dst`, then
options and limits. The `add...` calls (`addSegment`, `addExif`, `addXmp`,
`addIccProfile`, `addComment`) take the `segments` they grow first.
`writeJpegTables(opts, dst)` takes its options before `dst`.
`replaceMetadata(data, dst, segments)` is the one call with a byte input behind
`dst`. Name `dst` at each call
that writes to one, as `dst = jpeg`, and read the doc comment for which buffer it
writes to.

A fenced block labelled `nim` is a whole program. Blocks labelled `nim fragment`
show declarations or examples that need another package.
