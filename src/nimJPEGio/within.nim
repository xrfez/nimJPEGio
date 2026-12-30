## Encodes a JPEG to fit a byte limit at or above a quality floor.

import ./[encodeoptions, encoder, types]

{.push raises: [].}

type JpegWritten* = object ## Outcome of a byte-limited JPEG write.
  status*: JpegStatus
    ## `jsOk` on success, `jsTooLarge` for the byte limit, or the encoder's refusal.
  quality*: int ## quality written, or 0 on refusal
  bytes*: int ## bytes appended or written, or 0 on refusal

func ok*(written: JpegWritten): bool {.inline.} =
  ## Whether the JPEG was written.
  written.status == jsOk

iterator trialQualities(first, floor: int, fits: var bool): int =
  # The caller sets `fits` in the loop's body. It is read when the loop goes on,
  # to choose the next quality.
  yield first
  if not fits and floor < first:
    yield floor
    if fits:
      var
        low = floor
        high = first
      while high - low > 1:
        let middle = (low + high) div 2
        yield middle
        if fits:
          low = middle
        else:
          high = middle

func budgetStatus(opts: JpegEncodeOptions, maxBytes, minQuality: int): JpegStatus =
  if opts.quality == 0 or minQuality == 0:
    result = jsBadQuality
  elif opts.segments.len >= maxBytes:
    result = jsTooLarge
  else:
    result = jsOk

proc encodeWithin(
    pixels: openArray[byte],
    width, height: int,
    dst: var seq[byte],
    maxBytes, minQuality: int,
    opts: sink JpegEncodeOptions,
    inverted: bool,
): JpegWritten =
  let
    floor = clamp(minQuality, 1, 100)
    first = max(clamp(opts.quality, 1, 100), floor)
  var
    trial = opts
    enc: JpegEncoder
    probe, best: seq[byte] = @[]
    fits: bool
  result = JpegWritten(status: jsTooLarge)
  for quality in trialQualities(first, floor, fits):
    trial.quality = quality
    probe.setLen(0)
    let status = encodeWithInversion(enc, pixels, width, height, probe, trial, inverted)
    if status != jsOk:
      return JpegWritten(status: status)
    fits = probe.len <= maxBytes
    if fits:
      swap(best, probe)
      result = JpegWritten(status: jsOk, quality: quality, bytes: best.len)
  dst.add best

proc encodeJpegWithin*(
    pixels: openArray[byte],
    width, height: int,
    dst: var seq[byte],
    maxBytes, minQuality: int,
    opts = JpegEncodeOptions(),
): JpegWritten =
  ## Appends a JPEG at a quality that fits `maxBytes`, including segments.
  ## Starts at `opts.quality` or tries only `minQuality` if the floor is higher.
  ## Both qualities are clamped to 1..100, with 0 refused as `jsBadQuality`.
  ## If the starting quality fits, its bytes match `encodeJpeg` at that quality.
  ## Returns `jsTooLarge` if the search reaches the floor and its JPEG exceeds
  ## the limit, or if the segments alone reach the limit. A limit of 0 or below
  ## returns `jsTooLarge`.
  ## JPEG sizes can dip as quality rises, so the search can miss higher fits.
  ## Uses the pixel and option rules of `encodeJpeg`. On refusal `dst` is unchanged.
  ## With `sharedTables`, use the returned quality in `writeJpegTables`.
  result.status = budgetStatus(opts, maxBytes, minQuality)
  if result.ok:
    result = encodeWithin(pixels, width, height, dst, maxBytes, minQuality, opts, false)

proc encodeJpegWithin*(
    picture: JpegPicture,
    dst: var seq[byte],
    maxBytes, minQuality: int,
    opts = JpegEncodeOptions(),
): JpegWritten =
  ## Appends a byte-limited JPEG using the picture's size, layout and ink convention.
  ## The search and refusal rules match the pixel overload.
  ## ICC profile handling follows `encodeJpeg` for a picture. Any profile written
  ## to the JPEG counts toward the limit.
  ## With `sharedTables`, use the returned quality in `writeJpegTables`.
  result.status = budgetStatus(opts, maxBytes, minQuality)
  if result.ok:
    var used = opts
    result.status = preparePictureOptions(picture, used)
    if result.ok:
      if used.segments.len >= maxBytes:
        result.status = jsTooLarge
      else:
        result = encodeWithin(
          picture.pixels, picture.width, picture.height, dst, maxBytes, minQuality,
          used, picture.inverted,
        )
