#!/bin/sh
set -eu
cd "$(dirname "$0")"
dart pub get
dart run dart_zig:dart_zig generate
dart format lib bin hook
dart analyze lib bin hook
dart --enable-vm-service=0 run bin/native.dart
mkdir -p build
dart compile js bin/web.dart -o build/checks.js
node run_web.mjs
