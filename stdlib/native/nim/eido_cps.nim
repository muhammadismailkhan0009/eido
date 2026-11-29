## Private, single-owner stackless execution ABI. No scheduler or collector policy.
## Import alongside eido_storage; every frame owns exactly one Storage allocation.
import eido_storage
export eido_storage

type
  CpsAction* = enum
    caContinue, caPark, caReturn
  CpsRootHook* = proc(frame: ptr CpsFrame, slot: pointer, id: int, register: bool) {.nimcall, raises: [].}
  CpsBinding* = object
    storage: EidoStorage[int8]
    next*: ptr CpsBinding
    slot*: ptr int64
    token*: int64
  CpsWait* = object
    wakeAt*: int64
    statusDestination*: ptr int64
    statusPending*: bool
    changePending*: bool
    observedGeneration*: int64
    socketPending*: bool
    socketReady*: bool
    socketDescriptor*: int64
    socketWriting*: bool
    nativeJob*: int64
    jobSubmitted*: bool
  CpsPage* = object
    storage: EidoStorage[int8]
    previous: ptr CpsPage
    capacity, used: int
  CpsArena* = object
    top, spare: ptr CpsPage
  CpsFrame* = object
    parent*: ptr CpsFrame
    storage*: EidoStorage[int8]
    pc*: int
    destination*: pointer
    step*: proc(frame: ptr CpsFrame, current: var ptr CpsFrame): CpsAction {.nimcall.}
    cleanup*: proc(frame: ptr CpsFrame) {.nimcall, raises: [].}
    roots*: CpsRootHook
    layout*: cstring
    bindings*: ptr CpsBinding
    syncRoots*: proc(frame: ptr CpsFrame) {.nimcall.}
    wait*: ptr CpsWait
    arena*: ptr CpsArena
    arenaPage*: ptr CpsPage
    arenaMark*: int

var activeCpsArena* {.threadvar.}: ptr CpsArena

## Allocates one aligned root-registration record through the shared Storage substrate.
proc allocateCpsBinding*(): ptr CpsBinding =
  let raw = eidoStorageAllocateRaw(1, int64(sizeof(CpsBinding) + alignof(CpsBinding) - 1))
  let address = cast[uint](raw.data)
  let aligned = (address + uint(alignof(CpsBinding) - 1)) and not uint(alignof(CpsBinding) - 1)
  result = cast[ptr CpsBinding](aligned)
  result.storage = raw

## Releases a root-registration record only after its binding token is deregistered.
proc releaseCpsBinding*(binding: ptr CpsBinding) =
  var storage = binding.storage
  eidoStorageRelease(storage)

proc allocateCpsPage(capacity: int): ptr CpsPage =
  let raw = eidoStorageAllocateRaw(1, int64(sizeof(CpsPage) + capacity + alignof(CpsPage) - 1))
  let address = cast[uint](raw.data)
  let aligned = (address + uint(alignof(CpsPage) - 1)) and not uint(alignof(CpsPage) - 1)
  result = cast[ptr CpsPage](aligned)
  result.storage = raw
  result.capacity = capacity

proc releaseCpsPage(page: ptr CpsPage) =
  var backing = page.storage
  eidoStorageRelease(backing)

proc releaseCpsArena*(arena: var CpsArena) =
  while arena.top != nil:
    let page = arena.top
    doAssert page.used == 0
    arena.top = page.previous
    releaseCpsPage(page)
  if arena.spare != nil:
    releaseCpsPage(arena.spare)
    arena.spare = nil

proc pageOffset[T](page: ptr CpsPage): int =
  let base = cast[uint](page) + uint(sizeof(CpsPage))
  let cursor = base + uint(page.used)
  int(((cursor + uint(alignof(T) - 1)) and not uint(alignof(T) - 1)) - base)


proc allocateCpsFrame*[T](arena: ptr CpsArena = nil): ptr T =
  if arena != nil:
    var page = arena.top
    if page == nil or pageOffset[T](page) + sizeof(T) > page.capacity:
      let minimum = sizeof(T) + alignof(T) - 1
      let capacity = max(minimum, if page == nil: 512 else: min(16384, page.capacity * 2))
      var replacement: ptr CpsPage
      if arena.spare != nil and arena.spare.capacity >= minimum:
        replacement = arena.spare
        arena.spare = nil
      else:
        replacement = allocateCpsPage(capacity)
      replacement.previous = page
      arena.top = replacement
      page = replacement
    let offset = pageOffset[T](page)
    let previous = page.used
    result = cast[ptr T](cast[uint](page) + uint(sizeof(CpsPage) + offset))
    zeroMem(result, sizeof(T))
    page.used = offset + sizeof(T)
    let frame = cast[ptr CpsFrame](result)
    frame.arena = arena
    frame.arenaPage = page
    frame.arenaMark = previous
    return
  ## Round up within Storage backing, preserving its owning allocation base.
  let raw = eidoStorageAllocateRaw(1, int64(sizeof(T) + alignof(T) - 1))
  let address = cast[uint](raw.data)
  let aligned = (address + uint(alignof(T) - 1)) and not uint(alignof(T) - 1)
  let backing = eidoStorageRebaseOwnedRaw(raw, int64(aligned), 1, int64(sizeof(T)))
  result = cast[ptr T](eidoStorageFromRaw[T](backing).data)
  cast[ptr CpsFrame](result).storage = backing

proc disposeCpsFrame*(frame: ptr CpsFrame) =
  ## Cleanup must not raise; root deregistration precedes payload destruction/free.
  var backing = frame.storage
  let arena = frame.arena
  let page = frame.arenaPage
  let mark = frame.arenaMark
  if frame.cleanup != nil: frame.cleanup(frame)
  if arena == nil:
    eidoStorageRelease(backing)
  else:
    doAssert arena.top == page
    page.used = mark
    if page.used == 0 and page.previous != nil:
      arena.top = page.previous
      page.previous = nil
      if arena.spare != nil: releaseCpsPage(arena.spare)
      arena.spare = page

proc cancelCps*(current: var ptr CpsFrame) =
  ## Caller must quiesce pending completions before cancelling/freeing this chain.
  while current != nil:
    let frame = current
    current = frame.parent
    disposeCpsFrame(frame)

proc runCps*(current: var ptr CpsFrame, boundary: proc() {.nimcall.} = nil): bool =
  ## true = completed, false = parked. Resume only after completion writes result.
  ## Exactly one caller may run or modify a chain at any time.
  var yieldedOrCompleted = false
  try:
    while current != nil:
      let frame = current
      let action = frame.step(frame, current)
      if frame.syncRoots != nil: frame.syncRoots(frame)
      if current != nil and current != frame and current.syncRoots != nil:
        current.syncRoots(current)
      case action
      of caContinue: discard
      of caPark:
        yieldedOrCompleted = true
        return false
      of caReturn:
        doAssert current == frame
        current = frame.parent
        if current != nil and current.syncRoots != nil: current.syncRoots(current)
        disposeCpsFrame(frame)
      if boundary != nil: boundary()
    yieldedOrCompleted = true
    result = true
  finally:
    if not yieldedOrCompleted: cancelCps(current)
