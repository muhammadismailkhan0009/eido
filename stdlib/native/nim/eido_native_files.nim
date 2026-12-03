## Primitive regular-file operations. Policy, leases and transfer loops live in Eido.
when not defined(nimscript):
  import std/[os, unicode, times, sysrand, strutils]
  when defined(windows):
    import std/winlean as win
    proc fileType(handle: win.Handle): int32 {.stdcall, dynlib: "kernel32", importc: "GetFileType".}
    proc seekFile(handle: win.Handle, offset: int64, position: ptr int64, origin: int32): win.WINBOOL
      {.stdcall, dynlib: "kernel32", importc: "SetFilePointerEx".}
    proc sizeFile(handle: win.Handle, size: ptr int64): win.WINBOOL
      {.stdcall, dynlib: "kernel32", importc: "GetFileSizeEx".}
  elif defined(posix):
    import std/posix

  proc mapFileStatus(code: cint): int64 =
    when defined(windows):
      case code
      of 2, 3: -21'i64
      of 5: -13'i64
      of 6: -3'i64
      of 17: -26'i64
      of 32, 33: -18'i64
      of 80, 183: -22'i64
      of 123, 206: -23'i64
      of 267: -25'i64
      else: -16'i64
    elif defined(posix):
      if code == ENOENT: -21'i64
      elif code in [EACCES, EPERM]: -13'i64
      elif code == EBADF: -3'i64
      elif code == EEXIST: -22'i64
      elif code in [EISDIR, ENOTDIR]: -25'i64
      elif code in [ENAMETOOLONG, EINVAL]: -23'i64
      elif code == EXDEV: -26'i64
      else: -16'i64
    else: -17'i64

  proc fileStatus(): int64 = mapFileStatus(cint(osLastError()))

  proc validFilePath(path: string): bool =
    path.len > 0 and '\0' notin path and validateUtf8(path) == -1

  proc eido_native_method_NativeFiles_open*(path: string, access, creation: int64, append: bool, privateMode = false): int64 =
    if not validFilePath(path): return -23
    if access notin 0'i64..2'i64 or creation notin 0'i64..4'i64 or
        (access == 0 and (creation != 0 or append)) or
        (append and creation in [3'i64, 4'i64]): return -7
    when defined(windows):
      # Do not accept device namespace paths as regular files.
      if path.startsWith("\\\\.\\") or path.toUpperAscii().startsWith("\\\\?\\GLOBALROOT"): return -25
      var desired = if access == 0: win.GENERIC_READ elif access == 1: win.GENERIC_WRITE else: win.GENERIC_READ or win.GENERIC_WRITE
      if append:
        desired = (if access == 2: win.GENERIC_READ else: 0'i32) or 4'i32
      let disposition = case creation
        of 1: win.CREATE_NEW
        of 2, 4: win.OPEN_ALWAYS
        else: win.OPEN_EXISTING
      let handle = win.createFileW(newWideCString(path), desired,
        win.FILE_SHARE_READ or win.FILE_SHARE_WRITE or win.FILE_SHARE_DELETE,
        nil, disposition, win.FILE_ATTRIBUTE_NORMAL, 0)
      if handle == win.INVALID_HANDLE_VALUE: return fileStatus()
      if handle < 0 or fileType(handle) != 1:
        discard win.closeHandle(handle)
        return -25
      if creation in [3'i64,4'i64] and (seekFile(handle, 0, nil, 0) == 0 or win.setEndOfFile(handle) == 0):
        let failure = fileStatus()
        discard win.closeHandle(handle)
        return failure
      return int64(handle)
    elif defined(posix):
      var flags = if access == 0: O_RDONLY elif access == 1: O_WRONLY else: O_RDWR
      flags = flags or O_NONBLOCK
      when declared(O_CLOEXEC): flags = flags or O_CLOEXEC
      if creation in [1'i64,2'i64,4'i64]: flags = flags or O_CREAT
      if creation == 1: flags = flags or O_EXCL
      if append: flags = flags or O_APPEND
      var fd: cint
      while true:
        fd = posix.open(path.cstring, flags, Mode(if privateMode: 0o600 else: 0o666))
        if fd >= 0 or cint(osLastError()) != EINTR: break
      if fd < 0: return fileStatus()
      when not declared(O_CLOEXEC):
        if fcntl(fd, F_SETFD, FD_CLOEXEC) < 0:
          let failure = fileStatus()
          discard posix.close(fd)
          return failure
      var info: Stat
      if fstat(fd, info) != 0:
        let failure = fileStatus()
        discard posix.close(fd)
        return failure
      if not S_ISREG(info.st_mode):
        discard posix.close(fd)
        return -25
      if creation in [3'i64,4'i64] and ftruncate(fd, Off(0)) != 0:
        let failure = fileStatus()
        discard posix.close(fd)
        return failure
      return int64(fd)
    else: return -17

  # Pack nonnegative progress and a portable negative status without losing
  # either. Count is capped at signed 32 bits for the portable syscall ABI.
  const TransferBase* = 4294967296'i64
  proc packFileTransfer*(status, count: int64): int64 =
    -status * TransferBase + count

  proc eido_native_method_NativeFiles_transfer*(handle, address, count: int64, writing: bool): int64 =
    if handle < 0: return packFileTransfer(-3, 0)
    if count < 0 or (count > 0 and address <= 0): return packFileTransfer(-5, 0)
    if count == 0: return 0
    let amount = min(count, int64(high(int32)))
    let buffer = cast[pointer](uint(address))
    when defined(windows):
      var done: int32
      let ok = if writing: win.writeFile(win.Handle(handle), buffer, int32(amount), addr done, nil)
               else: win.readFile(win.Handle(handle), buffer, int32(amount), addr done, nil)
      if ok == 0:
        if not writing and cint(osLastError()) == 38: return packFileTransfer(-15, int64(done))
        return packFileTransfer(fileStatus(), int64(done))
      return packFileTransfer(if not writing and done == 0: -15'i64 else: 0'i64, int64(done))
    elif defined(posix):
      while true:
        let done = if writing: posix.write(cint(handle), buffer, int(amount))
                   else: posix.read(cint(handle), buffer, int(amount))
        if done >= 0: return packFileTransfer(if not writing and done == 0: -15'i64 else: 0'i64, int64(done))
        if cint(osLastError()) != EINTR: return packFileTransfer(fileStatus(), 0)
    else: return packFileTransfer(-17, 0)

  proc eido_native_method_NativeFiles_seek*(handle, offset, origin: int64): int64 =
    if handle < 0: return -3
    if origin notin 0'i64..2'i64: return -7
    when defined(windows):
      var position: int64
      if seekFile(win.Handle(handle), offset, addr position, int32(origin)) == 0: return fileStatus()
      return position
    elif defined(posix):
      when sizeof(Off) < sizeof(int64):
        if offset < int64(low(Off)) or offset > int64(high(Off)): return -17
      let resultOffset = lseek(cint(handle), Off(offset), cint(origin))
      if resultOffset < 0: return fileStatus()
      return int64(resultOffset)
    else: return -17

  proc eido_native_method_NativeFiles_size*(handle: int64): int64 =
    if handle < 0: return -3
    when defined(windows):
      var length: int64
      if sizeFile(win.Handle(handle), addr length) == 0: return fileStatus()
      return length
    elif defined(posix):
      var info: Stat
      if fstat(cint(handle), info) != 0: return fileStatus()
      return int64(info.st_size)
    else: return -17

  proc eido_native_method_NativeFiles_truncate*(handle, length: int64): int64 =
    if handle < 0: return -3
    if length < 0: return -7
    when defined(windows):
      var previous: int64
      if seekFile(win.Handle(handle), 0, addr previous, 1) == 0: return fileStatus()
      if seekFile(win.Handle(handle), length, nil, 0) == 0: return fileStatus()
      let outcome = if win.setEndOfFile(win.Handle(handle)) == 0: fileStatus() else: 0'i64
      let restored = seekFile(win.Handle(handle), previous, nil, 0)
      if outcome != 0: return outcome
      if restored == 0: return fileStatus()
      return 0
    elif defined(posix):
      when sizeof(Off) < sizeof(int64):
        if length > int64(high(Off)): return -17
      if ftruncate(cint(handle), Off(length)) != 0: return fileStatus()
      return 0
    else: return -17

  proc eido_native_method_NativeFiles_sync*(handle: int64, dataOnly: bool): int64 =
    if handle < 0: return -3
    when defined(windows):
      if win.flushFileBuffers(win.Handle(handle)) == 0: return fileStatus()
      return 0
    elif defined(posix):
      when defined(linux):
        let outcome = if dataOnly: fdatasync(cint(handle)) else: fsync(cint(handle))
      else:
        let outcome = fsync(cint(handle))
      if outcome != 0: return fileStatus()
      return 0
    else: return -17

  proc eido_native_method_NativeFiles_close*(handle: int64): int64 =
    if handle < 0: return -3
    when defined(windows):
      if win.closeHandle(win.Handle(handle)) == 0: return fileStatus()
      return 0
    elif defined(posix):
      # Never retry close after EINTR: descriptor may already be recycled.
      if posix.close(cint(handle)) != 0: return fileStatus()
      return 0
    else: return -17


  ## Explicit emergency close when a completion worker is unavailable.
  proc eido_native_method_NativeFiles_closeDirect*(handle: int64): int64 =
    eido_native_method_NativeFiles_close(handle)

  ## UTF-8 byte length at the existing native String boundary.
  proc eido_native_method_NativeFiles_textLength*(value: string): int64 =
    int64(value.len)

  ## Copies only into the validated caller-owned extent.
  proc eido_native_method_NativeFiles_copyText*(value: string, address, capacity: int64): int64 =
    if capacity < int64(value.len) or (value.len > 0 and address <= 0): return -5
    if value.len > 0: copyMem(cast[pointer](uint(address)), unsafeAddr value[0], value.len)
    int64(value.len)

  ## The bounded helper validates text before materializing an Eido String.
  proc eido_native_method_NativeFiles_validText*(address, count: int64): bool =
    if count < 0 or count > int64(high(int)) or (count > 0 and address <= 0): return false
    if count == 0: return true
    let bytes = cast[ptr UncheckedArray[char]](uint(address))
    validateUtf8(bytes.toOpenArray(0, int(count)-1)) == -1

  ## Copies a validated byte extent, including embedded NUL, at the ABI boundary.
  proc eido_native_method_NativeFiles_decodeText*(address, count: int64): string =
    result = newString(int(count))
    if count > 0: copyMem(addr result[0], cast[pointer](uint(address)), int(count))

  when defined(posix):
    proc renameRegular(source, destination: cstring): cint {.importc: "rename", header: "<stdio.h>".}
  when defined(windows):
    proc checkedFindClose(handle: win.Handle): win.WINBOOL {.stdcall, dynlib: "kernel32", importc: "FindClose".}

  ## Lexical path operations never access file contents.
  proc eido_native_method_NativeFiles_pathLexical*(path, other: string, operation: int64): string =
    if not validFilePath(path): return ""
    case operation
    of 0:
      if not validFilePath(other): return ""
      joinPath(path, other)
    of 1: parentDir(path)
    of 2: extractFilename(path)
    of 3: splitFile(path).ext
    of 4: normalizedPath(path)
    else: ""

  proc eido_native_method_NativeFiles_pathAbsolute*(path: string): bool =
    validFilePath(path) and isAbsolute(path)

  type NativePathText = object
    length: int
  proc textResult(value: string): int64 =
    if validateUtf8(value) != -1: return -24
    let payload = cast[ptr NativePathText](allocShared0(sizeof(NativePathText) + value.len))
    payload.length = value.len
    if value.len > 0: copyMem(cast[pointer](cast[uint](payload) + uint(sizeof(NativePathText))), unsafeAddr value[0], value.len)
    int64(cast[uint](payload))

  proc discardFileText*(handle: int64) =
    if handle > 0: deallocShared(cast[pointer](uint(handle)))

  proc eido_native_method_NativeFiles_takeText*(handle: int64): string =
    let payload = cast[ptr NativePathText](uint(handle))
    result = newString(payload.length)
    if payload.length > 0: copyMem(addr result[0], cast[pointer](uint(handle) + uint(sizeof(NativePathText))), payload.length)
    discardFileText(handle)

  proc eido_native_method_NativeFiles_resolvePath*(path: string, canonical: bool): int64 =
    if not validFilePath(path): return -23
    try:
      when defined(windows):
        # Nim's expandFilename is not a verified link-resolving canonicalizer
        # on Windows. Do not silently substitute lexical absolute paths.
        if canonical: return -17
      let value = if canonical: expandFilename(path) else: absolutePath(path)
      textResult(value)
    except OSError as error: mapFileStatus(cint(error.errorCode))
    except CatchableError: -16

  ## One portable, checked filesystem mutation. Atomic replace never falls
  ## back to copy/delete. Recursive removal refuses a symlink root.
  proc eido_native_method_NativeFiles_pathOp*(path, other: string, operation: int64): int64 =
    if not validFilePath(path): return -23
    if operation == 2 and not validFilePath(other): return -23
    try:
      case operation
      of 1:
        when defined(windows):
          if win.deleteFileW(newWideCString(path)) == 0: return fileStatus()
        elif defined(posix):
          if unlink(path.cstring) != 0: return fileStatus()
        else: return -17
      of 2:
        when defined(windows):
          if win.moveFileExW(newWideCString(path), newWideCString(other), 1) == 0: return fileStatus()
        elif defined(posix):
          if renameRegular(path.cstring, other.cstring) != 0: return fileStatus()
        else: return -17
      of 3:
        when defined(windows):
          if win.createDirectoryW(newWideCString(path)) == 0: return fileStatus()
        elif defined(posix):
          if mkdir(path.cstring, Mode(0o777)) != 0: return fileStatus()
        else: return -17
      of 4:
        createDir(path)
      of 5:
        when defined(windows):
          if win.removeDirectoryW(newWideCString(path)) == 0: return fileStatus()
        elif defined(posix):
          if rmdir(path.cstring) != 0: return fileStatus()
        else: return -17
      of 6:
        let info = getFileInfo(path, followSymlink = false)
        if info.kind != pcDir: return -25
        let full = normalizedPath(absolutePath(path))
        if parentDir(full) == full or parentDir(full).len == 0 or normalizedPath(path) in [".", ".."]: return -7
        removeDir(path, checkDir = true)
      else: return -7
      return 0
    except OSError as error: return mapFileStatus(cint(error.errorCode))
    except CatchableError: return -16

  ## Writes one consistent metadata snapshot into a four-Int borrowed extent.
  proc eido_native_method_NativeFiles_stat*(path: string, follow: bool, address: int64): int64 =
    if not validFilePath(path): return -23
    if address <= 0: return -5
    try:
      let info = getFileInfo(path, followSymlink = follow)
      let values = cast[ptr UncheckedArray[int64]](uint(address))
      values[0] = case info.kind
        of pcFile: (if info.isSpecial: 4'i64 else: 1'i64)
        of pcDir: 2'i64
        of pcLinkToFile, pcLinkToDir: 3'i64
      values[1] = int64(info.size)
      values[2] = info.lastWriteTime.toUnix()
      var permissions = 0'i64
      for flag in info.permissions: permissions = permissions or (1'i64 shl ord(flag))
      values[3] = permissions
      return 0
    except OSError as error: return mapFileStatus(cint(error.errorCode))
    except CatchableError: return -16

  when defined(windows):
    type NativeDirectory = object
      handle: win.Handle
      first: bool
      data: win.WIN32_FIND_DATA

  proc eido_native_method_NativeFiles_dirOpen*(path: string): int64 =
    if not validFilePath(path): return -23
    when defined(windows):
      try:
        if getFileInfo(path).kind != pcDir: return -25
      except OSError as error: return mapFileStatus(cint(error.errorCode))
      let state = cast[ptr NativeDirectory](allocShared0(sizeof(NativeDirectory)))
      state.handle = win.findFirstFileW(newWideCString(joinPath(path, "*")), state.data)
      if state.handle == win.INVALID_HANDLE_VALUE:
        let error = cint(osLastError())
        if error != 2:
          deallocShared(state)
          return mapFileStatus(error)
      state.first = true
      return int64(cast[uint](state))
    elif defined(posix):
      let handle = opendir(path.cstring)
      if handle == nil: return fileStatus()
      return int64(cast[uint](handle))
    else: return -17

  proc eido_native_method_NativeFiles_dirNext*(handle: int64): int64 =
    if handle <= 0: return -3
    when defined(windows):
      let state = cast[ptr NativeDirectory](uint(handle))
      if state.handle == win.INVALID_HANDLE_VALUE: return -15
      while true:
        if state.first: state.first = false
        elif win.findNextFileW(state.handle, state.data) == 0:
          let error = cint(osLastError())
          return if error == 18: -15'i64 else: mapFileStatus(error)
        let name = $cast[WideCString](addr state.data.cFileName[0])
        if name != "." and name != "..": return textResult(name)
    elif defined(posix):
      while true:
        posix.errno = 0
        let entry = readdir(cast[ptr DIR](uint(handle)))
        if entry == nil: return if posix.errno == 0: -15'i64 else: fileStatus()
        let name = $cast[cstring](addr entry.d_name[0])
        if name != "." and name != "..": return textResult(name)
    else: return -17

  proc eido_native_method_NativeFiles_dirClose*(handle: int64): int64 =
    if handle <= 0: return -3
    when defined(windows):
      let state = cast[ptr NativeDirectory](uint(handle))
      let outcome = if state.handle != win.INVALID_HANDLE_VALUE and checkedFindClose(state.handle) == 0: fileStatus() else: 0'i64
      deallocShared(state)
      return outcome
    elif defined(posix):
      if closedir(cast[ptr DIR](uint(handle))) != 0: return fileStatus()
      return 0
    else: return -17

  proc eido_native_method_NativeFiles_dirCloseDirect*(handle: int64): int64 =
    eido_native_method_NativeFiles_dirClose(handle)


  ## Random names are candidates only; exclusive creation is mandatory.
  proc eido_native_method_NativeFiles_tempCandidate*(directory, prefix: string): string =
    if not validFilePath(directory) or '/' in prefix or '\\' in prefix or '\0' in prefix or validateUtf8(prefix) != -1: return ""
    var random: array[16, byte]
    if not urandom(random): return ""
    var suffix = ""
    for value in random: suffix.add toHex(value, 2)
    joinPath(directory, prefix & suffix)

  proc eido_native_method_NativeFiles_tempOpen*(path: string): int64 =
    eido_native_method_NativeFiles_open(path, 2, 1, false, true)

  proc eido_native_method_NativeFiles_tempDirectory*(path: string): int64 =
    if not validFilePath(path): return -23
    when defined(windows):
      if win.createDirectoryW(newWideCString(path)) == 0: return fileStatus()
    elif defined(posix):
      if mkdir(path.cstring, Mode(0o700)) != 0: return fileStatus()
    else: return -17
    0

  ## Positional operations preserve the ordinary cursor. Windows uses a
  ## serialized seek/restore on the leased synchronous handle.
  proc eido_native_method_NativeFiles_transferAt*(handle,address,count,offset: int64, writing: bool): int64 =
    if handle < 0: return packFileTransfer(-3, 0)
    if offset < 0 or count < 0 or (count > 0 and address <= 0): return packFileTransfer(-5, 0)
    if count == 0: return 0
    when defined(windows):
      var previous: int64
      if seekFile(win.Handle(handle), 0, addr previous, 1) == 0: return packFileTransfer(fileStatus(), 0)
      if seekFile(win.Handle(handle), offset, nil, 0) == 0: return packFileTransfer(fileStatus(), 0)
      let transferred = eido_native_method_NativeFiles_transfer(handle,address,count,writing)
      if seekFile(win.Handle(handle), previous, nil, 0) == 0:
        return packFileTransfer(fileStatus(), transferred mod TransferBase)
      return transferred
    elif defined(posix):
      when sizeof(Off) < sizeof(int64):
        if offset > int64(high(Off)): return packFileTransfer(-17, 0)
      let buffer = cast[pointer](uint(address))
      let amount = int(min(count, int64(high(int32))))
      while true:
        let done = if writing: pwrite(cint(handle), buffer, amount, Off(offset))
                   else: pread(cint(handle), buffer, amount, Off(offset))
        if done >= 0: return packFileTransfer(if not writing and done == 0: -15'i64 else: 0'i64, int64(done))
        if cint(osLastError()) != EINTR: return packFileTransfer(fileStatus(), 0)
    else: return packFileTransfer(-17, 0)
