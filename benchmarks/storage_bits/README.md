# Exact-width Storage bit primitives

The portable Nim substrate now transfers exact intersecting byte ranges in
1–8-byte chunks using constant-size copyMem on little-endian targets, with
a canonical byte-order fallback on big-endian targets. A 64-bit unaligned
read may need nine bytes; the ninth byte is handled separately. Writes
preserve partial edge bytes and directly store full covered bytes. Public
range, width, value and capability checks are unchanged.

## Primitive comparison

From the repository root, before changing the native substrate, save it:

```sh
mkdir -p benchmarks/build/bit-primitives
cp stdlib/native/nim/eido_storage.nim benchmarks/build/bit-primitives/baseline_storage.nim
nim c -d:release --hints:off -d:baselineBits --path:benchmarks/build/bit-primitives -o:benchmarks/build/bit-primitives/baseline benchmarks/storage_bits/primitive_bench.nim
```

With the updated substrate:

```sh
nim c -d:release --hints:off -o:benchmarks/build/bit-primitives/candidate benchmarks/storage_bits/primitive_bench.nim
python3 benchmarks/storage_bits/compare.py benchmarks/build/bit-primitives/baseline benchmarks/build/bit-primitives/candidate --results benchmarks/results/bit-primitives-local.json
```

The pre-change baseline was saved locally in the ignored build directory;
it includes the existing P6 equalRange primitive. Three million calls per
case, seven measured rounds, one warmup, alternating process order,
monotonic loop timers and verified checksums. The measurements isolate
native bit access, not Eido code generation or a whole application.
Aligned64 here means byte-aligned bit offset, not necessarily address
alignment to an eight-byte machine word. The unaligned64 case samples bit
offsets 0–7, including the byte-aligned case. Results:
`benchmarks/results/2026-12-05-bit-primitives.json`.

## Eido equality experiment

Generate a separate example using only existing readBits operations:

```sh
python3 benchmarks/storage_bits/compare_1brc.py benchmarks/build/bit-primitives/eido-equality
```

For the historical native-vs-Eido comparison, build both modules from the earlier compiler snapshot that still provided native equalRange. The current compiler no longer provides that native algorithm. The saved native executable is the historical baseline. For example, with the
rebuilt CLI, choose output paths with valid Nim module basenames:

```sh
./eido build examples/one_billion_rows/module.yaml -o benchmarks/build/bit-primitives/native_equality
./eido build benchmarks/build/bit-primitives/eido-equality/module.yaml -o benchmarks/build/bit-primitives/eido_equality_bin
python3 benchmarks/storage_bits/compare_equality.py benchmarks/build/bit-primitives/native_equality benchmarks/build/bit-primitives/eido_equality_bin --results benchmarks/results/bit-equality-local.json
```

The isolated comparator assumes ordinary contiguous byte storage and
valid ranges, as guaranteed by the station-table call sites. It is not a
general replacement for equalRange, which also handles strided and packed
slots and validates both complete ranges before comparison. At the time of this historical comparison the production
example and native equalRange were unchanged. Native equalRange was subsequently removed at the user's direction; the production library now compares logical slots in Eido, and the old native binary is a historical baseline. The experimental contiguous comparator is not the current production method. The one-million-row
comparison checks each output independently. It includes process startup;
some regression builds overlapped the measurement, so small timing
differences are preliminary. Results:
`benchmarks/results/2026-12-05-bit-equality-1brc.json`.

Correctness: the native regression suite compares all widths 0–64 and
offsets 0–80 to a separate bitwise model, checks partial tails, strided
physical-bit access, packed values, overlap, fill and invalid ranges.
Linux guard pages verify no accidental wider access beyond either boundary.
The implementation includes a big-endian fallback, not yet tested on a
big-endian host.
