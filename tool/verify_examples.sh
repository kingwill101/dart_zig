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

# All standalone native examples, root tests, and both Web/Wasm runners.
sh tool/verify.sh

for project in example/*_flutter_example; do
  (
    cd "$project"
    flutter analyze
    flutter build web
    flutter build linux
  )
done
