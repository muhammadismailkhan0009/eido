## Portable atomic access over caller-owned Storage. No independent allocation.
import std/atomics

type EidoFlowFault* = object of CatchableError
  status*, errorCode*: int64

proc eido_native_method_NativeScheduler_flowFailure*(status, errorCode: int64) =
  let fault = newException(EidoFlowFault, "unhandled Eido flow failure: status=" & $status & ", error=" & $errorCode)
  fault.status = status
  fault.errorCode = errorCode
  raise fault

proc nativeAt[T](address: int64): ptr T {.inline.} =
  if address <= 0 or uint64(address) > uint64(high(uint)) or
      uint64(address) mod uint64(alignof(T)) != 0:
    raise newException(AssertionDefect, "invalid Eido native concurrency address")
  cast[ptr T](uint(address))


proc eido_native_method_NativeAtomics_intSize*(): int64 =
  int64(sizeof(Atomic[int64]))

proc eido_native_method_NativeAtomics_intAlignment*(): int64 =
  int64(alignof(Atomic[int64]))

proc eido_native_method_NativeAtomics_intLoad*(address: int64): int64 =
  let cell = nativeAt[Atomic[int64]](address)
  cell[].load(moSequentiallyConsistent)

proc eido_native_method_NativeAtomics_intStore*(address: int64, value: int64) =
  let cell = nativeAt[Atomic[int64]](address)
  cell[].store(value, moSequentiallyConsistent)

proc eido_native_method_NativeAtomics_intExchange*(address: int64, value: int64): int64 =
  let cell = nativeAt[Atomic[int64]](address)
  cell[].exchange(value, moSequentiallyConsistent)

proc eido_native_method_NativeAtomics_intCompareExchange*(address: int64, expected: int64, desired: int64): bool =
  let cell = nativeAt[Atomic[int64]](address)
  var observed = expected
  cell[].compareExchange(observed, desired, moSequentiallyConsistent)

proc eido_native_method_NativeAtomics_intFetchAdd*(address: int64, amount: int64): int64 =
  let cell = nativeAt[Atomic[int64]](address)
  cell[].fetchAdd(amount, moSequentiallyConsistent)

proc eido_native_method_NativeAtomics_intFetchSubtract*(address: int64, amount: int64): int64 =
  let cell = nativeAt[Atomic[int64]](address)
  cell[].fetchSub(amount, moSequentiallyConsistent)

proc eido_native_method_NativeAtomics_boolSize*(): int64 =
  int64(sizeof(Atomic[bool]))

proc eido_native_method_NativeAtomics_boolAlignment*(): int64 =
  int64(alignof(Atomic[bool]))

proc eido_native_method_NativeAtomics_boolLoad*(address: int64): bool =
  let cell = nativeAt[Atomic[bool]](address)
  cell[].load(moSequentiallyConsistent)

proc eido_native_method_NativeAtomics_boolStore*(address: int64, value: bool) =
  let cell = nativeAt[Atomic[bool]](address)
  cell[].store(value, moSequentiallyConsistent)

proc eido_native_method_NativeAtomics_boolExchange*(address: int64, value: bool): bool =
  let cell = nativeAt[Atomic[bool]](address)
  cell[].exchange(value, moSequentiallyConsistent)

proc eido_native_method_NativeAtomics_boolCompareExchange*(address: int64, expected: bool, desired: bool): bool =
  let cell = nativeAt[Atomic[bool]](address)
  var observed = expected
  cell[].compareExchange(observed, desired, moSequentiallyConsistent)

# Internal execution substrate. These are typed backend facilities, not an
# Eido API for converting arbitrary addresses into executable code.
when compileOption("threads"):
  import std/[locks, monotimes, cpuinfo]

  type
    NativeWorkerEntry* = proc(context: pointer) {.nimcall, gcsafe.}
    NativeWorker* = object
      thread: Thread[pointer]
      entry: NativeWorkerEntry
      context: pointer
      started: bool
    NativePark* = object
      lock: Lock
      changed: Cond
      permit: bool

  proc workerEntry(record: pointer) {.thread.} =
    let worker = cast[ptr NativeWorker](record)
    worker.entry(worker.context)

  ## Only the owning controller may start/join this stable record. The
  ## record and its context must outlive the worker. One start per join.
  proc startWorker*(worker: var NativeWorker, entry: NativeWorkerEntry,
                    context: pointer): bool =
    if worker.started or entry.isNil:
      return false
    worker.entry = entry
    worker.context = context
    try:
      createThread(worker.thread, workerEntry, addr(worker))
      worker.started = true
      return true
    except ResourceExhaustedError:
      worker.entry = nil
      worker.context = nil
      return false

  proc joinWorker*(worker: var NativeWorker): bool =
    if not worker.started:
      return false
    joinThread(worker.thread)
    worker.started = false
    worker.entry = nil
    worker.context = nil
    true

  ## A one-consumer, coalescing permit. Notification before park is retained;
  ## predicate check and sleep are atomic with respect to notification.
  ## This parks OS workers, not logical continuations. It owns no memory.
  proc initPark*(park: var NativePark) =
    initLock(park.lock)
    initCond(park.changed)
    park.permit = false

  proc waitPark*(park: var NativePark) =
    acquire(park.lock)
    while not park.permit:
      wait(park.changed, park.lock)
    park.permit = false
    release(park.lock)

  proc notifyPark*(park: var NativePark) =
    acquire(park.lock)
    park.permit = true
    signal(park.changed)
    release(park.lock)

  ## Caller must establish quiescence of all users before destruction.
  proc deinitPark*(park: var NativePark) =
    deinitCond(park.changed)
    deinitLock(park.lock)

  proc nativeWorkerId*(): int64 = int64(getThreadId())
  proc nativeLogicalCpuCount*(): int64 = int64(max(1, countProcessors()))
  proc nativeMonotonicTicks*(): int64 = getMonoTime().ticks

# The built-in immutable String runtime owns its allocation list in Eido.
# Serialize only list insertion; shutdown is performed after all workers join.
when compileOption("threads"):
  var stringAllocationLock: Lock
  initLock(stringAllocationLock)

proc eido_native_method_StringRuntime_lockAllocations*() =
  when compileOption("threads"):
    acquire(stringAllocationLock)

proc eido_native_method_StringRuntime_unlockAllocations*() =
  when compileOption("threads"):
    release(stringAllocationLock)


# Internal native lock/condition ABI. All backing is supplied by Eido.
# These locks protect short runtime sections; never hold one across a
# continuation suspension. Threads-off builds have no scheduler provider.
when compileOption("threads"):
  proc eido_native_method_NativeSync_lockSize*(): int64 = int64(sizeof(Lock))
  proc eido_native_method_NativeSync_lockAlignment*(): int64 = int64(alignof(Lock))
  proc eido_native_method_NativeSync_lockInitialize*(address: int64) =
    initLock(nativeAt[Lock](address)[])
  proc eido_native_method_NativeSync_lockAcquire*(address: int64) =
    acquire(nativeAt[Lock](address)[])
  proc eido_native_method_NativeSync_lockTryAcquire*(address: int64): bool =
    tryAcquire(nativeAt[Lock](address)[])
  proc eido_native_method_NativeSync_lockRelease*(address: int64) =
    release(nativeAt[Lock](address)[])
  proc eido_native_method_NativeSync_lockDestroy*(address: int64) =
    deinitLock(nativeAt[Lock](address)[])
  proc eido_native_method_NativeSync_conditionSize*(): int64 = int64(sizeof(Cond))
  proc eido_native_method_NativeSync_conditionAlignment*(): int64 = int64(alignof(Cond))
  proc eido_native_method_NativeSync_conditionInitialize*(address: int64) =
    initCond(nativeAt[Cond](address)[])
  proc eido_native_method_NativeSync_conditionWait*(condition, lock: int64) =
    wait(nativeAt[Cond](condition)[], nativeAt[Lock](lock)[])
  proc eido_native_method_NativeSync_conditionSignal*(address: int64) =
    signal(nativeAt[Cond](address)[])
  proc eido_native_method_NativeSync_conditionBroadcast*(address: int64) =
    broadcast(nativeAt[Cond](address)[])
  proc eido_native_method_NativeSync_conditionDestroy*(address: int64) =
    deinitCond(nativeAt[Cond](address)[])
  proc eido_native_method_NativeSync_cpuCount*(): int64 = nativeLogicalCpuCount()
  proc eido_native_method_NativeSync_monotonicTicks*(): int64 = nativeMonotonicTicks()

# Stable worker ABI used only by the compiler-generated typed entry bridge.
# Backing and captured Eido identity lifetime belong to the Eido controller.
when compileOption("threads"):
  type NativeEidoWorker* = object
    worker*: NativeWorker
    body*: int64
    root*: int64
    status*: int64
    park*: NativePark

  proc eido_native_method_NativeWorkers_size*(): int64 = int64(sizeof(NativeEidoWorker))
  proc eido_native_method_NativeWorkers_alignment*(): int64 = int64(alignof(NativeEidoWorker))
  proc eidoWorkerAt*(address: int64): ptr NativeEidoWorker = nativeAt[NativeEidoWorker](address)
  proc eidoWorkerStarted*(worker: ptr NativeEidoWorker): bool = worker.worker.started
  proc eido_native_method_NativeWorkers_initialize*(address: int64) =
    initPark(eidoWorkerAt(address).park)
  proc eido_native_method_NativeWorkers_park*(address: int64) =
    waitPark(eidoWorkerAt(address).park)
  proc eido_native_method_NativeWorkers_notify*(address: int64) =
    notifyPark(eidoWorkerAt(address).park)
  proc eido_native_method_NativeWorkers_destroy*(address: int64) =
    let worker = eidoWorkerAt(address)
    doAssert not worker.worker.started, "worker must be joined before destruction"
    deinitPark(worker.park)
  proc eido_native_method_NativeSync_contextId*(): int64 = nativeWorkerId()

when compileOption("threads"):
  import std/os
  var schedulerLock: Lock
  var schedulerChanged: Cond
  var schedulerPolicyChanged: array[5, Cond]
  var schedulerGeneration: Atomic[int64]
  initLock(schedulerLock)
  initCond(schedulerChanged)
  for i in 0..<schedulerPolicyChanged.len: initCond(schedulerPolicyChanged[i])
  var logicalContextId {.threadvar.}: int64
  var schedulerHeld {.threadvar.}: bool
  proc nativeSchedulerLockHeld*(): bool = schedulerHeld
  proc eido_native_method_NativeScheduler_acquire*() =
    acquire(schedulerLock)
    schedulerHeld = true
  proc eido_native_method_NativeScheduler_release*() =
    schedulerHeld = false
    release(schedulerLock)
  # The Eido scheduler holds the lock while checking its queue predicate.
  # Waiting atomically releases the lock; notification is broadcast because
  # different worker policies share this condition.
  proc eido_native_method_NativeScheduler_waitWork*() =
    wait(schedulerChanged, schedulerLock)
  proc eido_native_method_NativeScheduler_waitPolicy*(policy: int64) =
    wait(schedulerPolicyChanged[int(policy)], schedulerLock)
  proc eido_native_method_NativeScheduler_notifyPolicy*(policy: int64) =
    broadcast(schedulerPolicyChanged[int(policy)])
  proc eido_native_method_NativeScheduler_notifyWork*() =
    broadcast(schedulerChanged)
    for i in 0..<schedulerPolicyChanged.len: broadcast(schedulerPolicyChanged[i])
  proc eido_native_method_NativeScheduler_generation*(): int64 =
    schedulerGeneration.load(moSequentiallyConsistent)
  proc eido_native_method_NativeScheduler_notifyChange*() =
    discard schedulerGeneration.fetchAdd(1, moSequentiallyConsistent)
    broadcast(schedulerChanged)
    broadcast(schedulerPolicyChanged[3])
    broadcast(schedulerPolicyChanged[4])
  proc eido_native_method_NativeScheduler_waitChange*(observed, timeoutMs: int64) =
    # Direct (non-CPS) callers may block. The predicate is checked while the
    # lock is held, so an earlier notification cannot be lost.
    if timeoutMs < 0:
      acquire(schedulerLock)
      while schedulerGeneration.load(moSequentiallyConsistent) == observed:
        wait(schedulerChanged, schedulerLock)
      release(schedulerLock)
    else:
      let started = nativeMonotonicTicks() div 1000000
      while schedulerGeneration.load(moSequentiallyConsistent) == observed and
          nativeMonotonicTicks() div 1000000 - started < timeoutMs:
        sleep(1)
  proc eido_native_method_NativeScheduler_pause*(milliseconds: int64) = sleep(int(milliseconds))
  proc eido_native_method_NativeScheduler_currentId*(): int64 =
    # Controller contexts use negative native IDs; task IDs are positive.
    if logicalContextId != 0: logicalContextId else: -nativeWorkerId()
  proc eido_native_method_NativeScheduler_swapId*(identity: int64): int64 =
    result = logicalContextId
    logicalContextId = identity

# Generic private mutator-local slots and publication/epoch primitives.
# The Eido policy owns region selection, root layout, tracing and reclamation.
when compileOption("threads"):
  var memoryPublicationLock: Lock
  initLock(memoryPublicationLock)
  proc eido_native_method_NativeMemoryLocal_lock*() = acquire(memoryPublicationLock)
  proc eido_native_method_NativeMemoryLocal_unlock*() = release(memoryPublicationLock)
else:
  proc eido_native_method_NativeMemoryLocal_lock*() = discard
  proc eido_native_method_NativeMemoryLocal_unlock*() = discard

var memoryLocalSlots {.threadvar.}: array[144, int64]
var memoryInvariantStack {.threadvar.}: seq[int64]
var memoryEpoch: Atomic[int64]
var memoryRequest: Atomic[bool]
var memoryBudget: Atomic[int64]
var localDebtEpoch {.threadvar.}: int64
var localDebtCount, localDebtBytes, localDebtBudget {.threadvar.}: int64

proc eido_native_method_NativeMemoryLocal_slot*(index: int64): int64 {.inline.} =
  memoryLocalSlots[int(index)]
proc eido_native_method_NativeMemoryLocal_setSlot*(index, value: int64) {.inline.} =
  memoryLocalSlots[int(index)] = value
proc eido_native_method_NativeMemoryLocal_epoch*(): int64 {.inline.} =
  memoryEpoch.load(moAcquire)
proc eido_native_method_NativeMemoryLocal_requested*(): bool {.inline.} =
  memoryRequest.load(moAcquire)
proc eido_native_method_NativeMemoryLocal_charge*(bytes: int64) =
  let epoch = memoryEpoch.load(moAcquire)
  if localDebtBudget == 0 or localDebtEpoch != epoch:
    localDebtEpoch = epoch
    localDebtCount = 0
    localDebtBytes = 0
    localDebtBudget = max(256'i64, memoryBudget.load(moRelaxed))
  inc localDebtCount
  localDebtBytes += bytes
  if localDebtCount >= localDebtBudget or localDebtBytes >= 4 * 1024 * 1024:
    memoryRequest.store(true, moRelease)
    localDebtCount = 0
    localDebtBytes = 0
proc eido_native_method_NativeMemoryLocal_advanceEpoch*(budget: int64) =
  memoryBudget.store(budget, moRelaxed)
  discard memoryEpoch.fetchAdd(1, moAcquireRelease)
  memoryRequest.store(false, moRelease)

# Single-writer counters in independent region metadata; observers use atomic
# loads. No global fetch-add on each allocation.
proc eido_native_method_NativeMemoryLocal_countAt*(address: int64): int64 {.inline.} =
  nativeAt[Atomic[int64]](address)[].load(moRelaxed)
proc eido_native_method_NativeMemoryLocal_addAt*(address, delta: int64) {.inline.} =
  discard nativeAt[Atomic[int64]](address)[].fetchAdd(delta, moRelaxed)
proc eido_native_method_NativeMemoryLocal_zeroBytes*(address, bytes: int64) =
  doAssert bytes >= 0 and bytes <= int64(high(int))
  if bytes > 0: zeroMem(cast[pointer](cast[uint](address)), int(bytes))
proc eido_native_method_NativeMemoryLocal_pushInvariant*(identity: int64) =
  memoryInvariantStack.add identity
proc eido_native_method_NativeMemoryLocal_popInvariant*(identity: int64) =
  doAssert memoryInvariantStack.len > 0 and memoryInvariantStack[^1] == identity
  memoryInvariantStack.setLen(memoryInvariantStack.len - 1)
proc eido_native_method_NativeMemoryLocal_hasInvariant*(identity: int64): bool =
  identity in memoryInvariantStack
