## Publishes a completed file by renaming a temporary sibling.

import std/[os, strutils, tempfiles]
when defined(windows):
  import std/[widestrs, winlean]
else:
  import std/[options, posix]

{.push raises: [OSError].}

func sibling(path, name: string): string =
  # Keep the directory spelling, including any ".." reached through a link.
  result = path[0 ..< path.len - path.splitPath.tail.len] & name

proc freshSibling(path: string): string =
  result = sibling(path, genTempPath(".jpeg-", ".tmp", ".").extractFilename)

proc destination(path: string): string =
  result = path
  var links = 0
  while symlinkExists(result):
    if links == 40:
      raise newException(OSError, "too many symbolic links")
    let target = expandSymlink(result)
    result =
      if target.isAbsolute:
        target
      else:
        sibling(result, target)
    inc links

when defined(windows):
  type FileHandle = Handle

  proc checkWritable(dest: string) =
    let attributes = getFileAttributesW(newWideCString(dest))
    if attributes == -1:
      let err = osLastError()
      if err != OSErrorCode(ERROR_FILE_NOT_FOUND) and
          err != OSErrorCode(ERROR_PATH_NOT_FOUND):
        raiseOSError(err, "reading destination permissions")
    elif (attributes and FILE_ATTRIBUTE_READONLY) != 0:
      raise newException(OSError, "destination is read-only")

  proc createSibling(dest: string): tuple[handle: FileHandle, path: string] =
    while true:
      result.path = freshSibling(dest)
      result.handle = createFileW(
        newWideCString(result.path),
        GENERIC_WRITE,
        0'i32,
        nil,
        CREATE_NEW,
        FILE_ATTRIBUTE_NORMAL,
        Handle(0),
      )
      if result.handle != INVALID_HANDLE_VALUE:
        break
      let err = osLastError()
      if err != OSErrorCode(ERROR_FILE_EXISTS):
        raiseOSError(err, result.path)

  proc writeChunk(handle: FileHandle, data: pointer, size: int): int =
    var written: int32
    if writeFile(handle, data, int32(size), addr written, nil) == 0:
      raiseOSError(osLastError())
    result = int(written)

  proc closeChecked(handle: FileHandle) =
    if closeHandle(handle) == 0:
      raiseOSError(osLastError(), "closing the temporary file")

  proc publish(temp, dest: string) =
    if moveFileExW(
      newWideCString(temp), newWideCString(dest), MOVEFILE_REPLACE_EXISTING
    ) == 0:
      raiseOSError(osLastError(), "renaming the temporary file")

else:
  type FileHandle = cint

  proc renameFile(src, dst: cstring): cint {.importc: "rename", header: "<stdio.h>".}

  proc existingMode(dest: string): Option[Mode] =
    var info: Stat
    if stat(dest.cstring, info) == 0:
      result = some(info.st_mode and Mode(0o7777))
    else:
      let err = osLastError()
      if err != OSErrorCode(ENOENT):
        raiseOSError(err, "reading destination permissions")
      result = none(Mode)

  proc createSibling(
      dest: string, replacing: bool
  ): tuple[handle: FileHandle, path: string] =
    # A replaced file may be private, so its copy is too until it has the same mode.
    # The system cuts the mode of a new file by the umask, as for any other file.
    let mode = Mode(if replacing: 0o600 else: 0o666)
    while true:
      result.path = freshSibling(dest)
      result.handle = posix.open(
        result.path.cstring, O_WRONLY or O_CREAT or O_EXCL or O_CLOEXEC, mode
      )
      if result.handle >= 0:
        break
      let err = osLastError()
      if err != OSErrorCode(EEXIST):
        raiseOSError(err, result.path)

  proc writeChunk(handle: FileHandle, data: pointer, size: int): int =
    result = posix.write(handle, data, size)
    if result < 0:
      raiseOSError(osLastError())

  proc closeChecked(handle: FileHandle) =
    if posix.close(handle) != 0:
      raiseOSError(osLastError(), "closing the temporary file")

  proc setMode(handle: FileHandle, mode: Mode) =
    if fchmod(handle, mode) != 0:
      raiseOSError(osLastError(), "setting the temporary file permissions")

  proc publish(temp, dest: string) =
    if renameFile(temp.cstring, dest.cstring) != 0:
      raiseOSError(osLastError(), "renaming the temporary file")

proc writeAll(handle: FileHandle, data: openArray[byte]) =
  var offset = 0
  while offset < data.len:
    let size = min(1 shl 20, data.len - offset)
    if writeChunk(handle, addr data[offset], size) != size:
      raise newException(OSError, "short write to the temporary file")
    offset += size

proc writeAtomically*(path: string, data: openArray[byte]) {.raises: [IOError].} =
  ## Writes a sibling and publishes it once its bytes and permissions are set.
  if '\0' in path:
    raise newException(IOError, "invalid JPEG destination path " & path)
  try:
    let dest = destination(path)
    when defined(windows):
      checkWritable(dest)
      let temp = createSibling(dest)
    else:
      let kept = existingMode(dest)
      let temp = createSibling(dest, kept.isSome)
    var published = false
    try:
      try:
        writeAll(temp.handle, data)
        when not defined(windows):
          if kept.isSome:
            # Set after the writing, which would clear special mode bits.
            setMode(temp.handle, kept.get)
      finally:
        closeChecked(temp.handle)
      publish(temp.path, dest)
      published = true
    finally:
      if not published:
        removeFile(temp.path)
  except OSError as e:
    # The first line is the system's reason; the rest names the temporary file.
    let reason = e.msg.splitLines()[0]
    raise
      newException(IOError, "cannot replace JPEG file " & path & " (" & reason & ")")
