# Unified I/O — final proposed implementation scope

Date: 2026-12-01. Status: implemented with Linux validation and explicit remaining limits. One milestone, internal
implementation sequence below. Supersedes alternative proposal choices in
unified-io-design.md; its research, source audit and limitations remain relevant.
This is the original approved scope; actual APIs and limits are in unified-io.md. No commit without approval.

## Goals and non-goals

Portable, replaceable byte I/O and scoped resource management for the next
serialization and HTTP/TLS milestones. Ordinary direct ABI outside suspendable
tasks; existing flow/CPS and execution policies remain. Storage remains the
memory substrate, GC the default memory policy. No new public language syntax,
new async runtime, automatic arbitrary parallelism, ownership type-system rewrite,
or concurrency performance optimization. Prefer Eido orchestration and Nim/C
primitives with isolated platform differences. Linux native acceptance; Windows
and macOS portability probes/CI where available, not implied native verification.

## 1. Public I/O contract

stdlib/io (depending on resources/storage) owns non-generic Reader, Writer, Seekable, RandomReader, RandomWriter,
Flushable interfaces and IoStatus, IoResult (status, bytesTransferred),
PositionResult and CopyResult (status, bytesRead, bytesWritten). Export and allow
external implementation where justified; keep providers hidden. Separate
capabilities, not one mega-interface. File handles expose borrowed reader/writer
views preserving handle identity; no cross-family interface extension or multiple
inheritance language changes. Network depends on io and exposes compatibility
adapters preserving original TCP signatures, NetworkStatus codes, existing nominal
TransferResult, close semantics and complete-transfer leases. Existing direct TCP
data transfers stay intact. Memory streams adapt Storage, not replace direct
indexed access.

Reader.read(Storage<Byte>) and Writer.write(Storage<Byte>) return IoResult:
status plus progress even on partial terminal error; counts in [0, capacity].
Empty buffers succeed with zero progress on a usable resource; nonempty read
reports EOF when observed (possibly with final bytes); zero-progress successful
nonempty write is invalid/no-progress. Exact transfer succeeds only when requested
count reached and no non-EOF error; early EOF reports EOF with progress. Zero count
success on a nonempty read is rejected as provider protocol error, not busy-spin.
No error codes are raw errno. Align shared status codes with current network
meanings; add named filesystem statuses without collisions. Ordinary I/O errors
remain values, not implicit TaskStatus failure. Old TCP zero-length and EOF behavior
unchanged. No hidden mandatory retry after partial errors.

Streams.readExactly/writeAll/copy/readToEnd bounded, caller-owned contiguous
scratch slices; copy reports bytes read and written separately and preserves
unwritten scratch bytes on sink failure (document retry position). Bounded transfer
limits, invalid lengths, short reads/writes, EOF, no-progress and overflow tested
using mock providers. Do not silently use generic per-call loops where an existing
TCP complete transfer needs a single direction lease. Generic multi-call operations
require exclusive use of the cursor by caller; provider complete operations can
lease throughout. No universal deadlines in v1; existing TCP deadlines unchanged.

## 2. Common resource management (required before async ownership)

stdlib/resources (depends on storage only) owns Resource and ResourceGroup,
ResourceBody<T>, Resources<T>.run(body) (names proposed; io re-exports Resource
as appropriate). Resource.close() returns a portable status and is idempotent; common status codes live at the resource dependency boundary to avoid a module cycle.
A group registers owner resources, closes in reverse registration order, prohibits
new acquisitions on close, prevents new leases and waits/drains existing ones
before disposal. Close errors are reported separately/aggregated in scoped result,
not allowed to mask the original failure. Resource handles are opaque interface
identities; close invalidates all aliases, not just one copy. Group owner controls
close; internal leases are not held across arbitrary user callbacks. No automatic
GC finalizers for native resources or raw Storage.

Choose explicit library-scoped cleanup (like Scopes.run), not new syntax or
mandatory resource context propagation to every read/write. Acquisition accepts a
group; sequential explicit open/close group mode remains possible, but structured
Resources.run is recommended. Resources may be shared with nested flows by their
handle; group must enclose their tasks. Register resource under group before
publishing successful open/buffer result; if cancelled before publication, dispose
unclaimed result exactly once. No ownership-bearing result from a closed group:
escaped handles become closed; explicit ownership transfer between live groups
is not part of v1. Independent tasks attempting to acquire after closure get
closed, not invalid pointer. Group close drains leases even if escaped handles
exist; it need not wait for unrelated independent tasks with no lease. Handle
close/lease synchronization and group admission must not deadlock.

Implement structured cleanup for normal return, early return, cooperative
cancellation and existing private flow faults. Existing flow abort drains its
owned scopes before raising; cleanup must be ordered after relevant child drain,
must support CPS suspension when waiting for outstanding leases, and run exactly
once. A plain source callback alone cannot guarantee cleanup after private fault;
introduce narrow trusted cleanup integration with the existing CPS/direct task
boundary, not a general exception mechanism. Prove with failure fixtures before
adding resource-bearing async factories. Arbitrary native crashes, process kill,
fatal defects are not guaranteed cleanup; document limits. If safe cleanup cannot
be integrated with current unwinding, stop and report rather than weakening
ownership or silently leaking.

Storage remains explicitly caller-owned; its descriptor-local live bit is not
shared ownership. Add fixed-capacity Storage-backed opaque ByteBuffer with length,
capacity, bounded indexed access and checked release through resource group;
no public raw owning descriptor or realloc during lease. Read destination needs
exclusive write lease, write source immutable/shared read lease as appropriate;
close/release disallows new leases and defers backing free until completion.
Provide trusted library transfer helpers to lease a ByteBuffer and pass borrowed
Storage to Reader/Writer; custom providers must not retain or release that view.
Raw Storage overloads remain expert caller-guaranteed lifetime and non-aliasing
APIs; no claim of static memory safety for arbitrary raw aliases. Continue rejecting
raw Storage capture/return across flow task boundaries. Owned buffers/handles can
cross flow as group-owned opaque interfaces, not deep copies. Memory stream
constructed over a group-owned buffer retains safe lease semantics per operation;
borrowed raw memory adapter explicitly caller-managed. Test aliases, release during
in-flight transfer, cancellation before/after native completion, dropped result,
cleanup order and concurrent use.

## 3. Synchronous filesystem and memory providers

stdlib/filesystem depends on io, resources, storage. Files.open(path, options,
group) -> FileOpenResult with status and optional opaque FileHandle; validate
access read/write/read-write, open-existing/create-new/open-or-create/
truncate-existing/create-or-truncate, append separate. No silent destructive
default; exclusive creation atomic. Regular file scope only, reject unsupported
special files and directories without relying solely on a pre-open check.
No inherited descriptors. FileHandle exposes reader()/writer(), position/seek,
size/truncate, syncData/syncAll, checked close; access-specific errors explicit.
Shared cursor operations serialized/reject busy; positional capability implemented
only when actual native semantics are correct, including append restrictions.
Read-only and write-only operations reject wrong mode. Preserve partial progress
even on errors, close descriptor exactly once even when close returns error.
Provide separate flush (userspace buffer) and sync (durability). No crash-atomic
transaction guarantee.

Paths: join, parent, filename, extension, absolute, isAbsolute, normalizeLexical,
canonicalize; String convenience, no implicit lexical sandbox. Reject NUL, handle
native Unicode and platform separators; non-UTF8 POSIX names report unsupported
rather than corrupt. Files: stat/lstat, existence as convenience not race-safe
authorization, copy, delete, move, atomic replace same filesystem (no silent
copy/delete); explicit cross-device error or unsupported. Directories: create
single/parents, list bounded iterator/visitor or paged result, empty remove,
explicit recursive remove with symlink policy; safe exclusive temp creation.
Portable kind/size/time and permissions with unsupported when not equivalent.
Avoid symlink-following surprises, document no handle-relative sandbox guarantee.
Validate large file offsets, empty files, partial transfers, missing paths, permission,
file growth, append, exclusive create races, checked flush/close.

Native capability probe first. Installed Nim syncio may lose partial count on
throwing errors and unchecked flush/close; use checked Nim POSIX/winlean/C ABI
bindings as necessary, not a second runtime or hand-coded OS stack. Probe Unicode,
exclusive creation, 64-bit seek, native status/progress, regular file acquisition,
sync and atomic replace. Use portable standard functions only if semantics match;
platform-specific primitives stay behind one minimal hidden bridge. Do not claim
all Nim targets support hosted files or sockets.

## 4. Async integration, no new syntax

Replace private socket-job-specific transport with a bounded NativeIoJob protocol
(job kind, primitive inputs, leased buffer address, status/count/optional handle,
completion and disposal discriminator). Existing SocketJob/connect/listen use
same internal transport without public change. Regular file open/read/write/seek/
metadata/directory/close operations can block; send them through existing blocking
pool for CPU/I/O task callers, suspend their continuation; publish completion once
under scheduler synchronization and consume exactly once. No managed reference
crosses the native job boundary without proper root/lifetime; copy path/native
metadata. OS calls outside scheduler lock. No public child task per primitive;
bounded by admitted parent and pool/queue limits; no unbounded pending queue.
If no blocking workers, return unsupported rather than block CPU/I/O worker.
Cancel before start prevents operation; after start drain native completion or
use real platform cancellation if available, keep leases until completion,
preserve actual progress and report cancellation separately. Cannot roll back
write side effects or guarantee hard timeout of blocking syscall.
TCP readiness remains; memory direct; sequential native path needs no runtime.
Existing blocking/dedicated bodies cannot invoke suspendable file methods;
direct synchronous expert capability may be added later if justified, not a
silent relaxation. Extend existing trusted native primitive classification,
CPS dispatch and embedded native hashes/cache; no generic compiler I/O semantics.
Native provider substitution via interfaces/factories and mock resources, not
global mutable process-wide backend or an explicit Io context on every function.

## 5. Buffered and high-level APIs

BufferedReader/BufferedWriter over arbitrary Reader/Writer, bounded fixed buffer,
caller configurable capacity; partial progress, backpressure by synchronous
demand and bounded submission, explicit flush and close, ownership of underlying
resource explicit (borrow default, owning only explicit). No speculative prefetch,
implicit unbounded buffering or one public task per byte. Provide memory stream
and TCP adapters, same stream helpers used in all three paths.
Files.readBytes/readText/writeBytes/writeText convenience: explicit maximum input
size, UTF-8 validation, no hidden newline/NUL conversion; file-owned resource
closed on success/error/cancel. readBytes returns group-owned ByteBuffer, not raw
Storage; text returns String in typed result and errors remain values. Explicit
write creation/truncation/append policy, no silent overwrite. Bounded streaming
for large files and directories. Current String backing program lifetime remains
known limitation; no GC/String redesign under this milestone. Do not claim
production readiness for unbounded long-running text workloads.

## 6. Implementation sequence (one approved campaign)

A. Probe native semantics and select portable primitives; implement contracts,
   statuses, mocks and generic transfer algorithms with tests.
B. Implement resource groups, checked handle leases, ByteBuffer and structured
   cleanup fault tests; required gate before concurrent ownership.
C. Implement direct filesystem, path/directory and memory providers, platform
   checks; preserve old TCP.
D. Generalize native completion bridge, async file operations, scoped resource
   cleanup integration and regress socket jobs, one-worker nested flow, cancellation.
E. Implement buffering and TCP adapters, bounded helpers, stream composition.
F. Add documentation, exact export/SDK inventory, full regression, targeted
   concurrency/lifetime stress, portable smoke, representative file/mixed I/O
   benchmarks. No commit without explicit approval.

Acceptance: entire full regression must pass after implementation (actual
selector count), no correctness gate waived; existing TCP/task/memory/flow
behaviors preserved. Native Linux test includes binary roundtrip, >2GiB sparse
seek if supported, create races, partial EOF/error via fake provider, group failure
and cancelled acquisition cleanup, one I/O worker with mixed file/socket/CPU
work, zero blocking workers, concurrent close/release and dropped task result.
Stress repeated resource create/close and error paths with descriptor/backing
counts; monitor memory and pending work; do not require speedup on one disk.
Native Windows/macOS when available, cross-target compile/type checks separated
from real native execution; unavailable capabilities documented, not claimed.
Run EIDO_TEST_JOBS=5 nimble test at final gate. No unrelated optimization.

## 7. Research backlog

Record declarative I/O (data requirements, reorderability, deadline/batch hints),
operation-level batches, adaptive prefetch, io_uring/IOCP specialized providers,
static reachability/linear resource types, formal runtime liveness verification,
mmap/vectored/zero-copy, devices/pipes/file watching, specialized storage/hardware
providers. Keep operation/provider boundary open to these, but do not build
speculative APIs for them now. No evidence that research requires changing flow.

## Approval decisions

The proposed final decisions are progress+status for new primitive operations,
legacy TCP adapters, small capability contracts, scoped explicit resource groups,
fixed owned leased buffers, one scheduler and generic private job transport,
bounded synchronous/asynchronous convenience functions and no new syntax.
These are design choices for user approval, not already agreed implementation.
If native probes reveal material mismatches, record the limitation and select
a safe equivalent or report the blocker; do not silently change contract.

## Implementation record — 2026-12-01

Implemented contracts, complete transfer algorithms, resource groups and CPS
fault cleanup, owned leased buffers, buffered and memory streams, regular-file
and directory providers, path/metadata/temp operations, positional transfers,
bounded binary/UTF-8 conveniences and legacy TCP adapters. Shared private
NativeIoJob transport uses existing blocking workers and continuation completion.
Actual API differences: copyTo/isPresent avoid reserved words; group close
returns busy and may be retried, structured Resources.run drains; copyTo
requires exclusive destination creation, move is explicitly non-atomic;
Windows canonicalization returns unsupported. Buffered cursors require caller
serialization. ResourceScope bridge is child-module exported for internal SDK
dependency use, not umbrella exported. No new syntax or optimization.

Linux aggregate run executed 377 selectors (354 compiler/feature, 23
integration): 375 passed initially. Two failures (stale SDK manifest assertions
and standalone SDK docs dependency visibility) were corrected and the affected
manifest suite and documentation test passed targeted reruns. New unified I/O
integration passed, all existing concurrency suites passed, direct SDK docs
generation passed. No second clean full aggregate run after those corrections.
Linux/Windows/macOS native bridge type checks passed; no native Windows/macOS
execution. Native smoke matrix now includes both I/O fixtures. Linux
descriptor-count stress passed 100 cycles, including ignored concurrent file
open results; not a full memory-leak or arbitrary-race proof. Cancellation
before native start, live-buffer close/retry, nested flow fault cleanup and
sparse positional writes past 2 GiB validated. Cancellation during an actual
running syscall, combined file/TCP/CPU integration workload, and native
non-Linux resource semantics have not been independently stress-validated.
Cached-file benchmark 10/10 measured checksum-valid; median sequential
71.53ms, flow 155.82ms under competing regression load. Optimization remains
deferred. No commit.
