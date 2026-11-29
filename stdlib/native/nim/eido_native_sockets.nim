## Thin adapter from Eido's primitive socket ABI to Nim's standard networking APIs.
## Eido owns descriptor lifetime, options and complete-transfer orchestration.
when not defined(nimscript) and compileOption("threads"):
  import eido_native_concurrency
when (defined(linux) or defined(macosx) or defined(windows)) and not defined(nimscript):
  import std/[net, nativesockets, os, monotimes, times, options]
  when defined(windows):
    import std/winlean as win
  else:
    import std/posix as posix

  const
    Closed = -3'i64
    InvalidBuffer = -5'i64
    InvalidAddress = -6'i64
    InvalidOptions = -7'i64
    TimedOut = -11'i64
    ResolutionFailed = -12'i64
    IoError = -16'i64

  ## Socket error retrieval must happen immediately at the native boundary.
  proc socketError(): OSErrorCode =
    when defined(windows): OSErrorCode(win.wsaGetLastError())
    else: osLastError()

  proc interrupted(code: OSErrorCode): bool =
    when defined(windows): cint(code) == win.WSAEINTR
    else: cint(code) == posix.EINTR

  proc wouldBlock(code: OSErrorCode): bool =
    when defined(windows): cint(code) == win.WSAEWOULDBLOCK
    else: cint(code) in [posix.EAGAIN, posix.EWOULDBLOCK]

  proc connectPending(code: OSErrorCode): bool =
    when defined(windows):
      # WSAEALREADY (10037) is not exported by Nim 2.4.2 winlean.
      cint(code) in [win.WSAEWOULDBLOCK, win.WSAEINPROGRESS, 10037.cint, win.WSAEINTR]
    else:
      cint(code) in [posix.EINPROGRESS, posix.EALREADY, posix.EINTR]

  ## Translate OS errors to the portable NetworkStatus values. Winsock
  ## constants missing from Nim winlean use documented WSA error numbers.
  proc status(code: OSErrorCode): int64 =
    if wouldBlock(code): return -1
    when defined(windows):
      case cint(code)
      of win.WSAENOTSOCK, win.WSAESHUTDOWN, 10009: Closed
      of 10049, 10047: InvalidAddress # WSAEADDRNOTAVAIL, WSAEAFNOSUPPORT
      of win.WSAEADDRINUSE: -8
      of 10061: -9 # WSAECONNREFUSED
      of win.WSAECONNRESET, win.WSAECONNABORTED, win.WSAENETRESET: -10
      of win.WSAETIMEDOUT: TimedOut
      of 10013: -13 # WSAEACCES
      of 10051, 10065, 10050: -14 # WSAENETUNREACH, WSAEHOSTUNREACH, WSAENETDOWN
      else: IoError
    else:
      # Nim imports errno constants from the C headers on some targets.
      let error = cint(code)
      if error in [posix.EBADF, posix.ENOTSOCK]: Closed
      elif error in [posix.EADDRNOTAVAIL, posix.EAFNOSUPPORT]: InvalidAddress
      elif error == posix.EADDRINUSE: -8
      elif error == posix.ECONNREFUSED: -9
      elif error in [posix.ECONNRESET, posix.EPIPE, posix.ECONNABORTED]: -10
      elif error == posix.ETIMEDOUT: TimedOut
      elif error in [posix.EACCES, posix.EPERM]: -13
      elif error in [posix.ENETUNREACH, posix.EHOSTUNREACH, posix.ENETDOWN]: -14
      else: IoError

  ## Convert a remaining monotonic duration into a bounded poll timeout.
  proc remaining(started: MonoTime, timeoutMs: int64): cint =
    if timeoutMs == 0: return -1
    let elapsed = (getMonoTime() - started).inMilliseconds
    cint(min(int64(high(cint)), max(0'i64, timeoutMs - elapsed)))

  ## Single readiness observation. Nim's existing OS bindings preserve
  ## descriptor width, high POSIX descriptors and Winsock exception readiness.
  proc pollReady(fd: SocketHandle, writing: bool, delay: cint): int64 =
    when defined(windows):
      var readers, writers, errors: win.TFdSet
      win.FD_ZERO(readers)
      win.FD_ZERO(writers)
      win.FD_ZERO(errors)
      if writing:
        win.FD_SET(fd, writers)
        win.FD_SET(fd, errors)
      else:
        win.FD_SET(fd, readers)
      var interval = win.Timeval(tv_sec: int32(delay div 1000),
        tv_usec: int32((delay mod 1000) * 1000))
      let ready = win.select(0, addr readers, addr writers, addr errors,
        if delay < 0: nil else: addr interval)
      if ready > 0: return 0
    else:
      var event = posix.TPollfd(fd: cint(fd),
        events: if writing: posix.POLLOUT else: posix.POLLIN)
      let ready = posix.poll(addr event, posix.Tnfds(1), delay)
      if ready > 0:
        return if (event.revents and posix.POLLNVAL) != 0: Closed else: 0'i64
    if ready < 0:
      let error = socketError()
      if not interrupted(error): return status(error)
    return -1

  proc waitReady(fd: SocketHandle, writing: bool, started: MonoTime, timeoutMs: int64): int64 =
    while true:
      let delay = remaining(started, timeoutMs)
      if delay == 0: return TimedOut
      let ready = pollReady(fd, writing, delay)
      if ready != -1: return ready

  ## Resolve with Nim, then use its native socket handle operations for each address.
  ## The shared deadline starts after DNS; each failed candidate is closed.
  proc openSocket(host: string, port, timeoutMs, backlog: int64, listening: bool): int64 =
    if '\0' in host or port < 0 or port > 65535 or (not listening and (host.len == 0 or port == 0)):
      return InvalidAddress
    if timeoutMs < 0 or (listening and (backlog <= 0 or backlog > high(cint).int64)):
      return InvalidOptions
    let address = if listening and host.len == 0: "0.0.0.0" else: host
    var resolved: ptr nativesockets.AddrInfo
    try:
      resolved = nativesockets.getAddrInfo(address, Port(port), nativesockets.AF_UNSPEC)
    except OSError:
      return ResolutionFailed
    defer: nativesockets.freeAddrInfo(resolved)
    let started = getMonoTime()
    result = IoError
    var candidate = resolved
    while candidate != nil:
      let current = candidate
      candidate = candidate.ai_next
      if remaining(started, timeoutMs) == 0: return TimedOut
      let family = nativesockets.toKnownDomain(current.ai_family)
      if family.isNone: continue
      var socket: net.Socket
      var keep = false
      try:
        # Unbuffered: the supplied Storage is already the transfer buffer.
        socket = net.newSocket(family.get, buffered = false, inheritable = false)
        let fd = socket.getFd()
        nativesockets.setBlocking(fd, false)
        if listening:
          socket.setSockOpt(net.OptReuseAddr, true)
          if nativesockets.bindAddr(fd, current.ai_addr, current.ai_addrlen.SockLen) != 0:
            result = status(socketError())
            continue
          socket.listen(cint(backlog))
        else:
          # The native Nim connect overload accepts the already-resolved address
          # (including IPv6 scope), avoiding a second DNS lookup.
          if nativesockets.connect(fd, current.ai_addr, current.ai_addrlen.SockLen) != 0:
            let error = socketError()
            if not connectPending(error):
              result = status(error)
              continue
            result = waitReady(fd, true, started, timeoutMs)
            if result == TimedOut: return
            if result < 0: continue
            let pending = nativesockets.getSockOptInt(fd, nativesockets.SOL_SOCKET, nativesockets.SO_ERROR)
            if pending != 0:
              result = status(OSErrorCode(pending))
              continue
        # net.Socket is an explicit-close wrapper; ownership passes to Eido.
        keep = true
        return int64(fd)
      except OSError as error:
        result = status(OSErrorCode(error.errorCode))
      finally:
        if socket != nil and not keep: socket.close()

  ## One partial direct transfer, with no temporary byte buffer.
  proc transfer(descriptor, address, count, timeoutMs: int64, sending: bool): int64 =
    if count < 0 or count > high(int).int64 or (count > 0 and address == 0):
      return InvalidBuffer
    if count == 0: return 0
    let fd = SocketHandle(descriptor)
    let data = cast[pointer](cast[uint](address))
    let started = getMonoTime()
    while true:
      when defined(windows):
        # Winsock's len is a C int. Preserve partial-transfer semantics.
        let amount = cint(min(count, high(cint).int64))
        let moved = if sending: nativesockets.send(fd, data, amount, 0)
                    else: nativesockets.recv(fd, data, amount, 0)
      else:
        let moved = if sending: nativesockets.send(fd, data, int(count), posix.MSG_NOSIGNAL)
                    else: nativesockets.recv(fd, data, int(count), 0)
      if moved >= 0: return int64(moved)
      let error = socketError()
      if interrupted(error):
        if timeoutMs >= 0 and remaining(started, timeoutMs) == 0: return TimedOut
        continue
      if not wouldBlock(error): return status(error)
      if timeoutMs < 0: return -1
      let ready = waitReady(fd, sending, started, timeoutMs)
      if ready < 0: return ready

  ## Query numeric endpoints through Nim's standard socket address API.
  proc endpoint(descriptor: int64, remote: bool): tuple[host: string, port: Port] =
    let fd = SocketHandle(descriptor)
    let domain = nativesockets.getSockDomain(fd)
    if remote: nativesockets.getPeerAddr(fd, domain)
    else: nativesockets.getLocalAddr(fd, domain)

## Resolve and establish one TCP connection.
proc eido_native_method_NativeSockets_connect*(host: string, port, timeoutMs: int64): int64 =
  when (defined(linux) or defined(macosx) or defined(windows)) and not defined(nimscript):
    openSocket(host, port, timeoutMs, 0, false)
  else: -17

## Bind one resolved local endpoint and listen.
proc eido_native_method_NativeSockets_listen*(host: string, port, backlog: int64): int64 =
  when (defined(linux) or defined(macosx) or defined(windows)) and not defined(nimscript):
    openSocket(host, port, 0, backlog, true)
  else: -17

## Accept one non-inheritable socket using Nim's native socket API.
proc eido_native_method_NativeSockets_accept*(descriptor, timeoutMs: int64): int64 =
  when (defined(linux) or defined(macosx) or defined(windows)) and not defined(nimscript):
    let started = getMonoTime()
    let fd = SocketHandle(descriptor)
    while true:
      let (client, _) = nativesockets.accept(fd, inheritable = false)
      if client != nativesockets.osInvalidSocket:
        try:
          nativesockets.setBlocking(client, false)
          when defined(macosx):
            # net.newSocket installs SO_NOSIGPIPE on creation; accepted raw
            # descriptors must receive the option explicitly as well.
            nativesockets.setSockOptInt(client, nativesockets.SOL_SOCKET,
              nativesockets.SO_NOSIGPIPE, 1)
          return int64(client)
        except OSError as error:
          nativesockets.close(client)
          return status(OSErrorCode(error.errorCode))
      let error = socketError()
      if interrupted(error):
        if timeoutMs >= 0 and remaining(started, timeoutMs) == 0: return TimedOut
        continue
      if not wouldBlock(error): return status(error)
      if timeoutMs < 0: return -1
      let ready = waitReady(fd, false, started, timeoutMs)
      if ready < 0: return ready
  else: -17

## Apply established connection options.
proc eido_native_method_NativeSockets_configure*(descriptor: int64, noDelay, keepAlive: bool): int64 =
  when (defined(linux) or defined(macosx) or defined(windows)) and not defined(nimscript):
    let fd = SocketHandle(descriptor)
    try:
      nativesockets.setSockOptInt(fd, int(nativesockets.IPPROTO_TCP), int(net.toCInt(net.OptNoDelay)), int(noDelay))
      nativesockets.setSockOptInt(fd, nativesockets.SOL_SOCKET, nativesockets.SO_KEEPALIVE, int(keepAlive))
      0
    except OSError as error: status(OSErrorCode(error.errorCode))
  else: -17

## Receive into caller-owned Storage.
proc eido_native_method_NativeSockets_receive*(descriptor, address, count, timeoutMs: int64): int64 =
  when (defined(linux) or defined(macosx) or defined(windows)) and not defined(nimscript):
    transfer(descriptor, address, count, timeoutMs, false)
  else: -17

## Send from caller-owned Storage.
proc eido_native_method_NativeSockets_send*(descriptor, address, count, timeoutMs: int64): int64 =
  when (defined(linux) or defined(macosx) or defined(windows)) and not defined(nimscript):
    transfer(descriptor, address, count, timeoutMs, true)
  else: -17

## Return the numeric endpoint host.
proc eido_native_method_NativeSockets_host*(descriptor: int64, remote: bool): string =
  when (defined(linux) or defined(macosx) or defined(windows)) and not defined(nimscript):
    try: return endpoint(descriptor, remote).host
    except CatchableError: discard
  ""

## Return the endpoint port or a portable error.
proc eido_native_method_NativeSockets_port*(descriptor: int64, remote: bool): int64 =
  when (defined(linux) or defined(macosx) or defined(windows)) and not defined(nimscript):
    try: int64(uint16(endpoint(descriptor, remote).port))
    except OSError as error: status(OSErrorCode(error.errorCode))
    except IOError: IoError
  else: -17

## Nim has no portable half-close method; dispatch through its existing platform binding.
proc eido_native_method_NativeSockets_shutdownWrite*(descriptor: int64): int64 =
  when (defined(linux) or defined(macosx) or defined(windows)) and not defined(nimscript):
    when defined(windows):
      let stopped = win.shutdown(SocketHandle(descriptor), 1) # SD_SEND
    else:
      let stopped = posix.shutdown(SocketHandle(descriptor), posix.SHUT_WR)
    if stopped == 0: 0'i64
    else: status(socketError())
  else: -17

## Explicit closure through Nim's native socket API.
proc eido_native_method_NativeSockets_close*(descriptor: int64) =
  when (defined(linux) or defined(macosx) or defined(windows)) and not defined(nimscript):
    nativesockets.close(SocketHandle(descriptor))


# Private readiness bridge. Eido holds a descriptor lease during every wait;
# closing a socket signals the scheduler before the last lease releases it.
proc eidoSocketReadyNow*(descriptor: int64, writing: bool): bool =
  when (defined(linux) or defined(macosx) or defined(windows)) and not defined(nimscript):
    pollReady(SocketHandle(descriptor), writing, 0) != -1
  else: true

proc eido_native_method_NativeSockets_waitReady*(descriptor: int64, writing: bool,
    observed, timeoutMs: int64): int64 =
  when (defined(linux) or defined(macosx) or defined(windows)) and not defined(nimscript):
    # Direct callers check their close predicate periodically. CPS callers
    # instead register readiness and release their execution worker.
    let delay = if timeoutMs < 0: 10.cint else: cint(min(10'i64, timeoutMs))
    pollReady(SocketHandle(descriptor), writing, delay)
  else: -17

when not defined(nimscript) and compileOption("threads"):
  proc eido_native_method_NativeSockets_lock*() =
    eido_native_method_NativeScheduler_acquire()
  proc eido_native_method_NativeSockets_unlock*() =
    eido_native_method_NativeScheduler_release()
  proc eido_native_method_NativeSockets_generation*(): int64 =
    eido_native_method_NativeScheduler_generation()
  proc eido_native_method_NativeSockets_notifyChange*() =
    eido_native_method_NativeScheduler_notifyChange()
  proc eido_native_method_NativeSockets_monotonicMs*(): int64 =
    eido_native_method_NativeSync_monotonicTicks() div 1000000

# Shared, primitive-only job state. Only the blocking worker constructs a Nim
# string from the copied bytes; neither a GC reference nor an Eido object
# crosses the native worker boundary. Completion is published under the
# scheduler lock; the owning continuation consumes it exactly once.
when not defined(nimscript) and compileOption("threads"):
  type SocketJob = object
    host: pointer
    length: int
    port, option: int64
    listening, done: bool
    value: int64

  proc socketJobAt(handle: int64): ptr SocketJob =
    cast[ptr SocketJob](cast[uint](handle))

  proc eidoSocketJobCreate*(host: string, port, option: int64, listening: bool): int64 =
    let job = cast[ptr SocketJob](allocShared0(sizeof(SocketJob)))
    job.length = host.len
    job.host = allocShared0(max(1, host.len))
    if host.len > 0: copyMem(job.host, unsafeAddr host[0], host.len)
    job.port = port
    job.option = option
    job.listening = listening
    int64(cast[uint](job))

  proc eidoSocketJobDone*(handle: int64): bool = socketJobAt(handle).done

  proc eidoSocketJobReject*(handle: int64) =
    # Caller holds the scheduler lock; no worker was admitted.
    let job = socketJobAt(handle)
    job.value = -17
    job.done = true
    eido_native_method_NativeScheduler_notifyChange()

  proc eido_native_method_NativeSocketJobs_run*(handle: int64) =
    let job = socketJobAt(handle)
    var host = newString(job.length)
    if job.length > 0: copyMem(addr host[0], job.host, job.length)
    var value = -16'i64
    try:
      value = if job.listening:
        eido_native_method_NativeSockets_listen(host, job.port, job.option)
      else:
        eido_native_method_NativeSockets_connect(host, job.port, job.option)
    except CatchableError:
      discard
    eido_native_method_NativeScheduler_acquire()
    job.value = value
    job.done = true
    eido_native_method_NativeScheduler_notifyChange()
    eido_native_method_NativeScheduler_release()

  proc eidoSocketJobConsume*(handle: int64, cancelled: bool): int64 =
    let job = socketJobAt(handle)
    doAssert job.done
    result = job.value
    if cancelled:
      if result >= 0: eido_native_method_NativeSockets_close(result)
      result = -2
    deallocShared(job.host)
    deallocShared(job)
