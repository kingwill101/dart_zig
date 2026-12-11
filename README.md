# dart_zig

[![pub.dev](https://img.shields.io/pub/v/dart_zig?include_prereleases)](https://pub.dev/packages/dart_zig)
[![CI](https://github.com/kingwill101/dart_zig/actions/workflows/ci.yaml/badge.svg)](https://github.com/kingwill101/dart_zig/actions/workflows/ci.yaml)
[![Dart SDK](https://img.shields.io/badge/Dart-3.13%2B-0175C2?logo=dart)](https://dart.dev/get-dart)
[![Zig versions](https://img.shields.io/badge/Zig-0.15.2%20%7C%200.16.0-F7A41D?logo=zig)](https://ziglang.org/download/)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

**Typed, asynchronous Zig APIs for Dart and Flutter.**

Write handlers in Zig, generate Dart bindings, and call them through a session
that owns the native work and its cleanup. Use calls for results, streams for
continuous output, and callbacks when Zig needs work from Dart.

[pub.dev](https://pub.dev/packages/dart_zig) ·
[Guides](https://github.com/kingwill101/dart_zig/blob/main/docs/index.mdx) ·
[Examples](#examples) ·
[Issues](https://github.com/kingwill101/dart_zig/issues)

## When to use it

`dart_zig` provides a runtime for work that goes beyond a synchronous function
call:

- **Async calls** with typed results, deadlines, and cooperative cancellation.
- **Streams, signals, and state** for continuous output and notifications.
- **Dart callbacks** for operations that cross the boundary in both directions.
- **Explicit ownership** for native objects, buffers, and binary attachments.

The core package has no Flutter dependency. Native applications use a compiled
Zig library; Web applications use WebAssembly.

For a short synchronous function, use
[`native_toolchain_zig`](https://pub.dev/packages/native_toolchain_zig)
directly—no session or message codec is needed. See the
[direct FFI guide](doc/generation.md#direct-ffi).

## Quick start

**Requirements:** Dart 3.13+ and Zig **0.15.2 or 0.16.0** on your `PATH`.

Check `zig version` in the same terminal used to run Dart or Flutter. Zig 0.17
is not supported. If you use [ZVM](https://github.com/tristanisham/zvm), select
`0.16.0` and ensure its compiler directory appears before your system Zig in
`PATH`.

Generation and new build hooks check the selected Zig version before
building. For an existing custom hook, import
`package:dart_zig/build.dart` and call `await checkZigVersion()` before
`ZigBuilder.run`. Existing application hooks are not rewritten automatically.

### 1. Install and initialize

Start in a Dart package, or create one:

```sh
dart create -t console my_app
cd my_app
```

Add these dependencies to `pubspec.yaml`:

```yaml
dependencies:
  dart_zig: 0.1.0-alpha.3
  ffi: ^2.2.0
  hooks: ^2.2.0
  logging: ^1.3.0
  native_toolchain_zig: ^0.3.0
```

Then initialize the Zig source, build hook, and generated bindings:

```sh
dart pub get
dart run dart_zig:dart_zig init
```

`init` creates a working starter API. It refuses to overwrite an existing Zig
build or hook; use the [manual setup guide](doc/generation.md#session-setup)
when integrating an existing project.

For a fresh Dart web package, `dart run dart_zig:dart_zig init --webdev`
also creates `web/<package>.wasm.asset` and the Web `build.yaml` configuration,
and adds any missing `web`, `build_runner`, `build_web_compilers`, and `webdev`
dependencies to `pubspec.yaml`, preserving dependency declarations already
present. It refuses to overwrite an existing marker or `build.yaml`; integrate
those configuration files manually. Then run:

```sh
dart pub get
dart run webdev serve --auto=refresh
dart run webdev build --output web:build/web
```

Flutter Web can compile and bundle the same Zig sources through Flutter's
asset-transformer support. Add a marker asset under `assets/`, configure the
`dart_zig` transformer in `pubspec.yaml`, and load the resulting asset through
`rootBundle` before calling `initializeZig`; see the
[Flutter Web example](example/typed_signal_flutter_example/README.md). Flutter's
transformer depfile tracks Zig sources and directories. The directories allow
Flutter Web development asset invalidation to notice source additions and
removals. Flutter's assemble file store treats directory inputs as dirty on each
build, so `flutter build web` recompiles the Wasm asset on each asset assembly
rather than caching it incrementally. The depfile protocol and asset
`platforms: [web]` filtering are supported by Flutter 3.47.0 and newer; the
example declares Flutter `>=3.47.0` and was validated with 3.50.2. Native build
hooks remain enabled; the Wasm transformer is restricted to Web assets.

### 2. Define the Zig handler

Replace the starter in `zig/src/handlers.zig` with a positional handler:

```zig
pub fn add(a: i64, b: i64) !i64 {
    const sum = @addWithOverflow(a, b);
    if (sum[1] != 0) return error.Overflow;
    return sum[0];
}
```

The generator turns the inputs into positional Dart arguments and the handler
into a typed async method. Single request structs are also supported and become
named-field Dart records. After changing the interface, regenerate:

```sh
dart run dart_zig:dart_zig generate
```

Optional fields (`?T`) become nullable Dart values when `T` has a non-null
representation; fixed Zig arrays (`[N]T`) and dynamic slices (`[]const T`)
become Dart lists. Nested optionals and optionals of empty values use the
sealed `Optional<T>` type, where Dart nullability cannot preserve distinct
wire states. The optional presence byte is validated as `0` or `1`, and
array writes require exactly `N` elements. Exhaustive named Zig enums and
tagged unions are generated as Dart enums and sealed classes, with their
explicit numeric tags preserved. Nonexhaustive enums generate sealed classes
with an `Unknown(value)` variant that round-trips unrecognized tags; unknown
union tags are rejected because their payload layout is unknowable.
Compiler-anonymous enum/union types are unsupported. Enum and union tags use
a normalized 8-, 16-, or 32-bit wire integer, and backing widths above 32
bits are rejected.

### 3. Call it from Dart

Create `bin/main.dart`. Replace `my_app` in the import with your package name.

```dart
import 'package:my_app/src/generated/generated.dart';

Future<void> main() async {
  await initializeZig();
  final session = createSession();

  try {
    final api = ZigApi(session);
    print(await api.add(20, 22)); // 42
  } finally {
    await session.close();
  }
}
```

```sh
dart run bin/main.dart
```

The build hook compiles your Zig library automatically.

For context-aware handlers, typed events through `context.emit(...)`, and
custom API module selection, see [Write your Zig API][handlers-guide].

## Sessions and builds

- **Reuse a session** for related operations; always await `session.close()`.
  Close cancels pending work rather than waiting for successful results.
- **Start with the defaults.** Use `SessionOptions` only when you need different
  resource limits or native worker counts.
- **Keep application code in `zig/src/`.** Generated Dart files live in
  `lib/src/generated/`; import `generated.dart` rather than individual adapters.
- **Do not commit `.dart_tool/`.** Newly initialized projects keep a refreshed
  copy of the resolved Zig runtime there, avoiding machine-specific pub-cache paths.

### Web and Flutter

`initializeZig()` is a no-op on native Dart. On Web, await it to load the Wasm
module before opening a session.

When a project has a `web/` directory, generation also produces
`web/<package_name>.wasm` and selects the Web session factory. Web execution is
cooperative on the host event loop—not a native worker pool.

See the [Web guide][web-guide] and [Flutter guide][flutter-guide] for platform
setup and lifecycle integration.

The bundled Flutter examples require **Flutter 3.47+**.

## Examples

Each example is an independent package with its own Zig source and build hook.
Start with the smallest session-based application:

```sh
cd example/calls_example
dart pub get
dart run dart_zig:dart_zig generate
dart run bin/main.dart
```

| Start here | What it demonstrates |
| --- | --- |
| [Calls](example/calls_example/README.md) | A generated API and one async call |
| [Message types](example/message_types_example/README.md) | Every generated message type in one consumer |
| [Runtime features](example/runtime_features_example/README.md) | Calls, streams, callbacks, ownership, and cleanup together |
| [Direct FFI](example/minimal_example/README.md) | A synchronous function without `dart_zig` |
| [Native requests](example/native_requests_example/README.md) | Native-to-Dart request/reply through `dart_api_dl` |

**Communication:** [Streams](example/streams_example/README.md) ·
[Signals and state](example/signals_state_example/README.md) ·
[Callbacks](example/callbacks_example/README.md)

**Resources:** [Attachments](example/attachments_example/README.md) ·
[Native ownership](example/native_ownership_example/README.md) ·
[Cleanup and restart](example/lifecycle_example/README.md)

**Integration:** [Diagnostics](example/diagnostics_example/README.md) ·
[In-memory transport](example/memory_transport_example/README.md) ·
[Isolates](example/isolates_example/README.md) ·
[Web](example/web_example/README.md)

**Flutter:** [Fractal compute](example/fractal_flutter_example/README.md) ·
[Particle stream](example/particle_stream_flutter_example/README.md) ·
[Typed signals](example/typed_signal_flutter_example/README.md)

Run CLI examples with `dart run bin/main.dart` and Flutter examples with
`flutter run`. Each example's README includes its setup. See the
[example index](example/README.md) for the complete verification command.

## Documentation

| Topic | Guide |
| --- | --- |
| Choosing an approach | [Why dart_zig?][why-guide] |
| Setup and generated files | [Getting started][start-guide] · [Project layout][layout-guide] |
| Defining APIs | [Write your Zig API][handlers-guide] · [Message types][types-guide] |
| Resource lifetimes | [Buffers and ownership][ownership-guide] · [Cleanup and restart][cleanup-guide] |
| Platform integration | [Dart and Flutter][flutter-guide] · [Web and Wasm][web-guide] · [Isolates][isolates-guide] |
| Internals | [Technical notes](doc/index.md) |

## Development

With a supported Zig compiler, Dart, Python 3, and Node.js available, run:

```sh
dart pub get
sh tool/verify.sh
```

This is the [CI](https://github.com/kingwill101/dart_zig/blob/main/.github/workflows/ci.yaml)
check for both supported Zig versions. It runs:

- Dart analysis and tests for generation, sessions, callbacks, signals, and cleanup.
- Zig runtime and ownership tests, plus vendored Dart API integrity checks.
- A dedicated native VM and Wasm fixture covering cross-language calls,
  streams, callbacks, bridge behavior, lifecycle, and buffer ownership.

**CI does not build or run example applications and does not require Flutter.**
See [subsystem coverage](test/README.md) for the checks and their limits.

To also regenerate and verify all example applications—including Flutter Web
and Linux builds—run this opt-in release check with Flutter and Linux desktop
build dependencies installed:

```sh
sh tool/verify_examples.sh
```

Publishing is a separate step; see the [release checklist](doc/releasing.md).

[why-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/why-dart-zig.mdx
[start-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/getting-started.mdx
[layout-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/project-layout.mdx
[handlers-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/handlers-and-events.mdx
[types-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/message-types.mdx
[ownership-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/buffers-and-ownership.mdx
[cleanup-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/cleanup-and-restart.mdx
[flutter-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/dart-and-flutter.mdx
[web-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/web-and-wasm.mdx
[isolates-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/isolates.mdx
