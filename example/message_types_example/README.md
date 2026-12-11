# Message types example

One standalone project exercising every generated dart_zig message type:
scalars, text, bytes, dynamic and nested slices, fixed and nested arrays,
plain/nested/empty optionals, exhaustive and nonexhaustive enums, tagged
unions, empty values, structs, callbacks, streams, signals, native objects
(deferred and streaming methods), and object references in messages.

`zig/src/handlers.zig` declares the types. The `KitchenSink` struct carries
one field per shape; dedicated handlers cover callbacks, streams, signals,
and object references. `bin/main.dart` round-trips each shape through the
generated `ZigApi` and checks the results.

## Run

From this directory, with Dart and Zig 0.15.2 or 0.16.0 installed:

```sh
dart pub get
dart run dart_zig:dart_zig generate
dart run bin/main.dart
```

Expected output ends with `All message types exercised`.
