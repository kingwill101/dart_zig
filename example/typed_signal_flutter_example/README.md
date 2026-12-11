# Typed Zig signal in Flutter

This example mirrors the small `MyMessage` signal pattern: a Zig handler emits
`MyMessage { currentNumber, otherBool }`, and a Flutter `StreamBuilder` displays
the latest message. Press **Send from Zig** to call the generated `publish`
route. The Zig handler then emits the typed signal to the same session.

The event and message type live in `zig/src/handlers.zig`. Flutter imports
`lib/src/generated/generated.dart` for `ZigApi`, `createSession`, and the
runtime API. The generated endpoint and codecs live beside that entrypoint.
Flutter listens to `_api.myMessage.values`, which exposes plain message records
and manages the underlying signal packs for the listener. The session closes
when the page is disposed.

## Native Flutter

Install Flutter and Zig 0.15.2 or 0.16.0. From this directory:

```sh
flutter pub get
dart run dart_zig:dart_zig generate
flutter run -d linux
```

Choose another available native device with `flutter devices`. Existing
`hook/build.dart` continues to build native Zig assets.

## Flutter Web + Zig Wasm

This example also uses Flutter's supported asset-transformer mechanism. It
declares Flutter `>=3.47.0` (the minimum version for depfile support and
Web-only asset filtering) and requires Zig 0.15.2 on `PATH`:

```sh
flutter pub get
flutter run -d chrome
flutter build web
```

`assets/typed_signal_flutter_example.wasm.asset` names the Zig project. The
`transformers` entry in `pubspec.yaml` invokes `dart_zig` during Flutter asset
processing, and the application loads the transformed bytes through
`rootBundle` before initializing the runtime. No separate copy script or
`build_runner` command is involved.

The transformer emits Flutter's depfile with every app and SDK Zig source file
and every containing directory. Flutter Web development asset invalidation
observes directory changes as well as file edits. Flutter's assemble file store
marks directory depfile inputs dirty on each asset assembly, so `flutter build
web` recompiles Wasm each time instead of caching it incrementally. URL-based
Zig dependencies, symlinked sources, and dependencies outside the app Zig
directory and `dart_zig`'s SDK source tree are rejected rather than treated as
tracked.

Flutter's development asset transformer can re-transform the Wasm asset when
tracked inputs change. The running Zig Wasm instance is initialized once at app
startup and is not replaced in place; live replacement is not implemented.
`flutter build web` was validated with Flutter 3.50.2. The release bundle was
served locally in headless Chromium; clicking **Send from Zig** rendered
`currentNumber: 7` and `otherBool: true`. Changing the imported Zig helper to
return false for 7, rebuilding, and reloading rendered `otherBool: false`;
restoring the helper and rebuilding returned the UI to `true`. `flutter run -d
chrome` itself still timed out waiting for Flutter's debug-service connection,
so debug-mode dev-server behavior was not verified.

The asset entry is restricted to Web with `platforms: [web]`; native builds do
not invoke the Wasm transformer or bundle the Wasm asset. `flutter build linux`
validated native asset filtering and produced the existing Zig shared library;
the native app was not launched in this prototype. The native build hook is
unchanged, and `main` calls `initializeZig()` without loading Web bytes off Web.

## Follow the signal

`zig/src/handlers.zig` declares `MyMessage` and the `myMessage` signal. Its
`publish` handler emits a message with the supplied number and a boolean
derived from whether that number is odd. Generation creates `ZigApi.publish`,
`ZigApi.myMessage`, and the message codec. `lib/main.dart` initializes Zig,
opens a session, and calls `publish` when the button is pressed. The
`StreamBuilder` listens to the `.values` stream and displays each received
record. The page closes its session when removed.

After changing the Zig handler or event declarations, run
`dart run dart_zig:dart_zig generate`. That command refreshes the typed API and
native session factory; Flutter's asset transformer rebuilds the web Wasm during
`flutter run` or `flutter build web`.
