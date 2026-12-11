# External typed-data transport experiment

This opt-in native experiment does not change the production transport. Run
from `example/runtime_features_example` with a supported Zig on `PATH`:

```sh
mkdir -p build
dart --enable-vm-service=0 run benchmark/external_typed_data.dart \
  --iterations 8 --window 8 --byte-cap 8388608 --trials 5 \
  --output build/external-results.json
```

Use the output file: the VM prints its local service URL to stdout before the
JSON. Service credentials are not included in the report. Explicit GC requests
are used **only in untimed cleanup**, never to help a measured delivery finish.

## Paths and measurements

The four paths consume identical native-prepared bytes and verify the full
payload checksum:

| Path | Ownership |
| --- | --- |
| `poll_copy` | Real `NativeSession.call`, copied Dart result |
| `poll_owned` | Real `callBuffer`, borrowed view consumed before explicit disposal |
| `poll_owned_view` | Real `callBuffer` + `asOwnedView`, independent GC-owned view |
| `external` | Native thread posts `Dart_CObject_kExternalTypedData`; VM finalizer frees storage |

Payload sizes are 64 B, 4 KiB, 64 KiB and 1 MiB. Each trial has a fresh receiver
isolate. A safety guard limits each trial to 64 MiB of logical payloads.
One discarded run per case warms native/library paths, not all JIT
paths. Source allocation/filling, worker creation, session setup, shutdown,
GC and accounting snapshots are outside the delivery stopwatch. Timed work
includes source-to-output copies, scheduling, delivery and full Dart checksums.
The native build mode is measured in each external snapshot.

Reports contain every trial, not a selected best run. `complete_trial` must be
true for rate comparisons; partial consumption on a timeout is diagnostic only.
There are no latency percentiles or RSS measurements. Tiny bursts are noisy, and
checksum work can dominate larger payloads.

## Bounds are not interchangeable

Defaults measure **finite bursts** with no more results than the message window.
The same payload count and size bound each default burst. Do not interpret this
as an equal-memory, transport-only, or sustained-throughput comparison:

- Session modes submit empty requests in waves and use real bounded queues,
  coalesced wakes, batch polling and reusable native buffers.
- External delivery is push-based with sliding credits and per-message native
  allocation. It reserves message credit before posting. `peak_unacked` includes
  those in-progress reservations, even if a post is ultimately rejected.
- External live allocations cannot exceed `window`, nor can their payload bytes
  exceed `byte-cap`. ACK releases message credit, **not allocation credit**.
  Only a finalizer, or local cleanup after a failed post, releases that storage.
- Session byte limits bound queues/reserves/cache, not all application-retained
  `asOwnedView` allocations. Thus a pressure run can retain more session bytes
  than the same external cap allows. The report explicitly marks this distinction.
- Source buffers, control/queue structures, VM overhead and copied Dart data
  are outside the payload cap. This is not a total process memory budget.

An intentional pressure case:

```sh
dart --enable-vm-service=0 run benchmark/external_typed_data.dart \
  --iterations 2 --window 1 --byte-cap 64 --trials 1 --timeout-ms 200 \
  --output build/external-pressure.json
```

No forced GC occurs while the producer waits. `timed_out` means the deadline
expired, not proof that GC alone caused it; inspect credit and allocation
counters. Production and external pressure rows have different resident-memory
semantics and must not be ranked by partial throughput.

## Ownership checks

The probe initializes its own asset's API DL table. Successful posting transfers
ownership to the VM; failed posting frees the allocation locally. The worker and
every payload retain the native control state, so callbacks can safely run
before `PostCObject` returns or after the Dart owner is destroyed.

Every trial verifies cleanup after receiver exit. Counter snapshots are taken
under one native lock. Lifecycle checks additionally cover a closed destination
port, a paused consumer with a byte cap stricter than its message window,
stopping a blocked producer, queued messages, and reading retained data after
the producer and control owner shut down. The last payload finalizer releases
detached control state. Cleanup that fails to converge fails the command rather
than being reported as zero live allocations.

Do not unload the native library while callbacks can remain. The native asset
stays loaded for this process. Allocation-failure injection and the
pre-return finalizer race are covered by the investigation below (Zig 0.16.0,
Linux). Cross-platform measurements and an equivalent one-way polling
producer remain follow-ups. These results cannot justify a production
transport switch on their own.

## Recorded observations

The adjacent `external-results-zig-0.15.2.json` and
`external-results-zig-0.16.0.json` record Linux x64, Dart 3.13.4 JIT, native
ReleaseSafe, eight messages per burst, window eight, 8 MiB byte cap, and five
measured trials per case. The compiled native asset reports its own Zig version;
the runner rejects a mismatch with the selected toolchain.

All **80 measured rows per version** completed, checked their bytes, and reclaimed
their native payloads. Closed-port and retained-payload shutdown checks passed.
Median delivery microseconds for an eight-message burst:

| Zig | Payload | Poll copied | Poll owned | Poll owned view | External |
| --- | ---: | ---: | ---: | ---: | ---: |
| 0.15.2 | 64 B | 896 | 1,018 | 706 | 103 |
| 0.15.2 | 4 KiB | 996 | 1,194 | 1,462 | 420 |
| 0.15.2 | 64 KiB | 5,577 | 5,027 | 4,551 | 3,682 |
| 0.15.2 | 1 MiB | 56,458 | 57,152 | 60,368 | 59,150 |
| 0.16.0 | 64 B | 589 | 615 | 634 | 105 |
| 0.16.0 | 4 KiB | 627 | 735 | 942 | 344 |
| 0.16.0 | 64 KiB | 3,865 | 3,874 | 3,990 | 3,392 |
| 0.16.0 | 1 MiB | 66,625 | 53,164 | 51,356 | 49,143 |

These are local observations with fixed mode order and checksum overhead, not
confidence intervals or a transport-only speedup. In particular, the largest
payload does not show a consistent winner across toolchain runs.

`external-pressure-zig-0.16.0.json` records the single-credit, 64-byte pressure
case: owned views delivered two messages and retained 128 native bytes before
cleanup, whereas external delivery consumed one, held 64 bytes, and timed out.
Both reclaimed storage afterward. This demonstrates why queue budgets and
finalizer-bound resident storage must not be treated as equivalent.

**Recommendation:** retain the production wake/poll transport. A production
external-data design would first need a usable memory/admission policy that does
not require forced GC, plus a matched one-way producer experiment and broader
latency/platform measurements.

## Item 6 investigation (Zig 0.16.0, Linux x64)

Run with:

```sh
dart --enable-vm-service=0 run benchmark/external_typed_data.dart \
  --investigation --output build/investigation-zig-0.16.0.json
```

`investigation-zig-0.16.0.json` records the outcomes. Investigation only;
the production transport is unchanged.

**Sustained load fails for external delivery.** At 64-byte payloads with
window 8, `poll_owned_view` completed 80 messages in about 5 ms and 800 in
about 38 ms. External delivery timed out at 10 s on both, having consumed
only its first window. The receiver drops each buffer after its checksum, so
references are not retained; the stall is the receiver isolate not running a
GC that would finalize those buffers and free allocation credit. This is the
bounded-burst caveat from the earlier report, now with a direct failure.

**Latency percentiles are therefore only partial for external.** In a
200-message run, external delivery produced 8 samples (one window; p50 about
99 µs) before stalling. `poll_owned_view` produced all 200 (p50 about 4 ms,
p95 about 8 ms, including wave scheduling). No external latency advantage can
be claimed from a single window.

**Allocation-failure injection is clean.** With failure armed after 3
successful allocations, the producer stopped with exactly 3 posts and 1
recorded failure. Cleanup finalized all 3 allocations with zero live bytes:
no leak and no crash.

**The pre-return finalizer race check passes.** Sixty-four messages were
consumed with correct checksums while forced GC ran midway; posted, acked,
and received counts all reached 64 and cleanup left nothing live.

**Credit policy comparison.** With the consumer acknowledging immediately
but retaining every buffer, finalizer-charged credit stalled at the window
(8 received, 512 peak bytes, timed out). Ack-charged credit completed all 48
messages in about 2 ms but peaked at 3072 live bytes — six times the window's
payload bytes — because retained buffers stay charged only against the byte
cap. Under a tight byte cap, ack credit would stall on bytes instead.
Neither policy alone bounds both messages and resident memory without
finalizers running.

**Decision:** the criteria for revisiting the transport are not met.
Sustained external delivery does not complete without GC luck, and the
ack-credit variant trades that stall for unbounded-by-window resident
memory. Gaps remain: this investigation ran only on Linux with Zig 0.16.0,
and there is still no matched one-way polling producer (the poll rows are
request/reply waves). Retain the production wake/poll transport.
