## 0.3.0

- Fix Flutter macOS/iOS builds for managed projects: the generated
  `zig/build.zig` template now sets `headerpad_max_install_names` on
  Darwin targets, reserving Mach-O slack for Flutter's code-assets
  install-name rewrite (`@rpath/<name>.framework/<name>`). Existing
  managed projects pick the fix up automatically on the next
  generation or build-hook run through `refreshManagedBuild` — no
  manual edit needed (and manual edits were previously reverted).
  The checked-in example and runtime-fixture builds carry the same
  Darwin block, as should any application-owned manual build.
- Document Apple prerequisites and the managed/manual headerpad rule
  in the platform guides.
- Simplify new-project setup around Dart hooks user-defines:
  - The handler source is now configured canonically as
    `hooks.user_defines.<package>.source` in pubspec.yaml (the standard
    hooks mechanism, read in build hooks via `input.userDefines`). The
    legacy top-level `dart_zig.source` key still works; configuring both
    to different values is an error.
  - New `buildZigAsset` helper in `package:dart_zig/build.dart` is the
    whole generated build hook (version check, source preparation,
    user-defines/Android arguments, `ZigBuilder`). Generated hooks are
    now three lines, and consumer pubspecs no longer need direct
    `hooks`, `logging`, or `native_toolchain_zig` dependencies for the
    hook — `dart_zig` alone (plus `ffi` only if your own code imports
    it) is enough. Older hand-written hooks keep working: managed
    `zig/build.zig` refreshes accept an optional `-Dapi-source` from
    new hooks and fall back to the generated selector otherwise.
  - Session examples and the runtime fixture use the new hook and list
    only the dependencies they actually import (the minimal example
    remains the direct-FFI path on `ZigBuilder`).
- Gate Zig versions per platform: macOS hosts and Apple targets now
  require Zig 0.16.0 (0.15.2 passes the old version-only check but its
  `zig build` runner cannot link on current macOS/Xcode 26, for any
  project). `checkZigVersion(appleTarget: ...)` fails early with an
  actionable message in build hooks, the CLI, and the Wasm builder,
  and generated build hooks carry a header comment stating the
  requirement. 0.15.2 remains supported on Linux/Windows for
  non-Apple targets.
  The tested support matrix is documented in the platforms guide.
- Unify Android and Apple platform handling in the shared Zig build:
  - Android: every checked-in build now forwards the `ndk`/`android-api`
    options to the shared `dart_zig` dependency and uses its generated
    libc stub. The fractal Flutter example's duplicated ~170-line NDK
    script is deleted; manual builds need no per-project NDK code.
  - Apple: the shared build autodetects the SDK sysroot on macOS hosts
    via `xcrun` (Zig stdlib) for iOS-family targets, which previously
    failed to compile at all (`inttypes.h` not found), and exposes it
    as `dependency.builder.sysroot` for application modules to consume.
    Pin an SDK with `-Dapple-sysroot`, `--sysroot`, or the
    `apple_sysroot` hooks user-define. iOS-family libraries also
    tolerate the dyld symbol current SDKs removed from `std.debug`'s
    references at link time.
  - Manual builds that adopt `buildZigAsset` must declare the
    `api-source`, `ndk`, `android-api`, and `apple-sysroot` options in
    their `zig/build.zig` (the hook passes them, and Zig 0.16 rejects
    undeclared `-D` options) and resolve the Android libc stub via
    `dependency.path(libc_file)` instead of `b.path(libc_file)` (the
    shared build now exposes the stub relative to its package root).
    Managed builds receive both changes by template refresh.

## 0.2.1

- Update the vendored Dart SDK headers to `main` commit `72b56e4`, including
  the dynamic API at version 2.8. The runtime still requires only
  `Dart_PostInteger_DL`, so older Dart VMs keep working.
- Return no Android extra arguments when a build produces no code assets.
- Add a Dart embedding example: a Zig host that starts a prebuilt shared
  Dart VM, loads a Dart script, and calls Dart functions through the
  embedding API.

## 0.2.0

- Build native assets for Android. The shared Zig build resolves the NDK from
  `-Dndk`, `ANDROID_NDK_HOME`, `ANDROID_NDK_ROOT`, `NDK_HOME`, `ANDROID_HOME`,
  `ANDROID_SDK_ROOT`, the project's `android/local.properties`, or the default
  SDK location, and generates the libc stub Zig needs from the NDK sysroot.
  Applications receive it through the `dart_zig` dependency's build, so
  consumer build scripts only call `library.setLibCFile(...)`.
- Support the Android `arm64-v8a`, `armeabi-v7a`, and `x86_64` targets. A fresh
  Flutter project built, installed, and ran its generated handler on an
  Android device with both 64-bit and 32-bit ARM libraries.
- Use 32-bit statistic counters on targets without 64-bit atomics, such as
  baseline 32-bit ARM.
- Refresh managed `zig/build.zig` from the installed package during
  `generate` and the build hook, alongside the managed API source selector.
  Builds without the managed marker are left untouched.
- Resolve the Android NDK in the build hook from the same sources as the Zig
  build, and accept `ANDROID_NDK_ROOT` and `NDK_HOME`.

## 0.1.0

- First stable 0.1.0 release, promoting `0.1.0-alpha.4`.
- Typed asynchronous Zig calls, streams, signals, and Dart callbacks from one
  generated API, with generated message types covering scalars, text, bytes,
  dynamic slices, fixed arrays, records, optionals (including the sealed
  `Optional<T>`), exhaustive and nonexhaustive enums, and tagged unions.
- Session-owned native objects with generated factories, methods, and disposal,
  including deferred (callback-based) and streaming methods and native-object
  references (`dz.ObjectRef(T)`) in generated messages.
- The same Zig handlers run natively and as WebAssembly in Dart and Flutter,
  with explicit ownership for buffers, attachments, and native results.
- Rewritten README with a table of contents, quick start, and platform guides.

## 0.1.0-alpha.4

- Generate dynamic `[]const T` slices as Dart lists, nested optionals and
  optionals of empty values as the sealed `Optional<T>`, and nonexhaustive
  Zig enums as sealed classes with an `Unknown(value)` variant that
  round-trips unrecognized tags.
- Support callback/deferred and streaming native-object methods, and pass
  native-object references through generated messages as `dz.ObjectRef(T)`
  handles leased with `acquire()` on the Zig side.
- Record an item-6 transport investigation (sustained load, latency,
  allocation-failure injection, finalizer race, credit policies) confirming
  the production wake-and-poll transport stays unchanged.
- Add an experimental build_runner Wasm asset builder and a webdev consumer
  example, with tracked Zig/SDK inputs and cached Wasm outputs.

- Fail early in generated/example build hooks and binding generation when PATH
  selects an unsupported Zig version, with supported-version guidance.
- Add an opt-in native external typed-data benchmark with recorded bounded-burst
  observations, explicit finalizer accounting, and failed-post/shutdown checks.
  Keep the production wake-and-poll transport unchanged.
- Generate reusable Dart enums and sealed tagged-union variants from named Zig
  types, preserving signed/sparse numeric tags and rejecting unknown tags and
  declaration collisions. Support composition with records, optionals and arrays.
- Generate session-owned native-object factories, methods, and idempotent
  `close()` from an `objects` table. Bound object capacity independently of
  calls, serialize methods with leases, and destroy remaining objects at
  session shutdown on native and Wasm.
- Reject pointer-sized `usize`/`isize` in generated message schemas, including
  ordinary handlers, to prevent host/Wasm wire-width mismatches.
- Add owned `context.sender(event)` / `dz.EventSender(Message)` handles for
  producers that outlive a handler, with explicit retain/release, bounded
  admission, and safe detachment on session shutdown. Web hosts can notify the
  existing pump after custom exports through `WebTransport.notifyWork()`.
- Generate operation-scoped Dart callback parameters for typed Zig handlers.
  `dz.Callback(Input, Output)` and `dz.Deferred(Result)` support forwarding,
  typed continuations, and chaining without application-written dispatch.
- Release deferred state on success, failure, cancellation, and shutdown; reject
  borrowed pointers/slices in continuation state.
- Guard callback registration rollback, cancelled-batch delivery, and errors
  whose descriptions throw.
- Generate optional message values and fixed-size arrays with checked nullable
  presence tags and exact-length Dart encoding; nested optionals and empty-value
  optionals remain unsupported.

## 0.1.0-alpha.3

- Refresh the README quick start with positional handlers and clarify Zig version
  selection and verification commands.
- Migrate Flutter examples to `material_ui` and declare Flutter 3.47+ support.
- Replace CI example application runs with direct Dart, Zig, native VM, and Wasm
  subsystem tests. Keep full example verification as an opt-in release check.

## 0.1.0-alpha.2

- Refresh the examples for the current APIs and add `tool/verify_examples.sh`
  to regenerate every example and verify native, Web/Wasm, and Flutter builds.
- Select a typed API module with `dart_zig.source` in `pubspec.yaml`; newly
  initialized native/Web builds share that selection with generation.
- Exclude public Zig helpers with `dart_zig_options.exclude`, consistently
  across metadata generation and runtime dispatch.
- Simplify Zig authoring with zero-input and context-only handlers, plain return
  values, typed `dz.events.define` declarations, and `context.emit(event, value)`.
  Use `context.emitWithAttachment` when an event includes binary data.
  Existing explicit empty requests, error returns, and event specifications remain supported.
- Support handlers with multiple inputs as positional request records exposed to
  Dart by stable names such as `arg0` and `arg1`; Zig reflection does not expose
  parameter names. Single request-struct handlers retain their existing API.
- Add `SignalEndpoint.values` for decoded metadata with automatic pack disposal.
- Document the Zig authoring contract and report unsupported message field paths.
- Add `NativeBuffer.asOwnedView()` for shared byte views that remain valid after
  the originating buffer and session close. Native views retain a reference
  released by the typed-list finalizer; borrowed `view` behavior is unchanged.
- **Breaking:** regenerate every application's bindings when upgrading, including
  bridge-only applications. `RuntimeBindings` now requires
  `bufferFinalizerFunction`; older generated adapters will not compile.
- Verify vendored Dart API checksums against a recorded immutable SDK snapshot.
- Exercise closed-port and receiving-isolate-exit cleanup with the real Dart VM.
- Make external-producer bridge shutdown safe against reentrant close calls.
- Reorganize the README and document native-thread integration and ownership.

## 0.1.0-alpha.1

Initial alpha release. APIs and generated bindings may change before a stable
release. Requires Dart 3.13 and Zig 0.15.2 or 0.16.0.

- Use hosted `native_toolchain_zig: ^0.3.0` instead of the Git fork.
- Group advanced session limits in `SessionOptions`. Generated `createSession`
  accepts `options` and `onDiagnostic`; custom transports use `NativeSession`
  directly, and external producer shutdown can register with `session.cleanup`.
- Keep repeated and reentrant session shutdown on a single close future.
- Initialize portable Zig dependencies through a project-local source cache,
  refreshed from the resolved Dart package during generation and native builds.
- Generate typed Dart calls, streams, signals, and state endpoints from Zig
  handlers and message declarations.
- Run native work through sessions with worker queues, cooperative cancellation,
  deadlines, callbacks, and diagnostics.
- Manage binary attachments, owned native buffers, native handles, and cleanup.
- Use the generated session API on native Dart, Flutter, and WebAssembly.
- Initialize application Zig builds and Dart build hooks with the `dart_zig`
  command-line tool.
