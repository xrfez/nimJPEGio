# Changelog

## Unreleased

- `peekJpeg` reads through the first scan header and still reports accepted frames from cut streams. Peeks and decodes report JFIF, Adobe and restart interval information as of the first scan.

## 0.1.0 (2026-12-23)

First version: a JPEG reader.

- Reads 8-bit baseline, extended sequential and progressive Huffman JPEG with 1, 3 or 4
  components, into a buffer the caller owns: as stored, grey, RGB, RGBA or CMYK.
- Built for input that cannot be trusted: a decode raises nothing, stays within the limits
  set in `JpegOptions` and reports damage as a `JpegStatus`, with the picture decoded so far.
- Reads shared tables separately (`readJpegTables`), as TIFF files store them.

Not in this version: writing JPEG, metadata (EXIF, ICC profiles, XMP), arithmetic coding,
12 bits a sample, a height given by a DNL marker, and pictures of two components.
