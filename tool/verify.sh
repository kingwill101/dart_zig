#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
python3 tool/check_dart_api.py
dart analyze lib bin tool test
dart test
zig build --build-file zig/build.zig
zig build --build-file zig/build.zig test
sh test/fixtures/runtime/verify.sh
