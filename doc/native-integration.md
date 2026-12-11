# Dart VM integration and application-owned threads

The native runtime uses the dynamically linked Dart API, not the full Dart
embedding API. `zig/src/api.zig` initializes it from
`NativeApi.initializeApiDLData` and checks the required
`Dart_PostInteger_DL` symbol. `zig/build.zig` compiles the vendored C shim into
each application's native asset.

## Notifications, not payload transport

Native workers enqueue bounded frames and post a payload-free integer to a Dart
port. Dart acknowledges the wake and drains frames through FFI. Notifications
coalesce; the queues are authoritative. A failed post stops the runtime, but the
native owner must still join workers and destroy storage.

The notification API is allowed on native threads. Isolate-bound APIs from
`dart_api.h` are not: importing the header does not permit arbitrary worker
threads to create Dart objects or enter a running Dart isolate.

The Web backend has no Dart VM C API and remains a separate implementation.

## Integrate a library that already owns its threads

Use the existing `NativeBridge` for bounded native-to-Dart requests with streamed
replies. It does not create a `NativeSession` worker pool or require generated
handler routes. The application's generated native adapter exposes
`createBridge(stopNative: ...)`; its `nativeHandle` is borrowed by application
FFI functions. The Zig side uses `dz.Bridge`.

The lifecycle contract is:

1. Create the bridge and initialize the Dart API before starting native users.
2. Keep the bridge alive while native threads can access its handle.
3. Handle `Full` by waiting on the application's event loop and retrying;
   do not busy-spin or assume a wake reserves queue space.
4. Use `Bridge.setResponseNotifier` to wake that event loop when replies,
   capacity changes, or closure need servicing.
5. The notifier runs under the bridge lock. It must be short, thread-safe, and
   must not reenter the bridge. Keep its context alive until detachment returns
   or bridge closure has finished using it.
6. On Dart `close()`, admission stops and waiters wake. `stopNative` must then
   stop and join every native user before the bridge destroys storage.
7. A failing shutdown callback retains storage rather than risking use-after-free.
   It must not await the bridge's own close future.

Do not destroy a borrowed handle from Zig, and do not rely on isolate termination
to call Dart cleanup. The real-port regression test deliberately keeps a native
owner in a surviving isolate so it can destroy the stopped runtime.

See `example/native_requests_example` for request/reply and backpressure, and
`example/runtime_features_example/demo/native_lifecycle.dart` for failed posts
and receiving-isolate exit. These are integration building blocks, not an fx SDK.

## Owned session event senders

The unreleased `context.sender(event)` API returns a `dz.EventSender(Message)`
bound to a declared signal/state. It can be moved into an application-owned
producer or independently retained with `retain()`. Unlike `Context`, the sender
can outlive the handler and emit from native threads.

`emit(value)` and `emitWithAttachment(value, bytes)` synchronously encode/copy
payloads into the existing bounded session transport. Handle `Full`, `TooLarge`,
`Closed`, and allocation/encoding errors explicitly. Success is admission, not
proof of delivery; failed port notifications may stop the runtime after enqueue.

Each owner calls `deinit()` when finished. Do not copy an owning value without
retaining it, or release a given owner concurrently with use of that owner.
Runtime destruction disconnects a separately reference-counted gate before freeing
queues/pools. Outstanding senders cannot keep workers alive and return `Closed`
after shutdown. This does not make raw runtime pointers safe to retain.

The gate uses the runtime's allocator, which must outlive all sender owners
(the standard native asset uses the process allocator). Keep the native code
loaded and stop/join producer threads before unloading it. Sender ownership is
independent of the originating operation's cancellation.

Low-level `Runtime.Options.wake` callbacks are notifications only. They may run
under runtime and delivery-gate locks: do not call runtime/sender APIs, release
even a different sender owner, or wait for work that does so inside a wake.
The standard Dart port notification satisfies this contract.

For Web producers invoked through custom exports, call
`WebTransport.notifyWork()` after the export to schedule the existing pump;
standard session operations do this automatically. No continuous polling or
additional worker scheduler is introduced.

## Buffer ownership

`NativeBuffer.view` is borrowed. Since alpha.2, `asOwnedView()` uses Dart FFI's
typed-list finalizer and an independently retained native owner token. It does
not require adding more `_DL` symbols. Its lifetime is GC-controlled; use
explicit buffer leases for deterministic disposal.

## External typed-data messages: experiment, not default

`Dart_PostCObject_DL` can transfer an external typed-data reference to Dart with
a finalizer. Successful posting transfers responsibility for that reference;
failed posting leaves it with the caller. This is a possible bulk-output path,
not a replacement for admission limits or stream credits.

Before changing transport, compare it against existing batched polling with both
copied results and owned views. Measure small and large payloads, retained memory,
throughput, latency, paused consumers, cancellation, closed ports, and finalizer
cleanup. Bound outstanding bytes in every variant. A per-message port benchmark
without backpressure is not equivalent to the production runtime.

No external typed-data transport is enabled by this change.

An opt-in [external typed-data benchmark](../example/runtime_features_example/benchmark/external_typed_data.md)
now exercises actual external posts alongside copied, explicitly disposed, and
GC-owned session results. Its local Zig 0.15.2/0.16.0 reports include lifetime and
closed-port checks. Explicit GC is confined to untimed cleanup. These bounded
burst observations do not establish a production speedup: the paths differ in
request/push scheduling, allocation reuse, and retained-memory limits. In
particular, a session's queue/cache limits do not bound all application-retained
owned views, while the experimental external path holds allocation credit until
the VM finalizer runs. The default transport remains unchanged.

## Header integrity

`zig/vendor/dart/provenance.json` pins verified SDK source checksums. Run
`python3 tool/check_dart_api.py` offline or add `--upstream` to verify against the
immutable official snapshot. Required new symbols must be checked during
initialization, and native lifecycle tests must cover their failure paths.
