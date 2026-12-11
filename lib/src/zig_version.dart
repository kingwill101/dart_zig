import 'dart:io';

const _supportedVersions = ['0.15.2', '0.16.0'];

/// Checks the compiler selected by PATH without changing the toolchain.
Future<String> checkZigVersion() async {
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
  return validateZigVersion(result.stdout.toString());
}

/// Kept separate from process execution so the compatibility rule is testable.
String validateZigVersion(String output) {
  final version = output.trim();
  if (!_supportedVersions.contains(version)) {
    throw StateError(
      'Unsupported Zig version "${version.isEmpty ? '(empty output)' : version}". '
      'dart_zig supports Zig ${_supportedVersions.join(' or ')}. '
      'Select a supported compiler on PATH and verify with "zig version".',
    );
  }
  return version;
}
