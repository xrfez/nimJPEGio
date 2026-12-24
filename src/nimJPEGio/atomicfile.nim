## Publishes a completed file by renaming a temporary sibling.

import std/[os, strutils]
when defined(windows):
  import std/[tempfiles, widestrs, winlean]
else:
  import std/posix

{.push raises: [OSError].}

func sibling(path, name: string): string =
  # Keep the directory spelling, including any ".." reached through a link.
  result = path[0 ..< path.len - path.splitPath.tail.len] & name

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
      result.path = sibling(dest, genTempPath(".jpeg-", ".tmp", ".").extractFilename)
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

  proc createSibling(dest: string): tuple[handle: FileHandle, path: string] =
    result.path = sibling(dest, ".jpeg-XXXXXX")
    result.handle = mkstemp(result.path.cstring)
    if result.handle < 0:
      raiseOSError(osLastError(), result.path)

  proc writeChunk(handle: FileHandle, data: pointer, size: int): int =
    result = posix.write(handle, data, size)
    if result < 0:
      raiseOSError(osLastError())

  proc closeChecked(handle: FileHandle) =
    if posix.close(handle) != 0:
      raiseOSError(osLastError(), "closing the temporary file")

  proc keepPermissions(handle: FileHandle, dest: string) =
    var info: Stat
    if stat(dest.cstring, info) == 0:
      # The file has already been written, so writing cannot clear special mode bits.
      if fchmod(handle, info.st_mode and Mode(0o7777)) != 0:
        raiseOSError(osLastError(), "setting the temporary file permissions")
    else:
      let err = osLastError()
      if err != OSErrorCode(ENOENT):
        raiseOSError(err, "reading destination permissions")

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
    var published = false
    try:
      try:
        writeAll(temp.handle, data)
        when defined(posix):
          keepPermissions(temp.handle, dest)
      finally:
        closeChecked(temp.handle)
      publish(temp.path, dest)
      published = true
    finally:
      if not published:
        removeFile(temp.path)
  except OSError as e:
    raise newException(IOError, "cannot replace JPEG file " & path & " (" & e.msg & ")")
