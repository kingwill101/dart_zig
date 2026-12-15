#!/bin/sh
# Fetches the prebuilt shared Dart VM used by this example (Linux x64).
set -eu
cd "$(dirname "$0")/.."

version=0.2.0
url="https://github.com/fuzzybinary/dart_shared_library/releases/download/$version/lib-linux.zip"
sha256=72c6d0096172e946b7b0e0df7d36981af6fd337aa31e6ce1497819f9a44aad3c

dest=.dart_tool/dart_dll
if [ -f "$dest/bin/libdart_dll.so" ]; then
  echo "$dest already populated"
  exit 0
fi

mkdir -p "$dest"
archive=.dart_tool/dart_dll-linux.zip
curl -fsSL -o "$archive" "$url"
echo "$sha256  $archive" | sha256sum -c -
unzip -o -q "$archive" -d "$dest"
rm -f "$archive"
echo "Extracted the shared Dart VM into $dest"
