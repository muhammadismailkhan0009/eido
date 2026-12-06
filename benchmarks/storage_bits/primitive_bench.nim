## Compare raw primitives only, not GC/scheduler/CLI startup.
import std/[monotimes, times, os, strutils]
when defined(baselineBits):
  import baseline_storage as storage
else:
  import ../../stdlib/native/nim/eido_storage as storage

let iterations = if paramCount() > 0: parseInt(paramStr(1)) else: 3_000_000
var raw = eidoStorageAllocateRaw(4096, 1)
for i in 0..<4096:
  eidoStorageWrite(raw, int64(i), cast[int8](uint8((i*37) and 255)))

for mode in ["aligned64", "unaligned64", "mixed", "single"]:
  for action in ["read", "write"]:
    var checksum: uint64
    var state = 0x12345678'u64
    let start = getMonoTime()
    for i in 0..<iterations:
      state = state * 1664525'u64 + 1013904223'u64
      let base = int64((state shr 12) and 4087'u64) * 8
      let width = if mode == "mixed": int64((state shr 32) and 63) + 1
                  elif mode == "single": 1'i64 else: 64'i64
      let offset = base + (if mode == "aligned64": 0'i64 else: int64(state and 7))
      if action == "read":
        checksum = checksum xor cast[uint64](eidoStorageReadBits(raw,offset,width))
      else:
        let mask = if width == 64: high(uint64) else: (1'u64 shl int(width))-1
        eidoStorageWriteBits(raw,offset,width,cast[int64](state and mask))
    let ms = (getMonoTime() - start).inNanoseconds.float / 1e6
    # Make the writes observable outside the timed loop.
    if action == "write":
      for i in 0..<4096: checksum = checksum * 31 + uint64(cast[uint8](eidoStorageRead(raw,int64(i))))
    echo mode, " ", action, " ", ms, " ", checksum
eidoStorageRelease(raw)
