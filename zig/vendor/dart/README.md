# Dart dynamic API sources

These headers and `dart_api_dl.c` retain the Dart project's copyright notices.
`LICENSE` contains the Dart SDK BSD license.

The original copy revision was not recorded. The complete set has now been
verified against official Dart SDK commit
[`78f5cb305e571f7d207c616bded56f81dcbe0c63`](https://github.com/dart-lang/sdk/tree/78f5cb305e571f7d207c616bded56f81dcbe0c63/runtime/include).
All files match byte-for-byte except `dart_api.h`, where the local copy removed
one trailing space. `provenance.json` records both checksums for that file.
The dynamic API version (2.6) is an ABI version, not an SDK release number.

They are shipped with `dart_zig` so consumer builds do not rely on a sibling
example or a separate Dart SDK source checkout. Update the headers, internal header,
version header, and C implementation together from one Dart SDK snapshot.

Run `python3 tool/check_dart_api.py` from the repository root to check local
integrity, or add `--upstream` to verify the immutable official source as well.
For an update, select an official immutable SDK revision, review and replace the
whole set and license together, and update the manifest hashes. Never record a
revision based only on the API version macros. Validate native builds and
lifecycle checks on the minimum supported Dart SDK before shipping the update.
