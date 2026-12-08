# Subsystem verification

CI runs `sh tool/verify.sh` against Zig 0.15.2 and 0.16.0. It requires Dart,
Zig, Node, and Python; it does not install Flutter or run example applications.

| Layer | Coverage |
| --- | --- |
| Root Dart tests | Generator contracts and diagnostics, callback signature/codecs and borrowed-state rejection, project initialization/source selection, session limits, typed callbacks and reentry, cancellation/deadlines, stream pause/cancel, cleanup/restart, signal/state replay and overflow, managed buffers |
| Zig runtime tests | Typed dispatch, malformed requests, contexts/events/attachments, stream credit, worker availability, bounded queues, task capacity, cancellation |
| Zig subsystem tests | Mailbox limits/FIFO, codecs, buffer/pool retain/release accounting, stale handle generations and leases, cancellation tokens/deadlines, owned sender bounds/detachment/external-producer races |
| `fixtures/runtime` on the Dart VM | API initialization, multiple isolates, closed ports and isolate exit, real bridge requests/replies/backpressure/cancellation/shutdown, plus the portable checks below |
| `fixtures/runtime` on both native and Wasm | Generated calls/errors, streams and cancellation, signals/state/attachments, retained event senders across invocations/shutdown, generated callback scopes/continuations/chaining/cleanup alongside raw callbacks, logging/diagnostics, owned buffer views surviving disposal/session close |

The integration fixture is a small test package with no example dependencies.
Generated object checks cover factories and methods, positional/context/void
signatures, over-aligned storage, multi-worker serialization, method errors,
idempotent close, bounded abandoned creations, slot reuse, and session cleanup
on native and Wasm. Zig tests cover cross-owner/type and stale identities,
lease-delayed destruction, close during execution, and constructor publication
failure. Generator tests reject pointer-sized wire integers and analyze
objects-only and mixed route/callback output.
Its verification script resolves dependencies, generates bindings and the Wasm
asset, analyzes the fixture, and runs explicit assertions on both backends.
Generated artifacts are ignored rather than checked in. The root analyzer excludes
the fixture because its own package context is analyzed after generation.
Failures and timeouts in either runner fail CI.

Nominal message checks cover signed/sparse enum and union tags, exact byte
vectors, optional/array nesting, empty payloads, unknown tags, and type-name
collisions (including distinct Zig types with identical `@typeName` strings).
The Zig test executable explicitly uses LLVM: the standalone Debug backend in
both supported Zig versions can miscompile deeply nested optional-union values
passed by value. The native-asset path is also exercised directly by the fixture.
Pass `-fllvm` when invoking `zig test` directly rather than through the build.

These tests are not a claim of exhaustive coverage. In particular, GC finalizer
timing/exactly-once release is not asserted, and CI does not test Flutter UI,
mobile/desktop packaging, or every platform's native ABI.

Examples remain opt-in through `sh tool/verify_examples.sh`, which includes
these subsystem checks before running the applications and Flutter builds.
