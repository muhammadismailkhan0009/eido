# Concurrency specification

Status: approved design (2026-11-27); implementation in progress. The API below is the target, not a statement that all operations are available. User approved one integrated campaign, with no commit until explicit approval.

## Architecture and semantics

- Ordinary calls preserve sequential evaluation order; concurrency begins only at explicit task submission. Suspension is inferred and transparent, not implicit parallelization. The later contextual flow notation is described below; there is still no general exception system.
- Compiler: infer suspension transitively after specialization and interface resolution, lower suspendable HIR into stackless continuations; normalize expressions, construct CFG, compute live slots, preserve receivers, locals, call/return, loops, contracts, and cleanup. Directly compile non-suspending functions. Generated typed entry/resume bridge; no public integer-to-code-pointer operation. Initially Nim pass, independent of backend-specific scheduling, eligible for future Eido migration.
- Eido runtime: Storage-backed frames/task records, scheduling, bounded queues, logical context identity, wait registration, monotonic timers, cancellation, structured lifetimes, dependency graph. Portable native provider: Nim threads, atomics, locks/conditions, clock and socket selectors; no direct Linux-specific syscalls. OS-thread scheduling and stackless scheduling remain distinct capabilities.
- Compiler policy-neutral memory lifecycle integration; preserve custom memory policy selection. Eido implements policy/orchestration, not Nim GC. Target Linux, Windows, macOS; do not advertise untested target support.
- Direct runtime submissions are owned by the runtime and independent of lexical scopes. Explicit task scopes own their children; completed scoped handles may escape but running children cannot. Explicit resource close, no implicit copying, no forced thread termination. Correctly synchronized programs only; no claim of automatic data race freedom.
- Atomics use provider-defined size/alignment and sequential consistency. Publish with proper happens-before; spawn publishes arguments, successful join/acquire/receive observes preceding writes. Close must not race with active operations, and storage cannot be released while borrowed.
- One logical context executes a continuation at most once at a time. Park must register atomically with predicate checking; notify, timeout and cancel compete for a single completion. Native locks are never held across continuation suspension.

## Public API target

One module eido.stdlib.concurrency; semantic internal directories, interface or static-factory exports. Types below use existing source syntax; signatures are normative targets, with implementation fixes tracked in this document. Factories snapshot options. No method overloading/default parameters.

```eido
interface AtomicInt {
    function load() returns Int;
    function store(Int value);
    function exchange(Int value) returns Int;
    function compareExchange(Int expected, Int desired) returns Bool;
    function fetchAdd(Int amount) returns Int;
    function fetchSubtract(Int amount) returns Int;
    function close();
}
class AtomicInts { function create(Int initial) returns AtomicInt; }
interface AtomicBool {
    function load() returns Bool;
    function store(Bool value);
    function exchange(Bool value) returns Bool;
    function compareExchange(Bool expected, Bool desired) returns Bool;
    function close();
}
class AtomicBools { function create(Bool initial) returns AtomicBool; }
class RuntimeOptions {
    Int computeWorkers; Int ioWorkers; Int blockingWorkers;
    Int maxPendingTasks; Int maxDedicatedThreads;
    function defaults() returns RuntimeOptions;
    function setComputeWorkers(Int count);
    function setIoWorkers(Int count);
    function setBlockingWorkers(Int count);
    function setMaxPendingTasks(Int count);
    function setMaxDedicatedThreads(Int count);
}
interface ExecutionRuntime {
    function workerCount() returns Int;
    function activeTasks() returns Int;
    function shutdown() returns Int;
}
class RuntimeResult { Int status; ExecutionRuntime? runtime; }
class Runtimes { function create(RuntimeOptions options) returns RuntimeResult; }
class ExecutionPolicy {
    function compute() returns Int;
    function io() returns Int;
    function blocking() returns Int;
    function dedicated() returns Int;
}
class TaskOptions {
    Int policy;
    function defaults() returns TaskOptions;
    function setPolicy(Int policy);
}
interface TaskBody<T> { function run() returns TaskResult<T>; }
class TaskResult<T> { Int status; Int errorCode; T? value; }
class TaskResults<T> {
    function success(T value) returns TaskResult<T>;
    function failed(Int errorCode) returns TaskResult<T>;
    function cancelled() returns TaskResult<T>;
}
interface Task<T> {
    function id() returns Int;
    function isDone() returns Bool;
    function join() returns TaskResult<T>;
    function joinFor(Int timeoutMs) returns TaskResult<T>;
    function wait() returns Int;
    function waitFor(Int timeoutMs) returns Int;
    function result() returns TaskResult<T>;
    function cancel() returns Bool;
}
class TaskStartResult<T> { Int status; Task<T>? task; }
class Tasks<T> {
    function cpu(ExecutionRuntime runtime, TaskBody<T> body) returns Task<T>;
    function io(ExecutionRuntime runtime, TaskBody<T> body) returns Task<T>;
    function blocking(ExecutionRuntime runtime, TaskBody<T> body) returns Task<T>;
    function dedicated(ExecutionRuntime runtime, TaskBody<T> body) returns Task<T>;
    function start(TaskScope scope, TaskBody<T> body, TaskOptions options)
        returns TaskStartResult<T>;
}
interface ActionBody { function run() returns Int; }
class Actions {
    function start(TaskScope scope, ActionBody body, TaskOptions options)
        returns TaskStartResult<Bool>;
}
interface TaskScope {
    function id() returns Int;
    function activeTasks() returns Int;
    function isCancellationRequested() returns Bool;
    function cancel();
}
class ScopeOptions {
    Int maxChildren;
    function defaults() returns ScopeOptions;
    function setMaxChildren(Int count);
}
interface ScopeBody<T> { function run(TaskScope scope) returns TaskResult<T>; }
class Scopes<T> {
    function run(ExecutionRuntime runtime, ScopeBody<T> body, ScopeOptions options)
        returns TaskResult<T>;
}
class Execution {
    function currentId() returns Int;
    function isCancellationRequested() returns Bool;
    function checkpoint() returns Int;
    function yield() returns Int;
    function sleep(Int milliseconds) returns Int;
}
interface Mutex {
    function lock() returns Int;
    function lockFor(Int timeoutMs) returns Int;
    function tryLock() returns Bool;
    function unlock();
    function close() returns Int;
}
class Mutexes { function create() returns Mutex; }
interface Semaphore {
    function acquire(Int permits) returns Int;
    function acquireFor(Int permits, Int timeoutMs) returns Int;
    function tryAcquire(Int permits) returns Bool;
    function release(Int permits) returns Int;
    function available() returns Int;
    function close() returns Int;
}
class Semaphores { function create(Int initialPermits, Int maximumPermits) returns Semaphore; }
interface Event {
    function wait() returns Int;
    function waitFor(Int timeoutMs) returns Int;
    function isSignalled() returns Bool;
    function signal();
    function reset();
    function close() returns Int;
}
class Events { function create(Bool initiallySignalled) returns Event; }
interface Latch {
    function countDown();
    function remaining() returns Int;
    function wait() returns Int;
    function waitFor(Int timeoutMs) returns Int;
    function close() returns Int;
}
class Latches { function create(Int count) returns Latch; }
interface Barrier {
    function arriveAndWait() returns Int;
    function arriveAndWaitFor(Int timeoutMs) returns Int;
    function close() returns Int;
}
class Barriers { function create(Int participants) returns Barrier; }
class ReceiveResult<T> { Int status; T? value; }
interface Channel<T> {
    function send(T value) returns Int;
    function sendFor(T value, Int timeoutMs) returns Int;
    function trySend(T value) returns Int;
    function receive() returns ReceiveResult<T>;
    function receiveFor(Int timeoutMs) returns ReceiveResult<T>;
    function tryReceive() returns ReceiveResult<T>;
    function capacity() returns Int;
    function size() returns Int;
    function close() returns Int;
}
class Channels<T> { function create(Int capacity) returns Channel<T>; }
interface Mapper<A, B> { function run(A value) returns TaskResult<B>; }
class Maps<A, B> {
    function map(TaskScope scope, Task<A> source, Mapper<A, B> mapper, TaskOptions options)
        returns TaskStartResult<B>;
}
interface Combiner<A, B, R> { function run(A first, B second) returns TaskResult<R>; }
class Combinations<A, B, R> {
    function combine(TaskScope scope, Task<A> first, Task<B> second,
        Combiner<A, B, R> combiner, TaskOptions options) returns TaskStartResult<R>;
}
```

TaskStatus static functions: success=0, failed=-1, cancelled=-2, timedOut=-3,
rejected=-4, closed=-5, wouldBlock=-6, invalid=-7, broken=-8, unsupported=-9, busy=-10.
Application failure codes are separate. Success requires present payload, failure/cancellation absent payload. Result envelopes fresh, payload identity preserved subject to existing copy/ref rules. Non-optional primitive, class, String, interface values; no borrowed Storage result. ActionBody status maps to Bool success payload. Recoverable failures are explicit; fatal contract violations remain fatal.

Runtime defaults: max(1, logical CPUs-1) compute workers, 1 I/O worker, 4 blocking workers, 4096 outstanding tasks, 32 dedicated threads. Scope limit configurable, finite. Admission nonblocking; closing scopes reject; scope body owns submission, nested scopes permitted; first reported failure cancels siblings, descendants cancel, wait for all on exit. Join timeout does not cancel task; reject self-join. Cancellation cooperative, wake parked task with status; no arbitrary thread interruption. Blocking/dedicated entries cannot call suspendable task operations in initial implementation. Computation dependencies same scope, already-created tasks -> new task, failed/cancelled dependencies skip computation. No general deadlock guarantee.

Mutex logical context ownership, non-reentrant; semaphore bounded; event manual-reset; latch one-shot; barrier reusable, timeout/cancel breaks generation. Channels MPMC bounded or rendezvous at capacity 0, close rejects senders, drains buffered values then closed. Queue-held values remain rooted; shared identity does not imply exclusive ownership. All waiting operations cancellation-aware and timeout-aware, use monotonic time. Busy close where holders/waiters remain unless documented close/wake protocol.

## Memory and execution coordination

- Verify shared allocation/release in Storage and maintain alignment/descriptor guarantees, benchmark allocator change.
- Initial GC/RC design: coordinated stop-the-world reclamation, registered mutator contexts, safe boundaries, protected native operations and pending frame roots. Registry locking alone is insufficient. All live identity slots (running/suspended frames, queued receivers, captures/results, channels) must be registered before publication and deregistered after last use. Raw Storage is not implicitly traced. Type metadata immutable after initialization. Policy capability negotiation rejects incompatible custom policies; no compiler GC/RC branches.
- Proposed neutral policy hooks contextEnter/Leave/Suspend/Resume(Int contextId), extend existing binding events as needed. Actual signatures must be validated before activation.
- Copy memo operation-local, String allocation bookkeeping synchronized (full reclamation separate), invariant recursion context/object-local, temporary protection context-local, joined shutdown before memory/String shutdown. No-policy mode preserves existing no-object-identity restrictions; manual primitive concurrency is separate future work.
- Explicit shared state must be synchronized. Copy is not an atomic snapshot. Interface/resource handles preserve opaque identity. No implicit ownership transfer.

## TCP

Preserve public API; portable nonblocking socket readiness and reactor, DNS offload, monotonic operation deadlines, cancellation and close coordination. One reader and one writer per connection. Existing Linux gate must be removed through portable provider work; no platform support claims before testing.

## Acceptance and boundaries

Test atomic races/alignment/publication/cross-thread free; task limits, CPS expression order/loops/recursion/contracts/interfaces/generics; one worker running other tasks while parked; wake/cancel races, timeout, closure, barrier generations, rendezvous; scope failures, dependencies, GC/RC roots and reclamation, simultaneous copies, shutdown; concurrent TCP under both standard policies; diagnostics/LSP, installed SDK and regression suite; Linux/Windows/macOS build/run, stress and sanitizers. Benchmark spawn/join, yield, ordinary calls, sleeping tasks, channel ping-pong, contention, CPU scaling, mixed I/O, server and frame bytes, plus existing Storage workloads. No performance claim without equivalent work measurements.
Excluded: automatic parallelization, reactive variables, BoC, regions, STM, actors, work stealing, lock-free scheduling, multi-channel select, GPU, preemption, new concurrency keywords, lambdas, general exceptions. No external Stagelane dependency.

## Implementation ledger

The full specification is approved. Public operations must not be exported as working until supported; no placeholder success implementations. In-progress work must not enable unsafe managed parallel execution.

### Implemented foundation (2026-11-27, uncommitted)

- Public SDK subset: AtomicInt/AtomicInts, AtomicBool/AtomicBools and TaskStatus. Cells allocate aligned native backing through Storage, use sequentially consistent operations, and must be explicitly closed after all users quiesce. Close is idempotent; operations after close fail their contract. Concurrent close is unsupported.
- Native provider: shared Storage allocation/release, typed worker entry and join, condition-based park/notify, native lock/condition lifecycle, monotonic clock, worker identity and CPU count. Worker and park records remain private backend facilities; their tests do not establish arbitrary Eido managed-task safety.
- Compiler: suspension call-graph/fixed-point analysis and backend-independent continuation control-flow plans with liveness and publication slots. Tested independently; not yet activated in the project pipeline. No executable continuation emitter, typed task-entry bridge or frame lifetime/cleanup emission yet.
- Memory preparation: operation-local copy memo, serialized String allocation-list insertion, and policy-neutral contextEnter/Leave/Suspend/Resume bindings plus concurrentExecution capability validation. Lifecycle events are not emitted yet. Standard GC and RC do not declare concurrent execution; neither collector is safe for parallel managed mutators yet. String reclamation remains unchanged.
- Internal task record transitions: ready/running/parking/parked/wake-pending/terminal, generation checks, single winning wake and delayed ready publication until worker handoff. Caller must hold scheduler lock; cancellation return is a wake/enqueue decision, not a public success flag. Tested deterministic transitions; no runtime queue, timer or wait registration yet.
- The embedded manifest, native-support cache and test selectors include the implemented subset. The specification above remains the complete approved target, not a list of currently usable APIs.

### Managed OS-thread implementation (2026-11-27, uncommitted)
- A private typed WorkerEntry bridge roots managed entry objects before worker publication, invokes the generated interface dispatcher, and joins before releasing worker roots. NativeWorkers remains SDK-private. Compiler-generated policy-binding locks serialize runtime registry operations; standard GC and RC advertise concurrent-execution capability. Both policies defer collection while joined worker epochs are active. This is a provisional retention strategy, not the approved coordinated stop-the-world collector. Long-lived runtimes can retain all allocations until shutdown; context-local invariant and temporary-root coordination still require completion.
- Eido RuntimeState, RuntimeRegistry, TaskCell, ScopeState and queues implement public bounded compute/I/O/blocking OS-thread pools, task/scope admission, logical identity, cooperative cancellation, result envelopes and joined shutdown. The dedicated policy is currently rejected as unsupported. Waits, sleep and joins poll and occupy OS workers; nested waits can exhaust a pool. Scope failure-code-zero handling and broader cancellation races need further coverage.
- Eido synchronization and communication classes implement mutex, semaphore, event, latch, barrier and bounded/rendezvous channel operations. Current waits use the OS-thread polling path, not CPS. Sequential behavior is tested under both standard policies; parallel rendezvous and contention stress remain to be verified.
- The executable CPS emitter and Storage-backed frame driver in compiler/src/backend/nim/emitter/cps have standalone generated-code tests for nested calls, branching, loops, repeated suspension, cancellation/cleanup and 5,000 stackless calls. They are not wired to the normal project compiler/scheduler; the root hook is not yet backed by real GC/RC adapters.
- TCP provider now has Linux, Windows and macOS code paths through Nim's platform bindings; target semantic checks passed for all three and native Linux loopback/timeout/half-close passed. This remains synchronous TCP, not scheduler-aware reactor I/O. No Windows/macOS native execution verified.
- Verified private managed-worker parallel execution, public task/scope parallel execution and synchronization/channel sequential behavior under GC and RC. The full approved concurrency model is not complete.

### Dependency scheduling, dedicated execution and scope coordination (2026-11-27, uncommitted)

- Public Mapper, Maps, Combiner and Combinations now submit same-scope dependencies. Scope-local completion markers are published with the task result under the scheduler lock; the queue selects only ready or cancelled tasks. Cross-scope dependencies are rejected. Completed markers are detached at scope exit; escaped task handles remain valid. Dependency records retain no task payload.
- Dedicated execution uses an Eido-owned supervisor and a native worker record per dispatched task. Pending and running dedicated admissions reserve capacity against maxDedicatedThreads; this conservative reservation bounds the number of live native workers. A completed record is joined before its Storage is freed. Native creation failure after admission is reported as task failure with rejected error code, not placeholder success. The supervisor is an internal thread excluded from workerCount. Dedicated dependencies remain queued without occupying a dedicated task thread.
- Scheduler idle waits now use a portable condition variable under the queue lock. Enqueue, terminal publication, cancellation and shutdown broadcast changes; user-facing waits still use the previous polling path and occupy an OS worker.
- Scope ownership is the logical context that entered the scope. Other contexts cannot submit directly to it; they can open nested scopes. Lexical parent scopes and parent-task cancellation are propagated, including controller-owned nested scopes. First reported failure uses a separate presence flag, so application error code zero is not mistaken for cancellation. Scope results are normalized before publication.
- Integration fixtures cover compute and dedicated dependency chains, one-worker dependency execution, dedicated limit rejection and subsequent admission, zero-code failure, cross-scope rejection, submission ownership and nested cancellation. A parallel synchronization fixture additionally completes 100 rendezvous transfers and reusable barrier rounds with 200 mutex-protected increments. Linux targeted task, synchronization (including the new parallel fixture), typed-worker, and atomic/handoff integration suites passed under GC and RC as applicable. The complete approved milestone is still open; the existing memory-policy epoch deferral and synchronous waiting paths are not replaced by this work.

### Production continuation integration (2026-11-27, uncommitted)

This entry supersedes the earlier implementation limitations, not the approved
specification.

- Normal project compilation now emits the typed CPS entry/dispatch bridge for
  reachable suspendable TaskBody implementations. Compute and I/O execution
  runs resumable Storage-owned frames, while non-suspending calls preserve
  the ordinary ABI. Blocking and dedicated task admission rejects bodies
  whose inferred effects include suspension. Interface targets are analyzed
  conservatively. Frame runtime code is embedded in generated source.
- Stable frame root slots and pending result slots use the selected policy's
  binding ABI; source lexical-exit and dead synthetic roots are cleared in the
  emitted frame. Frame storage itself remains allocated until return.
- Policy-neutral mutator registration and pause/resume coordinate collection
  when all contexts are quiescent. Explicit argument roots avoid retaining
  temporary protection for an entire blocking call. Invariant recursion and
  temporary depth are execution-local. A context-only custom policy remains
  valid for sequential use but managed concurrency additionally requires
  bindingEnter/Write/Leave. Collection attempts are cooperative and may be
  deferred by a non-cooperating native call or an unsafe expression region.
- Tasks requeue after worker handoff. Generation-based registrations avoid
  lost wakeups, and an independent monotonic timer supervisor handles
  deadlines. Synchronization, joins and nested scope draining use stackless
  waits on compute/I/O workers. A shared generation broadcasts notifications;
  the current queue/timer implementation scans rather than using indexed
  waiter sets or a deadline heap.
- TCP operations use immediate native transfers and readiness registrations.
  One reader and one writer are leased per connection; listener close and
  connection close mark closed, wake waiters and release the descriptor after
  leases finish. DNS/connect/listen jobs run in the configured blocking pool.
  Pending OS resolution/connect is not forcibly interrupted; cancellation
  consumes and closes its result. Linux runs passed, and Windows/macOS target
  semantic checks passed, not native execution.
- New integration fixtures exercise nested scopes and recursive suspension
  on one worker; one-worker rendezvous/barrier/mutex; single-worker mixed
  TCP/CPU and close; and two-worker allocation/copy churn with roots retained
  across suspension and collection before runtime shutdown under GC and RC.
- Benchmark driver: benchmarks/concurrency/run.py; checked release workload
  results, raw timing samples and frame size probes under GC and RC recorded
  in benchmarks/results/2026-11-27-concurrency-*-smoke.json. These measurements
  precede the lexical root-clearing change, include startup/shutdown and were
  collected with concurrent regression activity. No speedup or full
  performance acceptance claim follows.

### Remaining acceptance work

The integrated implementation is not a completed production acceptance.
The isolated SDK build with a fresh cache, LSP integration suite, standalone
CPS emitter tests, and six managed concurrency integration suites passed on
Linux. A separate GC fixture with 1,024 nested sleeping children on one compute
worker passed. Native concurrency substrate tests passed ASan/UBSan; managed
CPS execution has not been sanitizer-tested. Linux, Windows and macOS native
provider target semantic checks passed; only Linux execution was tested.
The full regression run was stopped after 90 of 362 selectors on an earlier
snapshot; 88 passed and two failed. Both reported failures (context-only
policy compatibility and unused SDK reachability) were fixed and their
regressions rerun successfully. Unused literal-initialized SDK state is not
an eager reachability root; user state and effectful initializers remain
eager. Worker bridge symbols are generated only when reachable.
Full final-snapshot regression, native Windows/macOS builds and execution,
broader wake/cancel/close and contention stress, managed sanitizer runs, and
controlled reproducible performance comparisons (including Storage baselines)
are still required. Improve the broadcast/scan
scheduler and per-socket readiness polling if scalability measurements justify
it. Long-lived String reclamation remains an explicitly separate feature.
The approved target remains unchanged.

### Allocator smoke comparison

On Linux with Nim 2.4.2 release builds, compared the same existing native Storage benchmark with only alloc0/dealloc versus allocShared0/deallocShared changed. Seven measured runs per variant/workload, one warm-up, randomized order, verified checksums; medians include process launch. Churn 20.320 -> 20.521 ms, scan 45.583 -> 46.004 ms, reuse 2.541 -> 2.603 ms. This is a limited, unpinned single-thread smoke measurement, not the full allocator benchmark or a scalability result. Full performance acceptance remains outstanding.

### Default-GC and continuation optimization campaign (2026-11-28)

User approved one integrated campaign: optimize the default non-moving GC,
freeze RC optimization, remove global policy locking from ordinary GC callbacks,
and retain compiler-owned CPS. Public concurrency APIs remain unchanged.

- Generic policy capabilities: parallelBindings, collectionRequested and
  bindingAddressEnter; capability checks preserve custom policy compatibility.
- GC: Storage-backed size classes and normally 64 KiB regions; local allocation
  leases, slot reuse, empty-region release, per-worker debt, epoch invalidation,
  reusable root chunks, direct-address roots, and iterative tracing. The shared
  publication lock is slow-path only; world mutex coordinates lifecycle and
  quiescent stop-the-world collection. Legacy RC uses serialized callbacks.
- CPS: ordinary non-suspending tasks bypass the continuation runner; task-local
  LIFO frame arena, stable addresses, inline root tokens and one task-level wait
  record. Address-root GC does not synchronize the entire frame at every step.
- Scheduler: policy-specific ready queues, waiting queue owned by supervisor,
  reusable queue nodes and policy-specific notifications. Global scheduler lock,
  waiting-queue scans and periodic socket readiness checks remain.
- Correctness: targeted suites passed (six concurrency integration suites under
  GC/RC, GC runtime/features including 10,000-node live graph, standalone CPS
  with 5,000-call arena and cancellation, memory-policy plugin, module loader
  after correcting stale SDK inventory expectations). A runner wait-pointer
  initialization regression was fixed during implementation and tests rerun.
- Initial paired performance comparison: benchmarks/results/2026-11-28-concurrency-gc-paired-initial.json.
  Same-source release builds, four pinned physical cores, five shuffled samples,
  checksums and peak RSS. Improved mixed suspendable CPU execution, but pure
  CPU, allocation-heavy and mixed TCP workloads regress. Not accepted as a
  performance-complete implementation.
- Full Green Tea/Immix, parallel/concurrent marking, compact liveness-only frames,
  fully partitioned scheduler, per-resource waiter indexing, selector batching,
  managed sanitizers, full regression and native Windows/macOS runs remain open.

#### Follow-up: bounded safepoint polling and measured acceptance

The initial parallel policy fast path still called the policy request handler
after every statement boundary. The optimized default path now uses a local
countdown (32 boundaries per request poll); pause/leave continue to service
requests directly. This trades bounded boundary-count polling latency for
less hot-loop overhead, not a wall-time pause guarantee.

Final paired measurements: benchmarks/results/2026-11-28-concurrency-gc-paired.json.
Linux, Nim 2.2.10, i5-1135G7, four physical cores, five same-source shuffled
samples after warmup. Median ms (old -> new): direct 8.17 -> 2.95, spawn
13.61 -> 12.46, yield 41.15 -> 30.01, sleep 31.54 -> 23.53, channel
11.31 -> 10.97, mixed CPU 1 worker 407.19 -> 321.08, mixed CPU 4 workers
483.76 -> 221.28, contention 1 worker 12.79 -> 8.04, contention 4 workers
19.73 -> 16.98, mixed TCP 38.77 -> 77.09. Non-suspending CPU 1/2/4 workers
42.39/22.71/17.68 -> 47.17/27.13/19.66 (native Nim 43.46/24.20/17.10).
Direct sequential kernel 466.32 -> 47.85. Allocation churn 1/2/4 workers
50.63/70.61/86.90 -> 111.74/112.21/124.04; 4-worker peak RSS
5744 -> 2492 KiB. Base CPS frame 184 -> 144 B, task runner 200 -> 256 B;
individual frame layouts vary and arena backing is additional.

Assessment: promising and close to native on isolated arithmetic; not
performance-accepted overall. Allocation churn and mixed TCP are blocking
regressions. Profile region metadata, collection cadence/quiescence and
root handling separately; measure scheduler wake and readiness latency before
claiming causal attribution. No numerical production threshold was approved.

After the bounded-polling change, concurrent memory, task/structured-scope and
synchronization suites were rebuilt and passed under GC and RC. The final
paired driver also verified all workload checksums, including mixed TCP.
Other targeted suites listed above passed before the polling-only change.
The preserved pre-campaign patch, untracked-source archive and CLI are in
`~/.local/state/eido/concurrency-baseline-20261128/` (outside the worktree).

## API direction decision (2026-11-29)

Retain the existing Java-style typed task/scope and dependency APIs for this campaign. The discussed `Vals`/`Value` facade, function-reference submission, `spawn`/`parallel` syntax and `.dependency()` argument adaptation are not approved implementation targets. No new language syntax or callable semantics are required for completion. Adapter classes remain necessary with current core Eido; incremental parallelization without handwritten adapters is a deferred ergonomic goal. General-purpose typed function references (Option A) and library-defined syntax/metaprogramming are recorded in `.project-decisions.md` for later investigation, after concurrency completion and commit approval. Existing correctness, performance, portability, and no-commit requirements remain unchanged.


## Minimal API approval and implementation (2026-11-29)

The later user approval supersedes the mandatory-scope API decision above.
Use the existing Eido core, with handwritten TaskBody adapters around unchanged
application methods/functions until the separately deferred callable and syntax
extension designs. No new concurrency keywords, function references or lambdas.

```eido
var opened = Runtimes.create(RuntimeOptions.defaults());
if opened.runtime exists {
    var runtime = opened.runtime;
    var a = Tasks<Int>.cpu(runtime, Calculate { input = 10; });
    var b = Tasks<Int>.io(runtime, FetchValue {});
    var first = a.join();
    var second = b.joinFor(1000);
    if (second.status == TaskStatus.timedOut()) {
        b.cancel();
        b.wait();
    }
    runtime.shutdown();
}
```

- Direct submission returns a Task<T>, never a nullable admission envelope.
  Rejected handles are terminal, id=0, cannot be cancelled, and return the
  precise admission status with absent payload and zero application error code.
  Successful admissions get unique positive IDs. For a completed task, join
  returns its actual execution result (including user failure/cancellation).
  A timeout or invalid self-join returns the wait status with absent payload,
  without cancelling the target. Result inspection remains nonblocking;
  pre-completion result reports failed(wouldBlock). wait/waitFor retain the
  old completion-only status behavior (zero means terminal, not success).
- An independent internal lifetime record per direct task reuses the existing
  admission/scheduling/rooting machinery without lexical scope registration.
  The runtime's outstanding-task count includes direct work; failures do not
  cancel other direct tasks or an enclosing explicit scope. Direct submissions
  from a task can outlive the submitter; join/cancel explicitly where needed.
  Existing Scopes/Maps/Combinations remain functional; structured dependency
  submission keeps its original scope-local constraints.
- Runtime shutdown returns busy while work or explicit scopes are active,
  remains idempotent after success, and rejects new submissions after closure.
  Program exit drains registered runtimes. Long-lived or blocked tasks must be
  explicitly terminated/cancelled cooperatively and joined by the application.
  Shared mutable state and raw Storage lifetimes require explicit coordination.
- New minimal API fixture: tests/integration/concurrency_tasks/minimalRuntime.eido,
  MinimalSleep.eido and MinimalNested.eido. Tested all four policies, independent
  failure, nested join on one CPU worker, timed wait, cancellation, admission
  limits, rejected handles, unsupported blocking suspension, busy/closed runtime.
- The six concurrency integration suites pass GC and RC on Linux; private worker
  and heap-observation fixtures require their dedicated Nim harnesses. Module
  loader tests passed. Full regression, platform execution and performance
  acceptance are still distinct requirements.

### Allocation and parked-queue optimization after minimal API

The 2026-11-29 paired run against the archived pre-optimization CLI
(`benchmarks/results/2026-11-29-concurrency-minimal-paired.json`) confirmed
unchanged workload checksums; old completion-only join spellings are translated
for the baseline. Median allocation times 39.62/56.99/84.33 -> 92.28/90.20/84.94
ms for 1/2/4 workers, mixed TCP 40.23 -> 75.30 ms. Pure CPU 1/2/4 workers
36.32/21.07/14.78 -> 42.71/25.15/15.18 ms.

A separate diagnostic build timed collector invocations: allocation1 spent
78,435 us inside 328 collections in one run; mixed TCP spent 2,478 us in eight
collections. Hardware perf counters were unavailable (perf_event_paranoid=4).
Diagnostic instrumentation is not part of the shipped runtime.

Raise the per-mutator minimum allocation-count budget from 64 to 256, retaining
the 4 MiB byte-debt trigger and live-count/worker scaling. Compact the GC
header by removing obsolete next, invariant-depth and payload-offset fields;
retain dynamic alignment, payload size, total size, mark, type and backlink.
Scan waiting queue entries in place; unlink only runnable entries, and check
socket readiness once at repark. No new compiler syntax or public native ABI.

Seven shuffled samples per variant, four physical cores, verified checksums:
`benchmarks/results/2026-11-29-concurrency-compact-scan-paired.json`.
Minimal API candidate -> budget + compact/scan, median ms:
allocation1 104.27 -> 61.08; allocation2 105.55 -> 55.21; allocation4 107.21
-> 65.16; mixed TCP 78.38 -> 77.34; spawn 12.26 -> 10.64; sleep 22.77 ->
22.36; pure1 46.78 -> 46.06; pure4 19.80 -> 18.98; channel 10.21 -> 8.75;
yield 28.26 -> 24.09. Allocation peak RSS KiB 2100/2288/2484 ->
1904/1956/2120. The independent budget-only experiment is retained at
`benchmarks/results/2026-11-29-concurrency-gc-budget-paired.json`.
These experiments do not isolate header compaction from the queue changes.
The final variant has not been directly paired again with the archived CLI.
The TCP regression and remaining single-worker allocation gap are open;
do not claim production performance acceptance.

**Policy update (2026-11-29):** the bundled reference-counting policy has been
removed. GC is the sole bundled automatic policy. Earlier RC test and benchmark
results above are historical; custom policy support remains available.


## Structured flow regions — implemented (2026-11-29)

Flow is the high-level, opt-in notation over the existing typed concurrency scheduler.
Unlike the optional library-defined task-body spawn expression, the compiler recognizes
flow regions directly and lowers their checked calls to ordinary HIR adapters. It does
not infer parallelism from unmarked calls, create an implicit runtime, or change public
function/interface signatures.

```eido
flow(runtime) {
    var user = io fetchUser(id);
    var orders = io fetchOrders(id);
    var report = cpu generateReport(user, orders);
    var document = cpu render(report);
    io save(document);
}
```

- A region opens a structured scope on the supplied execution runtime; a nested
  `flow { ... }` inherits the active lexical or executing task's runtime.
  No active runtime is an invalid-operation failure. Explicit regions can also use
  another runtime. The policies are contextual: `cpu`, `io`, `blocking`, and
  `dedicated` mark a local initializer or standalone function/method call, not an
  arbitrary expression. Existing functions with these names remain callable.
- A deferred local has its original source result type. Direct deferred arguments
  and receivers, including field projections and optional/interface conversions,
  form readiness edges. Heterogeneous predecessors are supported; repeated edges
  are deduplicated, and completed replacements do not create edges. Only earlier
  submissions in the same lexical scope or a same-owner ancestor can be
  prerequisites. The scheduler snapshots the readiness set and schedules only
  after predecessors complete, rather than occupying workers waiting for them.
- Ordinary statements and argument evaluation remain sequential. A concrete use
  of a deferred value demands its result; a CPS-capable CPU/I/O task can suspend
  until ready. Compound expressions and nested ordinary calls inside submission
  arguments are evaluated by the submitting continuation, not automatically
  extracted into a new task. Plain reassignment of a deferred local replaces
  the local handle with an already-completed value; previously submitted consumers
  keep their captured handles.
- Receivers/arguments use ordinary checked conversions and capture values at
  submission, except deferred dependencies. Functions, function references,
  static/instance/interface dispatch and instantiated generic classes retain their
  ordinary typing and ownership. Shared mutable objects still require explicit
  coordination; raw Storage cannot cross a flow capture/result boundary.
  An optional successful value is boxed separately from task failure, including
  a successful absent value. Standalone void calls participate in scope draining.
- Normal exit, return, and loop control leaving the region drain all applicable
  scopes. Return values are evaluated before draining. A failing child cancels
  its scope; faults/cancellation propagate through nested structured regions.
  The original failure code is preserved when sibling cancellation follows a
  failure. Internal faults are translated to TaskResult at existing task
  boundaries; unhandled root faults print a diagnostic, shut down runtimes,
  and exit nonzero. This is private runtime fault propagation, not user-visible
  catch syntax or a general mechanism for recovering arbitrary native defects.
- Existing CPU/I/O CPS suspension is reused. Blocking/dedicated tasks must not
  invoke suspendable code, as in the lower-level API. The default scope child
  limit and runtime admission limits still apply. The lower-level Tasks/Scopes,
  synchronization primitives, channels and optional syntax providers remain.
- Independent submissions bypass dependency-list creation. The general dependency
  path uses an immutable prerequisite snapshot. The compiler specializes only
  result types discovered in the checked source and generates typed adapter
  classes before CPS, memory and backend analysis. Flow-specific editor
  navigation/source-level deferred-local presentation is not yet verified.

### Verification

Run `EIDO_TEST_FILTER="Concurrency flow" nimble test` for the end-to-end
fixtures. The integration suite checks nested inheritance with one CPU worker,
heterogeneous dependencies (including optional absence), method/interface
dispatch, function references, generic receivers, mutable locals, loop exits,
void work, all four execution policies, task-boundary fault propagation and
nonzero root-failure exit.

The reproducible timer benchmark is
`python3 benchmarks/concurrency/flow.py --cli /path/to/release/eido --output report.json`.
On Linux, seven alternating measured runs (one warmup) returned identical
result 24. Median sequential 206.9 ms; flow 107.2 ms; 1.93x elapsed-time
speedup with one I/O worker and two CPU workers. The test overlaps two
100 ms waits and includes runtime startup/shutdown; it does not establish
CPU throughput or general scheduler overhead. Raw samples are in
`benchmarks/results/2026-11-29-flow-timers.json`.
Native Windows/macOS execution of the new flow path remains unverified.

## Syntax-free lexical scope/dependency operations (migration foundation)

FlowScopes, FlowOps<T>, TaskDependencies and TaskDependencySets are exposed
through the SDK for the planned Eido syntax provider. The explicit test
tests/integration/flow_explicit uses these APIs without any custom syntax.
TaskDependencySets.create returns an opaque caller-serialized builder;
add validates positive IDs, addIfPending accepts completed token zero,
and an immutable cursor exposes IDs, not scheduler records. Submission
validates visibility and snapshots completion records. Pair scope open with
requireFinish; demand waits normally; readyValue is only for a dependency
already proven ready by the task admission mechanism. These are expert
lexical primitives, not automatic cleanup for arbitrary misuses. The existing
hardcoded flow compiler path remains pending full migration.

## Optional safety inspection

`eido check module.yaml --concurrency-safety` reports potential effects conflicts between unordered structured-flow submissions. See [advisory structured-flow safety](concurrency-safety.md) for the guarantees and limitations. Warnings do not change scheduling or establish race freedom.
