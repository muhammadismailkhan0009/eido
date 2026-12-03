# Unified I/O architecture — research and design proposal

Date: 2026-12-01. Status: research complete; API/implementation proposal not yet approved.
The existing Storage, TCP, flow syntax, default GC and Nim/C portability target remain.
This is a proposal, not a claim that the listed APIs already exist.

## Decision and external evidence

Unify public byte transfer contracts and resource lifetime rules, not every native operation.
Keep one scheduler and one source-level callable ABI. Use direct synchronous execution for
ordinary callers and inferred suspension in CPU/I/O tasks, with readiness or completion
selected by the provider. No second async runtime, public Future type, mandatory async/await,
or OS-specific public API.

- Go io: https://pkg.go.dev/io — small orthogonal Reader, Writer, ReaderAt, WriterAt,
  Seeker contracts; explicit handling of partial bytes and EOF.
- Rust std::io: https://doc.rust-lang.org/std/io/ — minimal Read/Write traits,
  buffering and Seek; distinguish partial from exact transfers.
- Tokio fs: https://docs.rs/tokio/latest/tokio/fs/index.html — ordinary files use blocking
  pool internally; special files require different handling. Cancellation limitations:
  https://docs.rs/tokio/latest/tokio/task/fn.spawn_blocking.html.
- libuv: https://docs.libuv.org/en/v1.x/design.html and
  https://docs.libuv.org/en/v1.x/fs.html — evented network versus completion from
  filesystem workers. Adopt architecture, not an external libuv dependency.
- POSIX poll: https://man7.org/linux/man-pages/man3/poll.3p.html — regular files
  report readiness even though disk transfer may block.
- Java FileChannel: https://docs.oracle.com/en/java/javase/26/docs/api/java.base/java/nio/channels/FileChannel.html
  — distinguish shared cursor, positional access and durability.
- Nim standard library: https://nim-lang.org/docs/syncio.html,
  https://nim-lang.org/docs/paths.html, https://nim-lang.org/docs/files.html,
  https://nim-lang.org/docs/dirs.html, https://nim-lang.org/docs/tempfiles.html,
  https://nim-lang.org/docs/asyncfile.html.
- Win32: https://learn.microsoft.com/en-us/windows/win32/fileio/synchronous-and-asynchronous-i-o
  and https://learn.microsoft.com/en-us/windows/win32/fileio/canceling-pending-i-o-operations
  — overlapped operations/cancellation have operation-specific lifetimes.
  https://learn.microsoft.com/en-us/windows/win32/fileio/naming-a-file
  — Unicode and platform path semantics.
- io_uring example: https://docs.rs/tokio-uring/latest/tokio_uring/
  — explicit buffer lifetime until completion. Native completion backend is a
  possible future provider, not a requirement for first portable release.

## Current Eido implementation and constraints

- stdlib/io contains only Console. stdlib/network depends on storage. TcpConnection
  provides read/write (Int count or negative status), readExactly/writeAll
  (network.TransferResult), endpoints, write shutdown and close. OsTcpConnection
  has one-reader/one-writer leases, direct raw buffer transfers, scheduler waits,
  and delayed descriptor destruction on close. It retains a lease for the complete
  operation, not just each partial transfer. Keep this property when consolidating loops.
- NetworkStatus values are already observable; do not silently change numbers.
  Network TransferResult is a nominal type, so moving it breaks explicit imports.
- Interfaces are nominal; one non-generic parent extension, no multiple extension;
  external implements is explicitly owner-authorized and cross-family extends is
  closed. A class can implement several interfaces, but an opaque TcpConnection
  cannot be arbitrarily cast to Reader. Use typed adapter factories and keep original
  signatures, or migrate explicitly if approved. Avoid changing language inheritance
  for convenience.
- Storage<Byte> is a value descriptor over explicit backing. Current descriptor-local
  live flag is NOT a shared lifetime lease across copied descriptors or slices.
  GC tracing a wrapper alone does not prevent explicit release of its backing.
  Direct raw Storage flow capture/results are rejected. No hidden finalizer currently
  closes an OS handle or frees user-owned raw backing.
- String is immutable UTF-8 bytes but current backing survives until program shutdown.
  Avoid unlimited readAll/text conversion or directory-list materialization; track the
  existing string lifetime limitation before long-running text-heavy servers.
- Existing native job path is socket-specific: SocketJob for connect/listen,
  CpsWait.nativeJob, eidoSocketJobCreate/Done/Reject/Consume and TaskCell dispatch
  to blocking pool. Reuse its ownership and scheduling protocol; generalize only
  the private job transport, not public task or flow semantics.
- Installed Nim 2.4.2 source inspection: syncio.readBuffer/writeBuffer use fread/fwrite
  and can throw after partial progress; default close/flush discard libc error returns.
  open uses Windows wide-character fopen and binary modes, but bool error path and
  modes do not represent every requested file opening contract. Nim asyncfile uses
  asyncdispatch and POSIX O_NONBLOCK/read callbacks; this does not guarantee disk
  nonblocking. osfiles.moveFile falls back to copy/delete across devices. Do not
  present these functions as sufficient for exact progress, exclusive creation,
  checked close/flush or atomic rename. Prefer existing Nim standard bindings
  and minimal platform shims (Nim POSIX/winlean or portable C ABI where suitable);
  Eido owns policy and orchestration. No hand-coded OS implementation in Eido.

## Proposed module layering

Keep a single acyclic public dependency direction. Example module layout (names
provisional):
- storage: existing typed allocation/views and native raw capability.
- io: capability interfaces, statuses, common transfer algorithms, buffer ownership,
  memory/console adapters, buffering. Depends on storage.
- filesystem: paths, directories, files and native providers. Depends on io/storage.
- network: existing TCP and stream adapters; depends on io/storage.
- concurrency: scheduler/CPS/private job transport; public contracts remain independent
  of filesystem/network. Both providers use internal completion transport via
  backend integration. Avoid dependency cycle; do not import provider types into
  portable scheduler's public API.
- HTTP/TLS/serialization consume io contracts, not concrete TCP/file descriptors.

Because internal directory adoptions and explicit exports govern visibility, add only
public contracts and factories to SDK surfaces; native bridges and handle types
remain hidden. Update embedded manifest inventory, export closure and documentation tests.

## Core byte contract (proposed)

Use existing count semantics for minimal transfer: positive count of contiguous bytes
(up to buffer extent), zero for EOF on nonempty reads, negative portable status when
no bytes transferred. Empty read/write succeeds without I/O in new interface; preserve
legacy TCP empty-read invalidBuffer through compatibility wrapper. A primitive MUST
not discard a positive prefix when an error follows; either return count then report
pending error on next attempt, or choose a shared progress+status result if the provider
cannot guarantee that contract. Decide this at native prototype gate, not by guessing
from stdio exceptions. Complete operations always return status and bytesTransferred.
New status namespace IoStatus with common codes aligned to NetworkStatus; protocol and
filesystem-specific errors separate/reserved, no raw errno public dependence. TaskStatus
remains independent. No automatic task failure merely because a function returns an
unsuccessful I/O result.

Proposed signatures (illustrative, not compiled):

    interface Reader {
        function read(Storage<Byte> buffer) returns Int;
    }
    interface Writer {
        function write(Storage<Byte> buffer) returns Int;
    }
    interface Seekable {
        function seek(Int offset, Int origin) returns PositionResult;
        function position() returns PositionResult;
    }
    interface RandomReader {
        function readAt(Int offset, Storage<Byte> buffer) returns Int;
    }
    interface RandomWriter {
        function writeAt(Int offset, Storage<Byte> buffer) returns Int;
    }

Reader/Writer are borrowed capabilities; no unconditional seek, size or close in them.
Buffered writer needs explicit flush; owning handle exposes checked close. Add flush
capability separately or on a buffered writer owning API; do not imply durability.
Common Streams.readExactly, Streams.writeAll, Streams.copy and bounded readToEnd
operate over caller-owned contiguous slices and return progress; exact read detects
premature EOF and complete write detects zero progress. Copy accepts reusable caller
scratch, positive capacity and an optional byte limit; reject providers returning
impossible lengths. Record source bytes consumed separately from destination bytes
committed on partial sink failure, or expose the unwritten scratch prefix so retry
does not skip data. An optional overall deadline can only be guaranteed to the extent
the underlying provider supports remaining-time waits; never claim an interrupted
regular-file syscall can be forcibly stopped by this deadline. Keep existing TCP complete-transfer lease
semantics; generic helper cannot guarantee atomic multi-call lease without a provider
session. Document that caller owns exclusive cursor during generic multi-call transfer.
Optional provider-specific complete operation may acquire a single lease.

FileHandle opaque interface has reader()/writer() views preserving underlying identity
(or provider factory adapters), seek/position, size, truncate, syncData/syncAll, close.
Avoid optional capability methods pretending to work on every stream; use distinct
factory/handle types or return unsupported where the capability genuinely depends on
provider. Do not require multiple inheritance to combine reader/writer. Buffering and
memory adapters implement the same Reader/Writer. Use caller-controlled scratch size
(e.g. 16–64 KiB starting point) with bounded memory. No extra intermediate Nim byte array
for each native transfer. Zero user-space copies on direct Storage path is not a
claim of zero kernel copies.

## Resource ownership and cancellation

Start with explicit close/release consistent with existing Eido. An owned high-level
ByteBuffer abstraction (Storage-backed, not raw Storage itself) is needed for returning
binary data across flows. It must preserve resource identity via interface handles,
define exclusive writable lease, prevent concurrent release/reallocation while leased,
and not expose an unrestricted raw slice that circumvents ownership. Borrowed low-level
Storage APIs remain available with a documented caller guarantee: backing remains live,
read destination exclusively writable, write source immutable until operation completes.
Never pass managed Eido references unrooted into native worker. Native job stores copied
path/primitive metadata and leased backing/address only; caller continuation roots and
leases retain resources. No silent auto-close by GC.

Resource lifecycle: open -> closing -> closed; close prevents new leases, waits for
in-flight completion or returns busy according to explicit policy, then closes once.
If close returns an error, never retry a potentially recycled descriptor. File cursor
operations serialize or reject overlapping requests; positional calls can support
parallel disjoint offsets when provider supports this without cursor corruption.
Append semantics distinct from positional write. Cancel before starting => no I/O;
cancel while native job in-flight => request cancellation if available, otherwise drain
and report actual partial progress/status. Never return buffer to caller while OS/job
can write it. Cancellation/timeout does not roll back side effects. Do not promise
hard deadline of arbitrary native blocking operations. Started operation must be
consumed exactly once even when task cancels; cancelled successful open must dispose
unclaimed native handle. No workers configured => explicit unsupported, no hidden
fallback blocking CPU worker. Limit pending jobs by parent admission and bounded pool;
do not count each primitive as new public task. Avoid blocking-worker recursive
submission/deadlocks.

Flow failure can bypass explicit close/release in source code; existing flow cleanup
drains tasks but is not a general resource cleanup mechanism. Before exposing owning
convenience helpers, design verified scoped cleanup (e.g. internal cleanup stack for
private flow faults, or narrowly scoped SDK helper that guarantees cleanup on all
supported exits). Avoid introducing general exception/defer syntax without approval.
Single-shot helper can ensure cleanup in its own provider/operation; returning an open
resource from a deferred task that is never demanded needs explicit ownership transfer
or structured cleanup. Test close-on-failure/cancellation and root cleanup. Separate
expected error status from compiler/runtime fault.

## Filesystem capability proposal

Paths (String convenience, optionally validated Path value): join, parent, filename,
extension, isAbsolute, normalizeLexical, absolute, canonicalize (filesystem lookup
distinct from lexical normalization). Reject embedded NUL at boundary; preserve Unicode,
native separators, drive-relative/UNC semantics, avoid silently following symlinks or
case folding. POSIX arbitrary non-UTF8 names need explicit policy (reject or future
native byte-path type); don't silently corrupt names. Lexical normalization not a
sandbox/security boundary; relative path resolution against explicit root when needed.

Files: open(path, options) -> FileOpenResult with status and optional opaque handle;
explicit access read/write/read-write and creation open-existing/create-new/
open-or-create/truncate-existing/create-or-truncate, append distinct. Exclusive creation
atomic in provider; never check existence then create. Default to non-destructive open
and no inherited handles. Validate contradictory options and regular-file-only scope,
handle directory/symlink/non-regular cases explicitly. Portable metadata (kind, size,
modification time with documented units, permission capabilities); avoid promising POSIX
permissions exactly on Windows. Directory create single/parents explicit, remove empty
versus recursive separately, listing bounded iterator/visitor (no huge mandatory array),
stat/lstat distinction, copy and move vs same-filesystem atomic replace. No silent
copy/delete fallback in atomic operation; explicit unsupported/cross-device failure.
Temporary file/dir creation must be exclusive, not merely generate a random name.
Durability: flush user buffers, syncData/syncAll separate, atomic replace not synonymous
with crash durability; if promising durable replacement need parent directory sync where
supported. Initial no promise of transactional file system operations.
For common application needs add bounded readBytes/readText/writeBytes/writeText
with typed result/limits, explicit UTF-8 encoding and invalid text status. Text reads
do not assume NUL termination or line-ending conversion. Limit file growth/race during
read and integer overflow; handle empty files and >2GB offsets with 64-bit counts.
Deferred advanced capabilities: mmap, zero-copy sendfile, vectored/direct I/O, file
watching, async directory notification, io_uring, IOCP-specific tuned backend, pipes,
device files, socket UDP, remote filesystem, arbitrary VFS, file locks. Revisit only
on real demand. POSIX special files may block indefinitely at open; restrict portable
regular-file open safely in provider (open/fstat with suitable flags, not just
precheck); no claim of strict TOCTOU/sandbox security without dedicated handle-relative
APIs.

## Runtime integration

Sequential outside tasks: existing native direct ABI executes one blocking call and
reports result; do not force scheduler initialization. CPU/I/O task: file primitive
lowers to suspendable completion job, queued on existing blocking pool; worker runs
OS call outside scheduler lock; publishes completion and resumes CPS exactly once.
TCP: existing immediate nonblocking attempt, readiness wait, retry; no redundant
blocking pool for data transfers. Memory: direct operation, no suspension needed.
Blocking/dedicated policy retains existing rule against calling suspendable bodies;
ordinary direct file path runs from non-task callers; explicitly marked io is the
recommended concurrent path. If users need blocking/dedicated calls to file APIs,
design a separate checked direct capability or a proven runtime-aware lowering,
rather than change existing rejection implicitly. A direct unmarked call from a
suspendable caller can suspend due to transitive inference, without extra syntax.

Generalize socket-job transport into private NativeIoJob dispatch (tag/operation,
fixed primitive fields, buffer lease, completion status/bytes, optional acquired
handle, cleanup discriminator). Keep provider-specific code outside generic CPS
scheduler; backend suspension classification recognizes a bounded trusted bridge
not arbitrary native functions. No production changes until approval. Validate
ABI trust, native-support embedding/hash/cache, library reachability, custom
memory policy behavior, threading and native platform error mapping.

Illustrative usage:

    flow(runtime) {
        var config = io Files.readText("config.json", 1048576);
        var input = io Files.readText("input.csv", 16777216);
        var result = cpu buildReport(config, input);
        var saved = io Files.writeText("report.txt", result);
        return saved;
    }

buildReport must check the typed read results; ordinary file failure is not
automatically a scheduler fault. File write helper must expose status/progress.
For large files use streaming copy/parser and reusable buffer instead of readText.

## Recommended implementation scope and acceptance

1. Native capability probe: validate byte progress/errors, Unicode paths, binary modes,
   regular-file acquisition, exclusive create, 64-bit seek, flush/sync/close status
   with installed Nim/C primitives on Linux, cross-target type-check Windows/macOS.
2. Shared io contracts/status and transfer algorithms; memory provider, TCP
   adapters preserve exact existing signatures and legacy semantics; fake short read,
   short write, EOF, zero progress, error and limit tests. Establish buffer ownership
   and cleanup design before async resource-bearing results.
3. Regular files, path and directory APIs with portable provider, checked status,
   explicit create semantics, leases, bounded streaming, permissions and safe
   temp creation. Test independently in ordinary synchronous functions.
4. Generic completion job bridge using existing worker pool and CPS; integrate files
   and directory metadata operations without creating another runtime; preserve TCP
   readiness and socket acquisition behavior. Test one I/O worker with independent
   real file operations and progress of TCP/CPU tasks; zero blocking workers,
   cancellation before/during operation, close races, fail/open cleanup, nested flows
   and suspension through interfaces. Test no raw buffer lifetime escape.
5. High-level bounded helpers/buffering, text integration with stated String lifetime
   boundary. Use same stream algorithms for file/memory/TCP; native verification and
   benchmarks on ordinary and concurrent workloads, no optimization campaign.
6. Full regression, native CI smoke (Linux/Windows/macOS where available), documentation,
   exact API surface and lifecycle tests; no new public platform-specific dependency.
   Files and streams should support the next HTTP/TLS and serialization milestones.

Acceptance is functional portability and safety, not a guarantee of higher throughput
from concurrent reads on a single disk. Native OS completion engines and work-stealing
are not needed to proceed. No new syntax, provider-specific compiler policy, general
GC rewrite or unrelated collection redesign. Decisions about API names, minimal buffer
type, cleanup implementation, partial transfer representation, and exact platform
capability matrix are proposal-level and should be approved before production code.

## Regression gate (2026-12-01)

Full Linux regression executed with EIDO_TEST_JOBS=5: 374/376 passed initially, all 22 integration suites passed. Two maintenance regressions were identified: missing procedure documentation in flow_lowering.nim and nine missing flow SDK source entries in the exact module-loader inventory (119 -> 128 total sources). Added 30 procedure descriptions and updated the exact source inventory, without changing production behavior. Both complete failed suites passed their separate reruns. Thus every one of the 376 original selectors passed either the full run or the corrected targeted rerun. No second complete aggregate run after the documentation/test-expectation-only fixes; no Windows/macOS native verification. Concurrency optimization stays deferred.
