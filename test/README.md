# Subsystem verification

CI runs `sh tool/verify.sh` against Zig 0.15.2 and 0.16.0. It requires Dart,
Zig, Node, and Python; it does not install Flutter or run example applications.

| Layer | Coverage |
| --- | --- |
| Root Dart tests | Generator contracts and diagnostics, project initialization/source selection, session limits, typed callbacks and reentry, cancellation/deadlines, stream pause/cancel, cleanup/restart, signal/state replay and overflow, managed buffers |
| Zig runtime tests | Typed dispatch, malformed requests, contexts/events/attachments, stream credit, worker availability, bounded queues, task capacity, cancellation |
| Zig subsystem tests | Mailbox limits/FIFO, codecs, buffer/pool retain/release accounting, stale handle generations and leases, cancellation tokens/deadlines |
| `fixtures/runtime` on the Dart VM | API initialization, multiple isolates, closed ports and isolate exit, real bridge requests/replies/backpressure/cancellation/shutdown, plus the portable checks below |
| `fixtures/runtime` on both native and Wasm | Generated calls/errors, streams and cancellation, signals/state/attachments, deferred callbacks/reentry/late replies, logging/diagnostics, owned buffer views surviving disposal/session close |

The integration fixture is a small test package with no example dependencies.
Its verification script resolves dependencies, generates bindings and the Wasm
asset, analyzes the fixture, and runs explicit assertions on both backends.
Generated artifacts are ignored rather than checked in. The root analyzer excludes
the fixture because its own package context is analyzed after generation.
Failures and timeouts in either runner fail CI.

These tests are not a claim of exhaustive coverage. In particular, GC finalizer
timing/exactly-once release is not asserted, and CI does not test Flutter UI,
mobile/desktop packaging, or every platform's native ABI.

Examples remain opt-in through `sh tool/verify_examples.sh`, which includes
these subsystem checks before running the applications and Flutter builds.
