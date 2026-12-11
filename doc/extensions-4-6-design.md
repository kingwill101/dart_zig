# Design: message types, object capabilities, transport investigation (items 4–6)

Status: proposal for approval. No implementation yet.

Decisions already made for this goal:

- Scope: build items 4 and 5. Item 6 is investigation only; no production
  transport change without a separate approval after the evidence.
- Process: this design note first, then implementation in small commits.
- Compatibility: breaking changes are allowed before 1.0, but the designs
  below are additive anyway. Nothing here needs to break alpha.3 APIs or
  wire formats.

## Item 4: richer generated message types

### 4a. Dynamic collections: `[]const T` slices

Today `zig/src/type_dump.zig` maps only `[]const u8` to a wire kind
(`bytes`). Every other slice hits the unsupported-type error.

Proposal:

- Zig dump emits a new `slice` kind with the element type, for slice types
  other than `[]const u8`. Slices of zero-sized element types (`void`,
  `Empty`, empty structs) stay rejected: their element count would be
  unobservable on the wire and trivially forged.
- Wire format: `u32` element count followed by the elements, reusing the
  `bytes` length-prefix pattern in `lib/src/codec.dart`. An empty slice
  encodes count 0 and stays distinct from a null optional, whose presence
  byte sits outside the slice encoding.
- Dart type: `List<T>`. Decoding goes through the existing
  `BinaryReader.collectionLength` guard (`maxCollectionLength`), mirroring
  how byte blobs are bounded today. Encoding goes through the existing
  `BinaryWriter` byte budget.
- Zig runtime codec (`zig/src/runtime/codec.zig`) learns the matching
  `encode`/`decode` for slices: count first, then elements. Request slices
  borrow the input buffer, like `[]const u8` today. Response slices borrow
  handler-owned storage and are copied into the reply buffer by the
  existing completion path.
- Nesting (`[][]T`, slices inside unions and structs) falls out of the
  existing recursive dispatch in both the dump and the Dart generator.
  Generator work is one new kind in `_type`, `_write`, `_read`, and the
  nominal `collect` walk in `lib/src/generator/protocol_generator.dart`.

### 4b. Nested optionals and nullable empty values

Today `type_dump.zig` rejects `??T` and `?Empty`/`?void`/empty-struct
optionals, because Dart `T?` cannot distinguish "present null" from
"absent". Single-level optionals of real values keep working as `T?`.

Proposal: add a sealed runtime type and use it only where `T?` is lossy.

```dart
sealed class Optional<T> {
  const Optional.none();
  const factory Optional.some(T value) = Some;
}
final class Some<T> extends Optional<T> { final T value; }
final class None<T> extends Optional<T> {}
```

Exact class spelling is an implementation detail; the contract is:
`None` for absent, `Some(inner)` for present, where `inner` itself uses
the simple rule below.

Type rule, applied per optional node:

- Child is a plain value (not optional, not empty): Dart type stays `T?`.
  Wire and API unchanged from today.
- Child is optional (`??T`) or empty (`?Empty`): Dart type becomes
  `Optional<T?>` or `Optional<Null>` respectively. The outer presence byte
  selects `None`/`Some`; the inner value then decodes by the simple rule.

`Optional` joins the generator reserved-name set so user types cannot
collide with it. `_write`/`_read` gain one branch each; `_writesValue`
already recurses correctly through optionals.

### 4c. Nonexhaustive enums and unknown values

Today a Zig enum with a `_` field is rejected in `type_dump.zig`
(`is_exhaustive == false`), and decoding an unrecognized tag throws
`FormatException` in generated Dart.

Proposal:

- The dump emits `"exhaustive": false` for such enums and lists only the
  named cases. Exhaustive enums keep today's metadata and Dart `enum`
  generation, byte for byte.
- A nonexhaustive enum generates a sealed class instead of a Dart enum,
  following the existing tagged-union shape: one const variant per named
  case plus `Unknown(someValue)`. Every variant exposes the raw integer
  `value`, so unknown tags round-trip: decode `200` as `Unknown(200)`,
  encode it back as `200`. Encoding validates the value fits the tag
  width and signedness, and throws `FormatException` otherwise.
- Zig handlers already receive the raw tag value for nonexhaustive enums
  and must handle unknown cases themselves; the design note documents
  that a switch needs a catch-all arm.
- Tagged unions keep requiring exhaustive tag enums. An unknown union tag
  means the payload layout is unknowable, so the bytes cannot be skipped
  safely. That rejection stays, with a clearer error message.
- Anonymous enums/unions, untagged unions, tuples, and tag widths over
  32 bits stay rejected. They have no faithful Dart shape or no name to
  generate, and the goal lists them as restrictions, not features.

### 4d. What stays rejected

`usize`/`isize` wire types, callbacks below top-level handler or object
parameters, deferred results below handler/object results, and anonymous
nominal types. Each keeps its existing diagnostic.

## Item 5: native-object capabilities

Today `zig/src/runtime/objects.zig` rejects callback parameters, deferred
results, and streaming results on object methods. Methods dispatch under a
registry lease and the entry mutex, so calls on one object serialize.
Identities are `(owner, index, generation)` triples; Dart wrappers hold
the same triple.

### 5a. Callback parameters and deferred object methods

Proposal: reuse the handler callback machinery unchanged.

- Validation mirrors handlers: `dz.Callback` parameters are allowed as
  top-level object-method parameters only, and require a
  `dz.Deferred(Result)` return. Continuation state keeps today's
  no-borrowed-data rule.
- Dispatch: the initial call runs under lease and mutex as today. When the
  method returns `.pending`, dispatch records the object `Identity` (three
  integers, copyable, never a pointer), registers the continuation with
  `Context.deferCallback`, then releases mutex and lease. Other methods on
  the object proceed while the call is pending; this is the main semantic
  difference from a plain blocking method and is documented as such.
- On Dart reply, the resume function re-acquires the lease by identity.
  Removed or closed objects fail acquisition and the pending call completes
  with the same `Closed` error surface as a call on a closed wrapper.
  Successful re-acquisition runs the continuation under the entry mutex
  and finishes through the existing `callbacks.finish` path.
- Dart generation reuses the handler callback-parameter rendering. The
  visible API stays one `Future` per method; ignoring that future keeps
  today's fire-and-forget behavior.

### 5b. Streaming object methods

Proposal: object routes gain the stream kind, reusing handler stream
machinery.

- A method returning an iterator struct (`Item` plus `next`, the shape
  handlers already use) becomes a streaming method. Each `next` step
  acquires the lease and entry mutex, advances the iterator, and releases
  both before the item is delivered. Steps therefore serialize with other
  methods, but a slow consumer does not block the object between steps.
- Ending: iterator exhaustion, subscription cancellation, `close()`, or
  session shutdown all end the stream. A lease failure mid-stream also
  ends it as done, matching cancellation semantics rather than surfacing
  a stream error for an expected lifecycle event.
- Dart generation mirrors stream routes: the wrapper method returns
  `Stream<Item>` with the usual optional timeout, and its parameters
  encode after the identity prefix.

### 5c. Passing object references through generated operations

Proposal: object types become ordinary message types with a handle wire
format.

- Schema: the dump emits `{"kind":"object","name":"Counter"}` where a
  field, parameter, or result type is one of the declared object types.
  The dump entry points learn the object type set from `Api.objects`.
- Wire format: the identity triple, three `u32` values, exactly as method
  prefixes encode today.
- Zig handler-side type: `dz.ObjectRef(Counter)`, a small struct carrying
  the identity, with `acquire(context)` returning a lease of the same kind
  method dispatch uses, and failing with `Closed` for removed, foreign, or
  wrong-type identities. Passing a reference never transfers ownership;
  the handler decides whether to lease it for the call or retain the
  identity for later.
- Dart field type: the generated wrapper class itself. Generated codecs
  gain an optional session binder used only by object kinds. Encoding
  reads the wrapper identity fields (same library, so no new public API).
  Decoding calls `session` binding to validate owner and type and to
  construct the wrapper; standalone codec use without a session throws
  `StateError` for object kinds. A wrapper from another session passed
  into a call is rejected by the Zig owner check as defence in depth.
- Lifetime rules: a decoded reference is valid while the object is open in
  that session. `close()` removes the identity, so later leases fail.
  Rebinding after destruction cannot alias a newer object because the
  generation must match.

## Item 6: external typed-data investigation (no transport change)

The committed benchmark stays the base harness
(`example/runtime_features_example/benchmark/`). This goal adds
measurements and a written report only. Replacing or extending the
production wake-and-poll transport needs a separate decision after the
report.

Experiments, each example-only and opt-in:

1. Sustained load. Run iterations at 10× and 100× the credit window.
   Record completion time, `credit_waits`, and timeouts for the external
   path against `poll_owned_view`. This tests the bounded-burst caveat in
   the current report.
2. Latency. Record per-message receive timestamps in the receiver and
   report p50, p95, p99, and max. Warm-up stays excluded, as today.
3. Allocation-failure injection. Add a fail-after counter to the probe
   allocator. Verify counters stay consistent (`finalized` catches up to
   allocations minus live), nothing leaks, and nothing crashes.
4. Pre-return finalizer race. Add a probe mode that drops the typed-data
   reference immediately after posting and forces GC mid-burst. Verify
   checksums for acknowledged messages and exact finalizer accounting.
5. Credit without forced GC. Prototype one probe variant where credit is
   returned by acknowledgement instead of by finalizer, including a
   paused-consumer case with a timeout-based reclaim. Compare peak live
   bytes and stall time against the finalizer-credit variant.
6. Platform and build-mode matrix. Document exact commands for Zig
   0.15.2 and 0.16.0, Debug and ReleaseSafe, on this machine and any
   other available platforms. Results that cannot be produced here are
   listed as gaps, not filled by analogy.

Decision criteria for any future transport proposal: sustained
throughput comparable to the poll path at equal memory caps, no
correctness failures under experiments 3 and 4, bounded memory with a
stalled consumer, and a reclaim rule that does not depend on forced GC
in production. The deliverable is a report under the benchmark
documentation plus a recommendation.

## Implementation sequence and verification

1. Zig slice codec and dump kind, with Zig subsystem tests.
2. Dart generator slice support, `Optional<T>`, and nonexhaustive enum
   shapes, with generator tests and a fixture route exercising each.
3. Deferred and streaming object methods on Zig and Dart, with fixture
   object methods and lifecycle checks (close during pending, close
   during streaming).
4. Object references in messages end to end, with fixture checks for
   foreign-session and closed-object rejection.
5. Item 6 experiments in the benchmark harness and the written report.
6. Documentation: README, `doc/native-integration.md`, the docs site
   pages for messages and objects, and `Unreleased` changelog entries.

Each step keeps the full local gate green: `dart test`, fixture
verification for native and WebAssembly, Zig tests, analysis, and
formatting. Zig 0.15.2 coverage comes from CI after a push.
