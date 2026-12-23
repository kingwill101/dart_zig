# dart_zig

[![pub.dev](https://img.shields.io/pub/v/dart_zig?include_prereleases)](https://pub.dev/packages/dart_zig)
[![CI](https://github.com/kingwill101/dart_zig/actions/workflows/ci.yaml/badge.svg)](https://github.com/kingwill101/dart_zig/actions/workflows/ci.yaml)
[![Dart SDK](https://img.shields.io/badge/Dart-3.13%2B-0175C2?logo=dart)](https://dart.dev/get-dart)
[![Zig versions](https://img.shields.io/badge/Zig-0.15.2%20%7C%200.16.0-F7A41D?logo=zig)](https://ziglang.org/download/)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

**Typed, asynchronous Zig APIs for Dart and Flutter.**

Write handlers in Zig, generate Dart bindings, and call them through a session
that owns the native work and its cleanup. Use calls for results, streams for
continuous output, signals for notifications and state, and callbacks when Zig
needs work from Dart.

[pub.dev](https://pub.dev/packages/dart_zig) ·
[Guides](https://github.com/kingwill101/dart_zig/blob/main/docs/index.mdx) ·
[API reference](https://pub.dev/documentation/dart_zig) ·
[Examples](#examples) ·
[Issues](https://github.com/kingwill101/dart_zig/issues)

## Contents

- [Overview](#overview)
- [How it works](#how-it-works)
- [Requirements](#requirements)
- [Quick start](#quick-start)
  - [Install and initialize](#install-and-initialize)
  - [Define the Zig handler](#define-the-zig-handler)
  - [Call it from Dart](#call-it-from-dart)
  - [Updating an existing project](#updating-an-existing-project)
- [Core concepts](#core-concepts)
  - [Sessions and calls](#sessions-and-calls)
  - [Generated message types](#generated-message-types)
  - [Native objects](#native-objects)
  - [Streams, signals, and callbacks](#streams-signals-and-callbacks)
  - [Buffers and ownership](#buffers-and-ownership)
- [Platforms](#platforms)
  - [Native](#native)
  - [Web and WebAssembly](#web-and-webassembly)
  - [Flutter](#flutter)
  - [Isolates](#isolates)
- [Examples](#examples)
- [Documentation](#documentation)
- [Development](#development)
- [License](#license)

## Overview

`dart_zig` is a runtime for work that goes beyond a synchronous function call:

- **Async calls** with typed results, deadlines, and cooperative cancellation.
- **Streams, signals, and state** for continuous output and notifications.
- **Dart callbacks** for operations that cross the boundary in both directions.
- **Explicit ownership** for native objects, buffers, and binary attachments.

The core package has no Flutter dependency. Native applications use a compiled
Zig library; Web applications use WebAssembly.

For a short synchronous function, use
[`native_toolchain_zig`](https://pub.dev/packages/native_toolchain_zig)
directly — no session or message codec is needed. See the
[direct FFI guide](doc/generation.md#direct-ffi).

|  | `dart_zig` | Direct FFI | Hand-written FFI |
| --- | --- | --- | --- |
| Best for | Async, long-lived work | One sync function | Full control, one-off APIs |
| Dart API | Generated, typed | Generated, C-shaped | Manual |
| Streams/callbacks | Built in | Manual | Manual |
| Ownership rules | Session-enforced | Yours | Yours |
| Native + Web | Same handlers | Separate glue | Separate glue |

## How it works

| Stage | You write | `dart_zig` generates or runs |
| --- | --- | --- |
| 1. Handlers | Zig functions in `zig/src/handlers.zig` | — |
| 2. Generate | `dart run dart_zig:dart_zig generate` | Typed Dart API, codecs, session factory |
| 3. Build | Dart or Flutter build | Zig library (native) or Wasm asset (Web) via build hook |
| 4. Run | Calls, streams, signals from Dart | Session owns work, cancellation, and cleanup |

Regeneration is part of the loop: edit a handler or message type in Zig,
rerun `generate`, and the Dart types update with it. See
[Updating an existing project](#updating-an-existing-project).

## Requirements

| Tool | Version |
| --- | --- |
| Dart | 3.13 or newer |
| Zig | **0.16.0** on macOS hosts and for Apple targets; **0.15.2 or 0.16.0** elsewhere, on your `PATH` |
| Flutter (optional) | 3.47 or newer, for the Flutter examples and Flutter Web support |

Check `zig version` in the same terminal used to run Dart or Flutter. Zig 0.17
is not supported. Zig 0.15.2 cannot link its `zig build` runner on current
macOS (macOS 26 / Xcode 26), so macOS hosts and Apple targets require
0.16.0 — the version check enforces this with an actionable message; see the
[platforms guide](doc/platforms.md#zig-version-support) for the tested matrix.
If you use [ZVM](https://github.com/tristanisham/zvm), select `0.16.0` and
ensure its compiler directory appears before your system Zig in `PATH`
(Zig 0.15.2 is easy to pick accidentally when a version manager defaults
to it).

Generation and new build hooks check the selected Zig version before building.
For an existing custom hook, import `package:dart_zig/build.dart` and call
`await checkZigVersion()` before `ZigBuilder.run`. Existing application hooks
are not rewritten automatically.

## Quick start

### Install and initialize

Start in a Dart package, or create one, then add the dependencies:

```sh
dart create -t console my_app
cd my_app
```

```yaml
dependencies:
  dart_zig: ^0.2.0
```

That is the only dependency the generated setup needs: the build hook is
`buildZigAsset` from `package:dart_zig/build.dart`, and generated
bindings use `dart:ffi` from the SDK. Add `ffi` yourself only if your
own code imports `package:ffi/ffi.dart`. `init` itself only adds Web
dependencies in `--webdev` mode; it never rewrites your dependency list.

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

### Define the Zig handler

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

### Call it from Dart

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

### Updating an existing project

`generate` works in place on an existing `dart_zig` project: rerun it after
changing handlers, message types, or the `dart_zig` version to refresh the
generated bindings. `init` is only for new projects and refuses to overwrite
existing scaffold files. Projects initialized with the managed build marker
(`// dart_zig: managed-api-source`) also have `zig/build.zig` and the source
selector refreshed from the installed package by generation and the build
hook, so build fixes such as Android NDK handling arrive with the dependency
update. Integration repos can also regenerate all examples
at once with `sh tool/verify_examples.sh` from this repository (see
[Development](#development)).

## Core concepts

### Sessions and calls

| Rule | Detail |
| --- | --- |
| Reuse one session | For related operations; always await `session.close()` |
| Close cancels work | Pending calls are cancelled, not awaited to success |
| Defaults first | Reach for `SessionOptions` only for limits or worker counts |
| Zig code in `zig/src/` | Generated Dart lives in `lib/src/generated/`; import `generated.dart` |
| Skip `.dart_tool/` in VCS | It holds a refreshed local copy of the Zig runtime |

See [Calls][calls-guide] for cancellation, timeouts, and session tuning.

### Generated message types

Handlers are encoded with a generated codec. The supported shapes are:

| Zig declaration | Generated Dart value |
| --- | --- |
| `bool` | `bool` |
| 8-, 16-, 32-, and 64-bit signed/unsigned integers | `int` |
| `f32`, `f64` | `double` |
| `dz.protocol.Text` | `String` |
| `[]const u8` | `Uint8List` |
| `[]const T`, `[N]T` | `List<T>` |
| `?T` | `T?`; nested or empty optionals use `Optional<T>` |
| Exhaustive named `enum` | Dart `enum` |
| Nonexhaustive named `enum` | Sealed class with `Unknown(value)` |
| Named tagged `union(enum)` | Sealed class, one variant per payload |
| `void`, `dz.protocol.Empty`, or a zero-field `struct` | `Null` (`Future<void>` results) |
| Nonempty plain Zig `struct` | Dart record with named fields |

Optional fields (`?T`) become nullable Dart values when `T` has a non-null
representation; fixed Zig arrays (`[N]T`) and dynamic slices (`[]const T`)
become Dart lists. Nested optionals and optionals of empty values use the
sealed `Optional<T>` type, where Dart nullability cannot preserve distinct
wire states. The optional presence byte is validated as `0` or `1`, and
array writes require exactly `N` elements.

Exhaustive named Zig enums and tagged unions are generated as Dart enums and
sealed classes, with their explicit numeric tags preserved. Nonexhaustive
enums generate sealed classes with an `Unknown(value)` variant that
round-trips unrecognized tags; unknown union tags are rejected because their
payload layout is unknowable.

**Restrictions**

- Anonymous (compiler-generated) enum/union types: give the type a name.
- Enum/union tag backing widths above 32 bits are rejected.
- Pointer-sized `usize`/`isize` are rejected in generated schemas.
- `i128`/`u128`/`BigInt` are not in the generated type set.

See [Message types][types-guide] for the full reference, including Web
64-bit integer limits.

### Native objects

An `objects` table in the Zig declarations generates session-owned native
objects with factories, methods, and idempotent `close()`:

- Method calls are serialized with leases, capacity is bounded independently
  of calls, and remaining objects are destroyed at session shutdown on native
  and WebAssembly.
- **Deferred (callback-based) and streaming object methods** are supported;
  closing a session while a deferred method is pending completes it as closed.
- **Object references in messages:** generated protocols can carry
  `dz.ObjectRef(T)` handles, leased on the Zig side with `acquire()`.

See [Write your Zig API][handlers-guide] and the
[native ownership example](example/native_ownership_example/README.md) for the
lifetime rules.

### Streams, signals, and callbacks

| Pattern | Zig side | Dart side | Use for |
| --- | --- | --- | --- |
| Stream | Handler iterator, credited flow | `Stream<T>` subscription | Continuous output |
| Signal | `context.emit(...)`, `context.sender(event)` | Typed events, latest state | Notifications, cached values |
| Callback | Typed callback parameter | Dart function, reply | Work that crosses both ways |

Streams end as done on cancellation or session close. Events can also be
emitted after a handler returns through an owned `context.sender(event)`
handle. Callbacks continue in Zig after the Dart reply and share the
session's cancellation and ownership rules.

See [Streams][streams-guide], [Signals and state][signals-guide], and
[Dart callbacks][callbacks-guide].

### Buffers and ownership

Binary results arrive as owned `NativeBuffer`s. Dispose them explicitly;
borrowed views depend on the buffer remaining reachable and undisposed.
Binary attachments, signal packs, and independently owned views follow the
same explicit-disposal model. See [Buffers and ownership][ownership-guide]
and [Cleanup and restart][cleanup-guide].

## Platforms

| Platform | Setup | Notes |
| --- | --- | --- |
| Native Dart | Build hook | Compiles Zig library automatically |
| Dart Web | `init --webdev` or `web/` directory | `initializeZig()` loads Wasm first |
| Flutter | Build hook (native), asset transformer (Web) | Keep session with its owner; close on dispose |
| Android | Build hook | NDK resolved automatically; arm64, armv7, x86_64 |
| Isolates | Generated `createSession()` per isolate | One session per isolate |

### Native

The build hook compiles your Zig library automatically for native Dart and
Flutter targets. No manual `zig build` step is needed in the generated setup.

Android builds need an NDK, but not any environment variable: the build looks
in `ANDROID_NDK_HOME`, `ANDROID_NDK_ROOT`, `NDK_HOME`, `ANDROID_HOME`,
`ANDROID_SDK_ROOT`, your project's `android/local.properties`, and the default
SDK location. Zig cannot supply Android libc itself, so the shared `dart_zig`
build generates a libc stub from the NDK sysroot for your application to use.

### Web and WebAssembly

`initializeZig()` is a no-op on native Dart. On Web, await it to load the Wasm
module before opening a session.

When a project has a `web/` directory, generation also produces
`web/<package_name>.wasm` and selects the Web session factory. Web execution
is cooperative on the host event loop — not a native worker pool.

For Dart web packages, `init --webdev` sets up the marker asset and build
configuration (see [Quick start](#install-and-initialize)), and the
[webdev example](example/webdev_example/README.md) exercises the experimental
`build_runner` Wasm asset builder with incremental rebuilds.

Flutter Web compiles and bundles the same Zig sources through Flutter's
asset-transformer support:

- Add a marker asset under `assets/` and configure the `dart_zig`
  transformer in `pubspec.yaml`.
- Load the resulting asset through `rootBundle` before calling
  `initializeZig`. See the
  [Flutter Web example](example/typed_signal_flutter_example/README.md).
- The transformer depfile tracks Zig sources and directories, so development
  rebuilds notice additions and removals. Directory inputs make each
  `flutter build web` recompile the Wasm asset instead of caching it.
- Requires Flutter 3.47 or newer (depfile protocol and `platforms: [web]`
  filtering); validated with 3.50.2. Native build hooks stay enabled, and
  the transformer is restricted to Web assets.

See the [Web guide][web-guide] for the full platform setup.

### Flutter

The core package has no Flutter dependency. Keep the session with its owner
widget or service, and close it during disposal. The bundled Flutter examples
require **Flutter 3.47+**. See the [Flutter guide][flutter-guide] and
[Dart and Flutter][flutter-guide] integration notes.

### Isolates

Each isolate opens its own session through the generated `createSession()`
factory. See the [Isolates guide][isolates-guide] and the
[isolate example](example/isolates_example/README.md).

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
| [Dart embedding](example/dart_embedding_example/README.md) | A Zig host embedding the Dart VM |

**Communication**

- [Streams](example/streams_example/README.md) — credited handler streams
- [Signals and state](example/signals_state_example/README.md) — notifications and cached state
- [Callbacks](example/callbacks_example/README.md) — Dart callbacks from Zig

**Resources**

- [Attachments](example/attachments_example/README.md) — binary attachments and ownership
- [Native ownership](example/native_ownership_example/README.md) — generated native objects
- [Cleanup and restart](example/lifecycle_example/README.md) — shutdown, cancellation, and restart

**Integration**

- [Diagnostics](example/diagnostics_example/README.md) — logging and runtime counters
- [In-memory transport](example/memory_transport_example/README.md) — injectable transport for tests
- [Isolates](example/isolates_example/README.md) — one session per isolate
- [Web](example/web_example/README.md) — matching native and WebAssembly calls
- [webdev](example/webdev_example/README.md) — experimental `build_runner` Wasm builder

**Flutter**

- [Fractal compute](example/fractal_flutter_example/README.md) — generated compute in Flutter
- [Particle stream](example/particle_stream_flutter_example/README.md) — streamed rendering
- [Typed signals](example/typed_signal_flutter_example/README.md) — typed events and Web assets

Run CLI examples with `dart run bin/main.dart` and Flutter examples with
`flutter run`. Each example's README includes its setup. See the
[example index](example/README.md) for the complete verification command.

## Documentation

| Topic | Guide |
| --- | --- |
| Choosing an approach | [Why dart_zig?][why-guide] |
| Setup and generated files | [Getting started][start-guide] · [Project layout][layout-guide] |
| Defining APIs | [Write your Zig API][handlers-guide] · [Message types][types-guide] |
| Calls, streams, and signals | [Calls][calls-guide] · [Streams][streams-guide] · [Signals and state][signals-guide] |
| Resource lifetimes | [Buffers and ownership][ownership-guide] · [Cleanup and restart][cleanup-guide] |
| Platform integration | [Dart and Flutter][flutter-guide] · [Web and Wasm][web-guide] · [Isolates][isolates-guide] |
| Errors | [Errors and diagnostics][errors-guide] |
| Internals | [Technical notes](doc/index.md) · [API reference](https://pub.dev/documentation/dart_zig) |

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

To also regenerate and verify all example applications — including Flutter Web
and Linux builds — run this opt-in release check with Flutter and Linux desktop
build dependencies installed:

```sh
sh tool/verify_examples.sh
```

Publishing is a separate step; see the [release checklist](doc/releasing.md).

## License

MIT. See [LICENSE](LICENSE).

[why-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/why-dart-zig.mdx
[start-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/getting-started.mdx
[layout-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/project-layout.mdx
[handlers-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/handlers-and-events.mdx
[types-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/message-types.mdx
[calls-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/calls.mdx
[streams-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/streams.mdx
[signals-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/signals-and-state.mdx
[callbacks-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/callbacks.mdx
[errors-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/errors-and-diagnostics.mdx
[ownership-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/buffers-and-ownership.mdx
[cleanup-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/cleanup-and-restart.mdx
[flutter-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/dart-and-flutter.mdx
[web-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/web-and-wasm.mdx
[isolates-guide]: https://github.com/kingwill101/dart_zig/blob/main/docs/isolates.mdx

