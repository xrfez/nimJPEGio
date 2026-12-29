## Exercises the calls for files against the calls for bytes and checks that a
## refusal or an error leaves existing and absent targets alone.
## Seen to fail, each with one line of the library changed:
## - bytes: writing nothing, swapping strip and replace, also writing the source,
##   not replacing an existing target, skipping one with the source's path or a
##   second name of the source, deleting the target before reading.
## - links: not following them, following one hop or only links to existing files,
##   losing the folder of a relative link, copying over the target instead of
##   renaming. Without the hop limit a cycle hangs.
## - permissions: creating every file with 0600 or with 0666, not copying the mode,
##   or adding a write bit.
## - target handling: using writeAtomically let a read-only file be replaced,
##   turned a named pipe into a file and left redirected stdout's open file untouched.
## - refusals: ignoring the limit for the input, the result or the segments, limits
##   off by one, ignoring a missing SOI, a cut or invalid segments, writing despite
##   a refusal, leaving a temporary file.
## - errors: a message without the path, or with a line break, a carriage return
##   (Windows: cutting at the line feed only) or the temporary file's name,
##   creating the missing folder, ignoring a failed rename, either
##   NUL check removed, writing in place in a folder that takes no new file,
##   touching the target when the source cannot be read.
## - system calls: not trying again after EEXIST, opening without O_EXCL or
##   O_CLOEXEC, ignoring a failed stat, fchmod or close or a short write, not
##   removing the temporary file, removing the target with it.
## - Windows, under Wine: ignoring the read-only attribute or a failed rename, not
##   replacing an existing target, changing a letter outside ASCII, not removing
##   the temporary file, writing in place when the rename fails.

import std/[algorithm, assertions, os, sequtils, strutils, tempfiles]
import nimJPEGio

when defined(windows):
  import std/winlean
elif defined(posix):
  import std/posix

when defined(linux):
  import ./utils/linuxcaps

  {.passL: "-Wl,--wrap=open,--wrap=stat,--wrap=write,--wrap=fchmod,--wrap=close".}

  type Fault = enum
    noFault
    nameTaken
    statFails
    shortWrite
    chmodFails
    closeFails

  var
    fault: Fault ## strikes once, at the next call of its kind
    writtenFd = -1.cint
    openFlags: cint
    writtenMode: Mode

  proc strikes(kind: Fault): bool {.raises: [].} =
    result = fault == kind
    if result:
      fault = noFault

  proc realOpen(
    path: cstring, flags: cint, mode: Mode
  ): cint {.importc: "__real_open", cdecl, raises: [].}

  proc wrapOpen(
      path: cstring, flags: cint, mode: Mode
  ): cint {.exportc: "__wrap_open", cdecl, raises: [].} =
    if (flags and O_CREAT) != 0 and strikes(nameTaken):
      errno = EEXIST
      result = -1
    else:
      openFlags = flags
      result = realOpen(path, flags, mode)

  proc realStat(
    path: cstring, info: pointer
  ): cint {.importc: "__real_stat", cdecl, raises: [].}

  proc wrapStat(
      path: cstring, info: pointer
  ): cint {.exportc: "__wrap_stat", cdecl, raises: [].} =
    if strikes(statFails):
      errno = EIO
      result = -1
    else:
      result = realStat(path, info)

  proc realWrite(
    fd: cint, data: pointer, count: int
  ): int {.importc: "__real_write", cdecl, raises: [].}

  proc wrapWrite(
      fd: cint, data: pointer, count: int
  ): int {.exportc: "__wrap_write", cdecl, raises: [].} =
    if fault == closeFails:
      writtenFd = fd
    var info: Stat
    if fstat(fd, info) == 0:
      writtenMode = info.st_mode and Mode(0o777)
    let requested =
      if strikes(shortWrite):
        count div 2
      else:
        count
    result = realWrite(fd, data, requested)

  proc realFchmod(
    fd: cint, mode: Mode
  ): cint {.importc: "__real_fchmod", cdecl, raises: [].}

  proc wrapFchmod(
      fd: cint, mode: Mode
  ): cint {.exportc: "__wrap_fchmod", cdecl, raises: [].} =
    if strikes(chmodFails):
      errno = EPERM
      result = -1
    else:
      result = realFchmod(fd, mode)

  proc realClose(fd: cint): cint {.importc: "__real_close", cdecl, raises: [].}

  proc wrapClose(fd: cint): cint {.exportc: "__wrap_close", cdecl, raises: [].} =
    result = realClose(fd)
    if fd == writtenFd and strikes(closeFails):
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
      let ordinary = dir / "ordinary.jpg"
      writeFile(ordinary, Old)
      doAssert getFilePermissions(dst) == getFilePermissions(ordinary),
        "a new file has unusual permissions"
      removeFile(ordinary)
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
        let kept = {fpUserRead, fpUserWrite, fpGroupRead}
        setFilePermissions(dst, kept)
        doAssert edit(src, dst, strip, comment) == jsOk, "restricted POSIX target"
        doAssert getFilePermissions(dst) == kept, "target permissions changed"
        doAssert bytes(dst) == expected, "restricted target bytes differ"
        setFilePermissions(dst, saved)
      if defined(linux) or defined(windows) or not isAdmin():
        writeFile(dst, Old)
        let readOnly = {fpUserRead, fpGroupRead, fpOthersRead}
        setFilePermissions(dst, readOnly)
        when defined(linux):
          let hadOverride = setOverride(false)
        try:
          expectIo dst:
            discard edit(src, dst, strip, comment)
          doAssert readFile(dst) == Old, "read-only target changed"
        finally:
          when defined(linux):
            discard setOverride(hadOverride)
          setFilePermissions(dst, saved)

    when defined(posix):
      block pipe:
        let fifo = dir / "pipe.jpg"
        doAssert mkfifo(fifo.cstring, Mode(0o600)) == 0
        # Open the reader first so the writer never waits for it.
        let reader = posix.open(fifo.cstring, O_RDONLY or O_NONBLOCK)
        doAssert reader >= 0
        defer:
          discard posix.close(reader)
          removeFile(fifo)
        doAssert edit(src, fifo, strip, comment) == jsOk
        var info: Stat
        doAssert lstat(fifo.cstring, info) == 0 and S_ISFIFO(info.st_mode),
          "pipe was replaced"
        var received = newSeq[byte](expected.len + 1)
        let count = posix.read(reader, addr received[0], received.len)
        doAssert count == expected.len, "pipe received the wrong byte count"
        received.setLen(count)
        doAssert received == expected, "pipe received different bytes"

    when defined(linux):
      block redirectedOutput:
        let
          target = dir / "stdout.jpg"
          output = open(target, fmReadWrite)
        defer:
          output.close()
          removeFile(target)
        output.write(repeat(Old, expected.len))
        output.flushFile()
        stdout.flushFile()
        let saved = dup(STDOUT_FILENO)
        doAssert saved >= 0
        try:
          # Even a rename follows procfs to the private file.
          doAssert dup2(cint(output.getFileHandle()), STDOUT_FILENO) == STDOUT_FILENO
          doAssert edit(src, "/dev/stdout", strip, comment) == jsOk
        finally:
          let restored = dup2(saved, STDOUT_FILENO)
          let closed = posix.close(saved)
          doAssert restored == STDOUT_FILENO and closed == 0
        output.setFilePos(0)
        doAssert output.readAll().mapIt(byte(it)) == expected,
          "open descriptor received different bytes"

    block refusals:
      let before = entries(dir)
      for (input, limit, reason) in [
        (original, original.len - 1, jsTooLarge),
        (original, -1, jsTooLarge),
        (@[1'u8, 2, 3], 100, jsNotJpeg),
        (original[0 .. 1], 100, jsTruncated),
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
        var whole: seq[byte] = @[]
        doAssert replaceMetadata(expected, whole, longer) == jsOk
        for target in [dst, missing]:
          doAssert replaceMetadata(src, target, longer, whole.len - 1) == jsTooLarge,
            "planned size is too small"
        doAssert readFile(dst) == Old and not fileExists(missing),
          "refusal changed target"
        doAssert entries(dir) == before, "refusal left a temporary file"
        doAssert replaceMetadata(src, dst, longer, whole.len) == jsOk,
          "planned size is too large"
        doAssert bytes(dst) == whole, "bytes at the exact limit differ"

    block fileErrors:
      writeFile(src, original)
      writeFile(dst, Old)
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
      for target in [missingParent, directory]:
        # A failed write names the path in one line and not the temporary file.
        var error = ""
        try:
          discard edit(src, target, strip, comment)
        except IOError as e:
          error = e.msg
        doAssert error.len > 0 and '\n' notin error and '\r' notin error and
          target in error and ".jpeg-" notin error,
          "write error is not one line naming the path: " & error
      when defined(linux):
        # Opens, then fails to read: the message of the read itself names no path.
        const unreadable = "/proc/self/mem"
        expectIo unreadable:
          discard edit(unreadable, dst, strip, comment)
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
      block temporaryFile:
        fault = nameTaken
        doAssert edit(src, dst, strip, comment) == jsOk, "temporary name taken once"
        doAssert fault == noFault, "taken name was not exercised"
        doAssert (openFlags and O_EXCL) != 0, "temporary file could open another's file"
        doAssert (openFlags and O_CLOEXEC) != 0,
          "temporary file leaks to child processes"
        doAssert writtenMode == Mode(0o600), "copy was readable by others while written"
        writeFile(dst, Old)

      block interruptedWrite:
        let before = entries(dir)
        for kind in [statFails, shortWrite, chmodFails, closeFails]:
          for target in [dst, missing]:
            # A new file keeps the mode it was created with.
            if kind != chmodFails or target == dst:
              fault = kind
              expectIo target:
                discard edit(src, target, strip, comment)
              doAssert fault == noFault, $kind & " was not exercised"
              doAssert readFile(dst) == Old and not fileExists(missing),
                $kind & " changed target"
              doAssert entries(dir) == before, $kind & " left a temporary file"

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
