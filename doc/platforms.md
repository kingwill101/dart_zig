# Native, Web, and in-memory consumers

[Documentation home](index.md) · [Runtime ownership](runtime.md)

## Zig version support

| Host | Targets | Supported Zig |
| --- | --- | --- |
| macOS | any (including macOS/iOS) | **0.16.0 only** |
| Linux | Linux, Windows, Android, Web | 0.15.2 or 0.16.0 |
| Windows | Linux, Windows, Web | 0.15.2 or 0.16.0 |
| Linux / Windows | macOS/iOS (cross, explicit SDK sysroot) | **0.16.0 only** |

Zig 0.15.2's `zig build` runner cannot link on current macOS
(macOS 26.6 / Xcode 26) — for any project, even a trivial one without
dart_zig code — while 0.16.0 works. `checkZigVersion` therefore
requires 0.16.0 on macOS hosts and for Apple targets, with a message
saying so instead of surfacing the opaque runner link failure;
0.15.2 remains supported where it was verified (Linux, including in
CI). Zig 0.17.x is not supported anywhere yet. Tested combinations
include macOS 26.6 + Xcode 26.6 + Zig 0.16.0 (native, iOS, and Android
cross builds) and Linux + Zig 0.15.2/0.16.0 (CI matrix).

Root cause (upstream ziglang/zig #31658/#31669, fixed for 0.16 by PR
#31673): Xcode 26.4+ SDKs list aarch64 symbols only under `arm64e-macos`
TBD targets, which 0.15.2's Mach-O linker doesn't match for
`aarch64-macos`, so the build runner fails to link with 24 undefined
libSystem symbols. There will be no 0.15.3. Workarounds for 0.15.2
exist but 0.16.0 is the supported path on macOS:

- `DEVELOPER_DIR=/dev/null zig build …` forces Zig off the SDK TBDs
  onto its bundled ones — verified for macOS targets here. In that
  mode xcrun-based SDK detection is disabled; iOS targets resolve via
  the 0.15.2 filesystem probe of standard Xcode locations or an
  explicit SDK (`-Dapple-sysroot`/`--sysroot <path>`).
- Point `DEVELOPER_DIR`/`xcode-select` at Xcode or Command Line Tools
  26.3 (pre-arm64e-TBD SDKs), or use Homebrew's zig build, which
  backported the upstream linker fix to 0.15.2.

## Android

Native Android builds are supported through the build hook. Zig does not ship
Android libc headers, so the shared `dart_zig` Zig build locates the NDK,
generates a libc stub from its sysroot, and exposes it to the application's
`build.zig` through the `dart_zig` dependency (`dependency.builder.libc_file`).
Applications only forward the `ndk` and `android-api` build options into that
dependency — the managed template and every example do exactly this, and there
is no per-project NDK script to maintain. The NDK is read from `-Dndk`,
`ANDROID_NDK_HOME`, `ANDROID_NDK_ROOT`, `NDK_HOME`, `ANDROID_HOME`,
`ANDROID_SDK_ROOT`, the project's `android/local.properties`, or the default
SDK location; the build hook resolves the same sources and passes `-Dndk`
explicitly. (Flutter already handles APK packaging; only the libc stub
is needed here, which is the part shared with projects like
`zig-android-sdk`.)

Android cross-builds require a Linux or macOS host: the shared stub
selects NDK prebuilts for `linux-x86_64` and `darwin-*` only, and fails
with guidance on Windows hosts.

`arm64-v8a`, `armeabi-v7a`, and `x86_64` are supported. Targets without 64-bit
hardware atomics, such as baseline 32-bit ARM, use 32-bit statistic counters.
Android execution was validated on a device for both 64-bit and 32-bit ARM
libraries; see the [validation record](validation.md).

## Apple platforms (macOS and iOS)

Flutter macOS and iOS builds need a Mac with Xcode installed (for
`flutter build macos` / `flutter build ios`) and Zig 0.16.0 on PATH
(see [version support](#zig-version-support); `checkZigVersion`
enforces it before
any build work).

Zig bundles macOS libc headers, so macOS targets need no SDK. The other
Darwin platforms (iOS, tvOS, watchOS, visionOS, Mac Catalyst) have no
bundled headers — even the core runtime's C sources fail without SDK
headers — so the shared `dart_zig` Zig build resolves the matching SDK
itself on macOS hosts (`xcrun --sdk … --show-sdk-path` via Zig's stdlib,
the same autodetection pattern as `zig-ios-example`) and exposes it as
`dependency.builder.sysroot`. Managed and manual builds forward an
`apple-sysroot` option into the dependency, propagate the resolved
path with `b.sysroot = sdk` before creating modules, and point modules
that `@cImport` C headers at the SDK's system include/framework paths
(see the template and examples); pin a specific SDK with
`-Dapple-sysroot=<path>`, a top-level `--sysroot <path>`, or the
`apple_sysroot` hooks user-define (useful when cross-building from a
non-macOS host that has an SDK checkout). Requesting an iOS-family
target with no SDK available fails with guidance instead of a C
compile error. Current Apple SDKs also dropped a dyld symbol that
`std.debug` references on iOS, so iOS-family libraries allow undefined
shared-library symbols at link time (`linker_allow_shlib_undefined`)
to tolerate it; it only affects stack-trace symbolication.

Mach-O dynamic libraries are linked with headerpad slack on Apple
targets (`library.headerpad_max_install_names = true` when
`target.result.os.tag.isDarwin`). Flutter's code-assets packaging
rewrites the library install name to
`@rpath/<name>.framework/<name>`, which is longer than Zig's default
`@rpath/lib<name>.dylib`; without the slack, `install_name_tool` fails
with "larger updated load commands do not fit". The managed template
sets this automatically and manual builds should too — see the examples
under `example/` for the exact two lines.

Flutter projects created with CocoaPods should be migrated to Swift
Package Manager (Flutter nudges new projects in this direction); if the
`Podfile` carries no custom logic, removing it and letting Flutter
regenerate the project is mechanical. Standard flow afterwards:

```sh
flutter pub get
flutter build macos   # or: flutter build ios
```

## One Dart package

Import `package:dart_zig/dart_zig.dart` from CLI programs, packages, isolate entry
points, or Web applications. The package has no Flutter SDK dependency.
Conditional exports select FFI on the Dart VM and JavaScript interop on Web.
`NativeSession`, calls, signals, streams, callbacks, and cleanup are shared.
Applications own their models and codecs. The historical name `NativeSession`
also represents Wasm sessions.
The raw-pointer `NativeBridge` API is VM-only.

## Start on the Web

```dart
import 'package:runtime_features_example/runtime_features_example.dart';

await initializeZig();
final session = createSession();
final api = FeatureApi(session);
try {
  print(await api.sum(const SumArgs(a: 20, b: 22)));
} finally {
  await session.close();
}
```

`initializeZig()` is a no-op on the VM. Web callers can supply `wasmBytes` instead
of a URL. Loading another module does not change existing sessions. A custom
`WebTransport` (from `package:dart_zig/web.dart`) can be supplied through `NativeSession(transport: ...)`.

Build and run the existing portable example:

```sh
cd example/runtime_features_example
sh tool/build_web.sh
dart run tool/serve_web.dart
# Visit http://localhost:8080/ and inspect the console.
```

`web/main.dart` invokes the small portable examples in `bin/main.dart`.
`web/verify.dart` runs the larger boundary validation harness.
`node tool/run_web.mjs` executes its compiled JavaScript against real WebAssembly
without a browser. This validates runtime behavior; it does not validate browser
security policy, rendering, or device behavior.

## Scheduling and ownership differences

| Concern | Dart VM | Web/Wasm |
| --- | --- | --- |
| Zig execution | Configurable native workers | Cooperative main-event-loop pump |
| Paused streams | Continuations release workers | Continuations await credits |
| Native callbacks | Dart port notification through `dart_api_dl` | Event-loop delivery through JS interop |
| Owned output | Reference-counted native buffer lease | Copy out of Wasm, then shared Dart leases |
| Long work | Check cancellation in native loops | Split work into short continuations to avoid blocking the host |
| Cleanup | Stop and join workers/producers | Stop pump and release runtime allocations |
| 64-bit `int` fields | Signed 64-bit representation | Exact integers only, within ±(2^53−1); unsigned values nonnegative |
| 128-bit fields | `BigInt`, exact | `BigInt`, exact |

Web handlers cannot synchronously wait for output capacity. They must fit their
emissions within the configured queue budget per invocation, or use continuations.
Native handlers follow the same rule. Terminal frames can wait in a bounded
pending queue without occupying a worker. On native, that queue has one
additional `maxBytes` byte budget; extra nonterminal emissions return `Full`
when its count or byte budget is exhausted. If a terminal frame also cannot
fit, the native runtime stops instead of growing its output without bound.
An overflowing call reports a failure after queued output drains. One-way handler
failures appear on `signalErrors` when diagnostic capacity is available. Web does
not yet move Wasm execution to a dedicated worker, and `workers` does not add Web
threads. Browser tab suspension can delay callbacks and deadlines.

Treat all shared views as read-only. Web Wasm memory growth cannot detach buffers
already returned to Dart because the boundary copy has completed first. Disposing
a `NativeBuffer` releases its lease; other retained leases remain usable.

## In-memory applications

`MemoryTransport(handler: ...)` implements the same
session boundary with bounded queues, cancellation, credited streams, callbacks,
and caller-supplied behavior. It is useful for fakes and previews. It does not
execute Zig and does not implement application-specific synchronous functions.
The existing toolkit executable contains a generated-facade example using it.

## Isolates and native assets

Run `dart run demo/isolates.dart` from `example/runtime_features_example` for
independent sessions in two Dart isolates.
Each isolate owns its session and callback registrations. Send ordinary Dart
messages between isolates; do not pass runtime pointers or object handles.

The standalone projects under `example/` each compile their own Zig asset
through a build hook and import the shared Zig module through `build.zig.zon`.
The [focused examples](../README.md#run-the-examples) show individual features;
the runtime feature example exercises them together.

Cross-compilation proves a target builds, not that it runs on the target device.
See the [acceptance ledger](gap-implementation.md) for current evidence.
