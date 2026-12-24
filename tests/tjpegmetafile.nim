## Exercises file overloads against the byte overloads and checks rollback
## with both existing and absent destinations, including a partial write.
## A refusal stub failed the parity check. Removing the input, output or
## replacement size check failed the corresponding refusal. Writing despite a
## refusal changed the target. Renaming over the symlink replaced the link,
## and removing the hop limit hung on a cycle. Skipping the permission copy
## changed the target's mode. Ignoring a short write, failed close or failed
## rename returned success. Removing cleanup left a sibling behind. Omitting
## either NUL check accepted the invalid path. Under Wine, dropping the
## read-only check replaced the read-only destination.

import std/[algorithm, assertions, os, sequtils, strutils, tempfiles]
import nimJPEGio

when defined(windows):
  import std/winlean

when defined(linux):
  {.passL: "-Wl,--wrap=write -Wl,--wrap=close".}
  var
    shortenWrite, failClose: bool
    writtenFd = -1.cint

  proc realWrite(
    fd: cint, data: pointer, count: int
  ): int {.importc: "__real_write", cdecl, raises: [].}

  proc wrapWrite(
      fd: cint, data: pointer, count: int
  ): int {.exportc: "__wrap_write", cdecl, raises: [].} =
    if failClose:
      writtenFd = fd
    let requested =
      if shortenWrite:
        count div 2
      else:
        count
    shortenWrite = false
    result = realWrite(fd, data, requested)

  proc realClose(fd: cint): cint {.importc: "__real_close", cdecl, raises: [].}

  proc wrapClose(fd: cint): cint {.exportc: "__wrap_close", cdecl, raises: [].} =
    result = realClose(fd)
    if failClose and fd == writtenFd:
      failClose = false
      writtenFd = -1
      result = -1

const Old = "original\x00\xFF"

template expectIo(path: string, body: untyped) =
  var error = ""
  try:
    body
  except IOError as e:
    error = e.msg
  doAssert path in error, "expected IOError naming " & path & ", got " & error

proc entries(dir: string): seq[string] =
  for _, name in walkDir(dir, relative = true):
    result.add name
  result.sort()

proc bytes(path: string): seq[byte] =
  result = readFile(path).mapIt(byte(it))

proc edit(
    src, dst: string, strip: bool, segments: openArray[byte], limit = 1 shl 28
): JpegStatus =
  result =
    if strip:
      stripMetadata(src, dst, limit)
    else:
      replaceMetadata(src, dst, segments, limit)

for strip in [true, false]:
  let dir = createTempDir("jpegmetafile-", "")
  try:
    let
      src = dir / "café original.jpg"
      dst = dir / "épreuve partagée.jpg"
      missing = dir / "absent.jpg"

    var original, comment, expected: seq[byte] = @[]
    doAssert addComment(comment, "replacement".toOpenArrayByte(0, 10)) == jsOk
    var opts = JpegEncodeOptions(layout: jlGrey)
    doAssert addComment(opts.segments, "private information".toOpenArrayByte(0, 18)) ==
      jsOk
    doAssert encodeJpeg([127'u8], 1, 1, original, opts) == jsOk
    let status =
      if strip:
        stripMetadata(original, expected)
      else:
        replaceMetadata(original, expected, comment)
    doAssert status == jsOk and expected != original

    block differentPaths:
      writeFile(src, original)
      doAssert edit(src, dst, strip, comment, original.len) == jsOk,
        "distinct missing target"
      doAssert bytes(dst) == expected, "file bytes differ from memory edit"
      doAssert bytes(src) == original, "distinct source changed"
      writeFile(dst, Old)
      doAssert edit(src, dst, strip, comment) == jsOk, "distinct existing target"
      doAssert bytes(dst) == expected, "existing target bytes differ from memory edit"

    block sameFile:
      doAssert edit(src, src, strip, comment) == jsOk, "same path"
      doAssert bytes(src) == expected, "same path bytes differ from memory edit"
      let aliasPath = dir / "relative.jpg"
      let relative = relativePath(aliasPath, getCurrentDir())
      writeFile(aliasPath, original)
      doAssert edit(aliasPath, relative, strip, comment) == jsOk, "relative alias"
      doAssert bytes(aliasPath) == expected, "relative alias bytes differ"

    when defined(posix):
      block links:
        writeFile(src, original)
        let link = dir / "relative link.jpg"
        let second = dir / "second link.jpg"
        createSymlink(src.extractFilename, link)
        createSymlink(link.extractFilename, second)
        doAssert edit(link, second, strip, comment) == jsOk, "symlink aliases"
        doAssert symlinkExists(link) and symlinkExists(second),
          "target link was replaced"
        doAssert bytes(src) == expected and bytes(second) == expected,
          "referent bytes differ"
        removeFile(src)
        doAssert edit(dst, second, strip, comment) == jsOk, "dangling target link"
        doAssert symlinkExists(second) and bytes(src) == expected,
          "dangling link was replaced"
        removeFile(link)
        removeFile(second)

        let hardlink = dir / "hard link.jpg"
        writeFile(src, original)
        createHardlink(src, hardlink)
        doAssert edit(src, hardlink, strip, comment) == jsOk, "hard link alias"
        doAssert bytes(hardlink) == expected and bytes(src) == original,
          "hard link bytes differ"

        createSymlink("cycle.jpg", second)
        createSymlink(second.extractFilename, dir / "cycle.jpg")
        expectIo second:
          discard edit(src, second, strip, comment)
        doAssert symlinkExists(second), "cyclic link was replaced"

    block permissions:
      writeFile(src, original)
      let saved = getFilePermissions(dst)
      when defined(posix):
        let readOnly = {fpUserRead, fpGroupRead}
        setFilePermissions(dst, readOnly)
        doAssert edit(src, dst, strip, comment) == jsOk, "read-only POSIX target"
        doAssert getFilePermissions(dst) == readOnly, "target permissions changed"
        doAssert bytes(dst) == expected, "read-only target bytes differ"
      elif defined(windows):
        writeFile(dst, Old)
        setFilePermissions(dst, saved - {fpUserWrite})
        expectIo dst:
          discard edit(src, dst, strip, comment)
        doAssert readFile(dst) == Old, "read-only target changed"
      setFilePermissions(dst, saved)

    block refusals:
      let before = entries(dir)
      for (input, limit, reason) in [
        (original, original.len - 1, jsTooLarge),
        (original, -1, jsTooLarge),
        (@[1'u8, 2, 3], 100, jsNotJpeg),
        (original[0 .. 2], 100, jsTruncated),
      ]:
        writeFile(src, input)
        writeFile(dst, Old)
        for target in [dst, missing]:
          doAssert edit(src, target, strip, comment, limit) == reason,
            "wrong file refusal status for " & $reason
        doAssert readFile(dst) == Old and not fileExists(missing),
          "status changed target"
        doAssert entries(dir) == before, "status left a temporary file"

      if not strip:
        writeFile(src, original)
        for target in [dst, missing]:
          doAssert replaceMetadata(src, target, [0'u8]) == jsBadMetadata,
            "invalid segments"
        writeFile(src, expected)
        var longer: seq[byte] = @[]
        let text = repeat("replacement", 3)
        doAssert addComment(longer, text.toOpenArrayByte(0, text.high)) == jsOk
        for target in [dst, missing]:
          doAssert replaceMetadata(src, target, longer, expected.len) == jsTooLarge,
            "file output size exceeded the limit"
          doAssert replaceMetadata(
            src, target, newSeq[byte](expected.len + 1), expected.len
          ) == jsTooLarge, "replacement segments exceeded the limit"
        doAssert readFile(dst) == Old and not fileExists(missing),
          "refusal changed target"
        doAssert entries(dir) == before, "refusal left a temporary file"

    block fileErrors:
      writeFile(src, original)
      let
        absentSource = dir / "missing source.jpg"
        missingParent = dir / "missing folder" / "target.jpg"
        directory = dir / "directory.jpg"
      createDir(directory)
      let before = entries(dir)
      for target in [dst, missing]:
        expectIo absentSource:
          discard edit(absentSource, target, strip, comment)
        expectIo directory:
          discard edit(directory, target, strip, comment)
      for target in [missingParent, directory, dst & "\0suffix"]:
        expectIo target:
          discard edit(src, target, strip, comment)
      let invalidSource = src & "\0suffix"
      expectIo invalidSource:
        discard edit(invalidSource, dst, strip, comment)
      doAssert readFile(dst) == Old and not fileExists(missing),
        "file error changed target"
      doAssert entries(dir) == before, "file error left a temporary file"

      when defined(posix):
        if not isAdmin():
          let
            locked = dir / "unwritable"
            inLocked = locked / "target.jpg"
          createDir(locked)
          writeFile(inLocked, Old)
          setFilePermissions(locked, {fpUserRead, fpUserExec})
          try:
            for target in [inLocked, locked / "absent.jpg"]:
              expectIo target:
                discard edit(src, target, strip, comment)
            doAssert readFile(inLocked) == Old and entries(locked) == @["target.jpg"],
              "unwritable folder changed"
          finally:
            setFilePermissions(locked, {fpUserRead, fpUserWrite, fpUserExec})

    when defined(linux):
      block interruptedWrite:
        let before = entries(dir)
        for target in [dst, missing]:
          shortenWrite = true
          expectIo target:
            discard edit(src, target, strip, comment)
          doAssert not shortenWrite, "short write was not exercised"
          failClose = true
          expectIo target:
            discard edit(src, target, strip, comment)
          doAssert not failClose, "failed close was not exercised"
          doAssert readFile(dst) == Old and not fileExists(missing),
            "write error changed target"
          doAssert entries(dir) == before, "write error left a temporary file"

    when defined(windows):
      block lockedTarget:
        let before = entries(dir)
        let handle = createFileW(
          newWideCString(dst),
          GENERIC_READ,
          FILE_SHARE_READ or FILE_SHARE_WRITE,
          nil,
          OPEN_EXISTING,
          FILE_ATTRIBUTE_NORMAL,
          Handle(0),
        )
        doAssert handle != INVALID_HANDLE_VALUE, "could not lock Windows target"
        try:
          expectIo dst:
            discard edit(src, dst, strip, comment)
          doAssert readFile(dst) == Old, "locked Windows target changed"
          doAssert entries(dir) == before, "locked Windows target left a temporary file"
        finally:
          discard closeHandle(handle)
  finally:
    removeDir(dir)
