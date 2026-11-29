## Equal arithmetic work; this deliberately excludes managed object and task
## scheduling costs. It is a native throughput reference, not a runtime clone.
import std/[os, strutils]
type Work = object
  count: int
  iterations: int64
  value: int64
proc kernel(iterations: int64): int64 =
  var i = 0'i64
  while i < iterations:
    result += i - i div 7 * 7 + 1
    inc i
proc execute(work: ptr Work) {.thread.} =
  for index in 0..<work.count:
    work.value += kernel(work.iterations)
let workers = parseInt(paramStr(1))
let iterations = int64(parseInt(paramStr(2)))
var records: array[4, Work]
var threads: array[4, Thread[ptr Work]]
for index in 0..<workers:
  records[index].count = 16 div workers
  records[index].iterations = iterations
  createThread(threads[index], execute, addr records[index])
var answer = 0'i64
for index in 0..<workers:
  joinThread(threads[index])
  answer += records[index].value
echo answer
