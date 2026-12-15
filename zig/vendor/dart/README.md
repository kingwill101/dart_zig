# Dart dynamic API sources

These headers and `dart_api_dl.c` retain the Dart project's copyright notices.
`LICENSE` contains the Dart SDK BSD license.

The complete set is copied byte-for-byte from official Dart SDK commit
[`72b56e4063246299e16d594def35b16a17350bcb`](https://github.com/dart-lang/sdk/tree/72b56e4063246299e16d594def35b16a17350bcb/runtime/include),
the `main` HEAD when this update was pulled. `provenance.json` records the
revision and the checksum of every file.
The dynamic API version (2.8) is an ABI version, not an SDK release number.

They are shipped with `dart_zig` so consumer builds do not rely on a sibling
example or a separate Dart SDK source checkout. Update the headers, internal header,
version header, and C implementation together from one Dart SDK snapshot.

Run `python3 tool/check_dart_api.py` from the repository root to check local
integrity, or add `--upstream` to verify the immutable official source as well.
For an update, select an official immutable SDK revision, review and replace the
whole set and license together, and update the manifest hashes. Never record a
revision based only on the API version macros. Validate native builds and
lifecycle checks on the minimum supported Dart SDK before shipping the update.
