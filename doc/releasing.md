# Releasing dart_zig

The first release is `0.1.0-alpha.1`. Keep examples unpublished. Release the root
package only; the Zig runtime sources and vendored Dart API headers are part of
the package, while build outputs and documentation-site sources are excluded.

## Validate

Use Dart 3.13 or later and a supported Zig version (0.15.2 or 0.16.0).
GitHub CI runs subsystem tests through `sh tool/verify.sh`; example application
checks below are a separate, opt-in release check, not part of Actions.

1. Run `sh tool/verify_examples.sh`. It resolves dependencies, regenerates every
   example, runs the root/native/Web checks, and analyzes and builds all three
   Flutter examples for Web and Linux. It requires Flutter, Node, and Linux
   desktop build dependencies in addition to Dart and Zig.
2. Run `dart format --output=none --set-exit-if-changed bin lib tool test example`.
3. Review the generated diffs and smoke-test interactive Flutter behavior.
   Builds do not establish UI correctness or validate other platform targets.
4. Run `dart pub publish --dry-run` and inspect the package contents.
5. Commit the reviewed changes, then repeat the dry run from a clean checkout.
   A dirty checkout produces a publication warning; do not suppress unexpected
   validation warnings.

The version in `pubspec.yaml` and the first heading in `CHANGELOG.md` must match.
The repository's examples use path dependencies deliberately; consumers use the
hosted alpha version shown in the README.

## Publish

Publishing a package version is irreversible. Obtain explicit release approval
before publishing or pushing a release tag.

For the first publication, an authorized maintainer should authenticate with
pub.dev and run `dart pub publish` from the clean root checkout, reviewing its
confirmation prompt. Do not put credentials in the repository.

For subsequent automated releases, configure the package's pub.dev automated
publishing settings for `kingwill101/dart_zig`, workflow `publish.yaml`, and the
`v` tag prefix. The workflow recognizes stable and prerelease tags, such as
`v0.1.0-alpha.1`. Push a tag only after its exact commit has passed CI and release
approval has been given. Do not publish the same version manually and through
the tag workflow.

After publication, verify a fresh consumer can resolve the hosted version,
initialize its Zig project, and execute the generated API.
