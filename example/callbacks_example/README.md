# Callbacks example

This standalone project lets Zig ask Dart for asynchronous work. The callback
makes another native call while the original task waits, even with one native
worker. The typed handler takes `dz.Callback(i64, i64)` and returns
`dz.Deferred(i64)`. Generation supplies the callback codecs, registration, and
cleanup. Application code needs no callback ID or custom dispatcher.

This generated callback API is unreleased; run this example against the local
repository package.

## Run

From this directory, with Dart and Zig 0.15.2 or 0.16.0 installed:

```sh
dart pub get
dart run dart_zig:dart_zig generate
dart run bin/main.dart
```

Expected output: `Callback result: 42`.

## Follow the round trip

1. `zig/src/handlers.zig` declares ordinary `add` and deferred `askDart` handlers.
2. Dart calls `api.askDart(21, (value) async => await api.add(value, value))`.
3. `callback.call(context, value)` enqueues the callback and releases the worker.
4. The SDK handles the reply and completes the original call with `42`.

The callback can make a native call while the original operation waits, even
with one worker, provided task capacity permits both pending operations.
Generated registration is scoped to the call and removed on completion,
failure, or cancellation. The example closes the session in `finally`.
Regenerate after changing handler signatures.
