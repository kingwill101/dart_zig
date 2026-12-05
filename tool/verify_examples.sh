#!/bin/sh
# Release-preparation check for every example, including generated bindings.
# Requires Dart, Flutter with Linux desktop tooling, Node, and Zig 0.15.2/0.16.0.
set -eu
cd "$(dirname "$0")/.."

dart pub get
for project in example/*; do
  [ -f "$project/pubspec.yaml" ] || continue
  (
    cd "$project"
    case "$project" in
      *_flutter_example) flutter pub get ;;
      *) dart pub get ;;
    esac
    case "$project" in
      */minimal_example)
        dart run native_toolchain_zig:zig bindings \
          --zig-dir zig --root-source-file src/exports.zig \
          --output lib/src/ffi.g.dart \
          --asset-id package:minimal_example/minimal_example.dart
        ;;
      *) dart run dart_zig:dart_zig generate ;;
    esac
  )
done

# The FFI/backend generators do not all format their own output.
dart format example

# Subsystem checks shared with CI. Example application checks remain opt-in.
sh tool/verify.sh

(
  cd example/minimal_example
  dart analyze lib bin hook
  zig build --build-file zig/build.zig
  dart run bin/main.dart
)
(
  cd example/runtime_features_example
  dart analyze lib bin demo hook tool web
  zig build --build-file zig/build.zig
  dart run bin/main.dart
  dart run demo/toolkit.dart
  dart run demo/isolates.dart
  dart run demo/native_lifecycle.dart
  dart run demo/backend_injection.dart
  sh tool/build_web.sh
  node tool/run_web.mjs
)
(
  cd example/native_requests_example
  dart analyze lib bin hook
  zig build --build-file zig/build.zig
  dart run bin/main.dart
  dart run bin/stress.dart
)
for name in calls streams signals_state attachments callbacks native_ownership lifecycle diagnostics memory_transport isolates web; do
  (
    cd "example/${name}_example"
    dart analyze lib bin hook
    zig build --build-file zig/build.zig
    dart run bin/main.dart
  )
done
(
  cd example/web_example
  dart analyze web tool
  sh tool/build_web.sh
  node tool/run_web.mjs
)

for project in example/*_flutter_example; do
  (
    cd "$project"
    flutter analyze
    flutter build web
    flutter build linux
  )
done
