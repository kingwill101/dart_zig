import 'dart:io';

const _supportedVersions = ['0.15.2', '0.16.0'];

/// Checks the compiler selected by PATH without changing the toolchain.
///
/// Set [appleTarget] when the build runs for an Apple target OS: Zig
/// 0.15.2 cannot link its `zig build` runner on current macOS
/// (macOS 26 / Xcode 26), so those builds require Zig 0.16.0. When
/// omitted, it defaults to whether this process runs on a macOS host,
/// which is where the broken runner would be linked.
Future<String> checkZigVersion({bool? appleTarget}) async {
  final ProcessResult result;
  try {
    result = await Process.run('zig', ['version']);
  } on ProcessException catch (error) {
    throw StateError(
      'Cannot run "zig version": ${error.message}. '
      'Install Zig ${_supportedVersions.join(' or ')} and put it on PATH.',
    );
  }
  if (result.exitCode != 0) {
    throw StateError(
      '"zig version" failed (exit ${result.exitCode}): '
      '${result.stderr.toString().trim()}. '
      'dart_zig supports Zig ${_supportedVersions.join(' or ')}.',
    );
  }
  return validateZigVersion(
    result.stdout.toString(),
    appleTarget: appleTarget ?? Platform.isMacOS,
  );
}

/// Kept separate from process execution so the compatibility rule is testable.
///
/// With [appleTarget], only Zig 0.16.0 is accepted (see [checkZigVersion]).
String validateZigVersion(String output, {bool appleTarget = false}) {
  final version = output.trim();
  if (appleTarget && version != '0.16.0') {
    throw StateError(
      'Unsupported Zig version "$version" for Apple builds. '
      'Zig 0.15.2 cannot link the `zig build` runner on current macOS '
      '(macOS 26 / Xcode 26), so macOS hosts and Apple targets require '
      'Zig 0.16.0. Select Zig 0.16.0 on PATH and verify with "zig version". '
      'For direct `zig build` invocations outside dart_zig, '
      'DEVELOPER_DIR=/dev/null forces Zig 0.15.2 onto its bundled '
      'libSystem stubs (see the platforms guide).',
    );
  }
  if (!_supportedVersions.contains(version)) {
    throw StateError(
      'Unsupported Zig version "${version.isEmpty ? '(empty output)' : version}". '
      'dart_zig supports Zig ${_supportedVersions.join(' or ')}. '
      'Select a supported compiler on PATH and verify with "zig version".',
    );
  }
  return version;
}
