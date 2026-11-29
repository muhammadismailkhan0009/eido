## Verifies only the native substrate, not concurrent execution of managed Eido code.
import std/unittest
import eido_native_concurrency, eido_storage

type
  AddContext = object
    address: int64
    iterations: int64
  PublishContext = object
    park: NativePark
    value: int64
    output: EidoStorage[int8]
    workerId: int64

proc addWorker(raw: pointer) {.gcsafe.} =
  let context = cast[ptr AddContext](raw)
  for i in 0..<context.iterations:
    discard eido_native_method_NativeAtomics_intFetchAdd(context.address, 1)

proc publishWorker(raw: pointer) {.gcsafe.} =
  let context = cast[ptr PublishContext](raw)
  waitPark(context.park)
  context.workerId = nativeWorkerId()
  # Child allocates and parent releases the same backing after join.
  context.output = eidoStorageAllocateRaw(1, 8)
  let value = eidoStorageFromRaw[int64](context.output)
  eidoStorageWrite(value, 0, context.value)

proc alignedAddress(raw: EidoStorage[int8], alignment: int64): int64 =
  let base = cast[int64](raw.data)
  base + (alignment - base mod alignment) mod alignment

suite "Portable native concurrency":
  test "atomic contention and joined completion":
    let alignment = eido_native_method_NativeAtomics_intAlignment()
    let size = eido_native_method_NativeAtomics_intSize()
    var storage = eidoStorageAllocateRaw(1, size + alignment - 1)
    defer: eidoStorageRelease(storage)
    let address = alignedAddress(storage, alignment)
    eido_native_method_NativeAtomics_intStore(address, 0)
    var contexts: array[4, AddContext]
    var workers: array[4, NativeWorker]
    for i in 0..<workers.len:
      contexts[i] = AddContext(address: address, iterations: 50_000)
      require startWorker(workers[i], addWorker, addr(contexts[i]))
    for i in 0..<workers.len:
      check joinWorker(workers[i])
      check not joinWorker(workers[i])
    check eido_native_method_NativeAtomics_intLoad(address) == 200_000
    check nativeLogicalCpuCount() >= 1

  test "notification before wait, publication and cross-thread release":
    var context: PublishContext
    var worker: NativeWorker
    initPark(context.park)
    defer: deinitPark(context.park)
    context.value = 42
    # Signal first: the later wait must not miss the notification.
    notifyPark(context.park)
    require startWorker(worker, publishWorker, addr(context))
    require joinWorker(worker)
    check context.workerId != nativeWorkerId()
    check eidoStorageRead(eidoStorageFromRaw[int64](context.output), 0) == 42
    eidoStorageRelease(context.output)

  test "notification after worker start and repeated park":
    var context: PublishContext
    var worker: NativeWorker
    initPark(context.park)
    defer: deinitPark(context.park)
    for i in 1..20:
      require startWorker(worker, publishWorker, addr(context))
      context.value = i
      notifyPark(context.park)
      require joinWorker(worker)
      check eidoStorageRead(eidoStorageFromRaw[int64](context.output), 0) == i
      eidoStorageRelease(context.output)

type
  ConditionContext = object
    lock, condition: int64
    ready: bool
    observed: int64

proc conditionWorker(raw: pointer) {.gcsafe.} =
  let c = cast[ptr ConditionContext](raw)
  eido_native_method_NativeSync_lockAcquire(c.lock)
  while not c.ready:
    eido_native_method_NativeSync_conditionWait(c.condition, c.lock)
  c.observed = 73
  eido_native_method_NativeSync_lockRelease(c.lock)

suite "Portable native synchronization":
  test "caller-owned lock and condition synchronize a shared predicate":
    let lockAlign = eido_native_method_NativeSync_lockAlignment()
    let condAlign = eido_native_method_NativeSync_conditionAlignment()
    var lock = eidoStorageAllocateRaw(1, eido_native_method_NativeSync_lockSize() + lockAlign - 1)
    var cond = eidoStorageAllocateRaw(1, eido_native_method_NativeSync_conditionSize() + condAlign - 1)
    var context = ConditionContext(lock: alignedAddress(lock, lockAlign),
      condition: alignedAddress(cond, condAlign))
    eido_native_method_NativeSync_lockInitialize(context.lock)
    eido_native_method_NativeSync_conditionInitialize(context.condition)
    defer:
      eido_native_method_NativeSync_conditionDestroy(context.condition)
      eido_native_method_NativeSync_lockDestroy(context.lock)
      eidoStorageRelease(cond)
      eidoStorageRelease(lock)
    var worker: NativeWorker
    require startWorker(worker, conditionWorker, addr(context))
    eido_native_method_NativeSync_lockAcquire(context.lock)
    context.ready = true
    eido_native_method_NativeSync_conditionBroadcast(context.condition)
    eido_native_method_NativeSync_lockRelease(context.lock)
    require joinWorker(worker)
    check context.observed == 73
    check eido_native_method_NativeSync_lockTryAcquire(context.lock)
    eido_native_method_NativeSync_lockRelease(context.lock)
