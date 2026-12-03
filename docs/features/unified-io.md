# Unified I/O

Implemented library contracts, resource groups, regular files, directories, paths,
memory streams, buffered streams, and borrowed TCP adapters. Use ordinary calls
in sequential code and the same calls inside suspendable CPU/I/O tasks or flow
regions. No new syntax or separate async runtime.

## Byte transfers

```eido
interface Reader {
    function read(Storage<Byte> destination) returns IoResult;
}
interface Writer {
    function write(Storage<Byte> source) returns IoResult;
}
```

IoResult has status and bytesTransferred. Success is zero; IoStatus exposes
portable negative statuses. A partial failure retains actual progress. EOF is
distinct from no progress. The provider must not retain or release a borrowed
Storage descriptor. The caller guarantees contiguous byte storage, validity for
the entire operation, and no conflicting aliases. Raw Storage cannot be
captured/returned across a flow task boundary.

Streams.readExactly(reader, buffer), writeAll(writer, buffer),
copyTo(reader, writer, scratch), copyUpTo(reader, writer, scratch, limit), and
readToEnd(reader, buffer, limit) share checked transfer loops. CopyResult has
status, bytesRead, bytesWritten. After a sink failure the remaining unwritten
suffix is at scratch offset zero, with length bytesRead - bytesWritten; retry
it before consuming more input. readToEnd stops at its limit without consuming
an extra byte or claiming EOF. A nonempty operation returning zero progress and
success is rejected by complete-transfer helpers. The caller serializes access
to a shared sequential stream cursor, including multi-call helpers. Legacy TCP
complete-transfer operations retain their original per-direction leases.

The spelling copyTo (rather than copy) and Files.isPresent (rather than exists)
avoids reserved language keywords. Seekable, RandomReader, RandomWriter and
Flushable are independent contracts; file handles expose seek/position directly
and positional views via randomReader()/randomWriter(). BufferedWriter exposes
its flush method directly and a borrowed writer() view.

## Resources and byte buffers

```eido
var group = ResourceGroups.create();
var allocated = ByteBuffers.create(group, 4096);
if allocated.buffer exists {
    var buffer = allocated.buffer;
    buffer.setAt(0, 42);
    var reader = MemoryStreams.reader(buffer);
    // reader.read(...) or Streams.readExactly(...).
}
var cleanupStatus = group.close();
```

ResourceGroup.register transfers ownership; closing prevents registration,
drains in reverse registration order and preserves the first terminal cleanup
error. A busy close returns IoStatus.busy() and may be retried. Other close
statuses are terminal. Resource implementers must be idempotent and return
status values, not raise flow faults or defects from their cleanup callbacks.
Avoid closing a group from an operation that is itself holding one of its leases.

Resources<T>.run(ResourceBody<T>) supplies a group to run(ResourceGroup), then
closes it and returns ResourceResult<T> with value and cleanupStatus. It waits
for busy resources, including through CPS. Existing private flow aborts drain
owned child flows first, then unwind resource scopes in LIFO order using logical
execution identity. A cleanup error during a fault is separately reported and
does not replace that fault. This is not a general exception mechanism;
fatal runtime defects, native crashes, process termination and misbehaving
cleanup callbacks are not guaranteed to unwind. Manual groups must be closed
explicitly. GC does not automatically close OS descriptors.

ByteBuffer owns fixed-capacity Storage and shares identity across interface
aliases. Its length is initialized byte count; setAt can extend it by one
without holes. get checks bounds; setAt, clear, consume, readAt, writeAt, and
close report status. readFrom(reader) leases destination and performs one
read; readToEndFrom(reader) reads up to capacity; writeTo(writer) leases source
and writes all initialized bytes. No raw owner escapes. A live lease excludes
conflicting access and release; group close cannot dispose live backing. The
group must outlive tasks using it, and an escaped handle from a closed group
remains closed. MemoryStreams.reader/writer use independent sequential cursors.
Provider code can still misuse expert raw Storage aliases; this is not static
linear/borrow checking.

## Files and paths

```eido
var text = Files.readText("config.txt", 1048576);
var saved = Files.writeText("output.txt", "hello", FileOptions.createNew());
```

Files.open(path, options, group) returns FileOpenResult with status and optional
handle. FileOptions provides readOnly, readWrite, createNew, openOrCreate,
truncateExisting, createOrTruncate and append. Creation/overwrite is explicit.
A file handle offers reader(), writer(), randomReader(), randomWriter(), size(),
position(), seek(offset, SeekOrigin.*()), truncate(size), syncData(), syncAll()
and close(). Cursor/descriptor operations acquire a lease and may return busy;
positional operations preserve cursor and append handles reject positional writes.
POSIX uses checked open/read/write/pread/pwrite/lseek/fstat/ftruncate/fsync and
close; Windows uses wide native file APIs and serialized seek/restore for
positional access. Regular files only; post-open kind checks prevent truncating
non-regular files. No whole-file implicit allocation: readBytes/readText require
a bound and check an extra byte for overflow. readBytes returns a group-owned
ByteBuffer; readText validates UTF-8 before conversion. writeBytes accepts a
ByteBuffer. No hidden newline conversion. Existing immutable String backing
retains program lifetime; avoid unbounded text-heavy workloads.

Paths exposes join, parent, filename, extension, normalizeLexical, isAbsolute,
absolute and canonicalize (result-bearing for the last two). Windows canonicalize
currently returns unsupported, not an incorrect lexical approximation.
Paths use UTF-8 and reject embedded NUL. No path API is a sandbox.
Files.stat/lstat return status, kind (1 regular, 2 directory, 3 link, 4 special),
size, modifiedSeconds (Unix time), provider permission bits. isPresent is a
convenience predicate, not race-safe authorization. Files.copyTo requires
exclusive destination creation; it is not an overwrite helper. Files.move is
a regular-file, non-atomic copy then delete and rejects symlink sources;
use Files.replace for same-filesystem native rename/replacement without
copy fallback. Metadata preservation, transactional copy/move and crash-durable
directory updates are not guaranteed. Callers must control path races, including
symlink replacement; no handle-relative security sandbox is implemented.

Directories.create/createParents/removeEmpty/removeRecursive and open(path,
group) are explicit. Recursive removal refuses a symlink root and filesystem
root; concurrent hostile path mutations are not safe. DirectoryHandle.next()
returns a bounded single name and status (EOF when exhausted); stat separately
for metadata. TemporaryFiles.createFile(directory,prefix,group) and
createDirectory(directory,prefix) combine random names with exclusive creation.
Group owns file closure, not path deletion; caller deletes temporary paths.
POSIX temporary modes are 0600/0700 subject to umask; Windows inherits directory
ACLs. Cancellation may leave an already-created path; cancelled temporary
creation reports the candidate when available. Do not treat cancellation as
rollback.

## Buffered and network adapters

BufferedReaders.create(reader, capacity, group) returns status and optional
Reader. BufferedWriters.create(writer, capacity, group) returns status and
optional BufferedWriter, whose writer(), flush(), close() provide buffered
acceptance, explicit drain and cleanup. Both borrow their underlying stream.
Register the underlying resource before creating wrappers, keep it alive,
serialize use and close, and ensure the group encloses all active tasks.
The writer preserves an unwritten suffix on flush failure for retry before
close; terminal close reports the failure and releases the staging buffer.
Writes accepted by the staging buffer are not necessarily delivered to the
destination or durable on disk. Explicitly flush and check errors, then call
file sync if durability is needed. No speculative prefetch.

TcpStreams.reader(connection)/writer(connection) adapt legacy TCP to IoResult;
ownership remains with the original connection. Use its existing close and
timeout contracts. Old TCP API names, signatures, status values, and
complete-transfer leases remain unchanged. No global mutable I/O provider.

## Execution

```eido
flow(runtime) {
    var config = io Files.readText("config.txt", 65536);
    var data = io Files.readText("data.txt", 65536);
    // ordinary typed results; explicitly inspect their status.
}
```

Direct calls execute synchronously without a runtime. Suspendable CPU/I/O
tasks submit one native completion job to the existing blocking pool, park the
continuation, then consume completion once. Socket connect/listen use the same
internal transport; socket send/receive readiness is unchanged. No public task
per native operation. Jobs carry copied native arguments or caller-leased
addresses, not unrooted Eido object references. Cancellation before operation
start prevents it; after start, drain the native syscall, preserve transferred
bytes and dispose unclaimed opened handles. It does not impose a hard syscall
timeout or reverse completed side effects. A runtime without blocking workers
returns unsupported for such jobs; resource destruction alone has a direct
emergency close fallback. No new blocking/dedicated suspension allowance.
Regular files do not promise OS-native asynchronous submission, batching or
increased storage throughput. Windows/macOS target checks are not native
execution results.
