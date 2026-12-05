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

## Header integrity

`zig/vendor/dart/provenance.json` pins verified SDK source checksums. Run
`python3 tool/check_dart_api.py` offline or add `--upstream` to verify against the
immutable official snapshot. Required new symbols must be checked during
initialization, and native lifecycle tests must cover their failure paths.
