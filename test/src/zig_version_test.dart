import 'dart:io';

import 'package:dart_zig/src/zig_version.dart';
import 'package:test/test.dart';

void main() {
  test('PATH-selected unsupported compiler fails before subsequent work', () async {
    final directory = await Directory.systemTemp.createTemp('zig_version_');
    addTearDown(() => directory.delete(recursive: true));
    final executable = File('${directory.path}/zig')
      ..writeAsStringSync("#!/bin/sh\nprintf '0.17.1\\n'\n");
    final chmod = await Process.run('chmod', ['+x', executable.path]);
    expect(chmod.exitCode, 0);
    File('${directory.path}/pubspec.yaml')
        .writeAsStringSync('name: version_probe\n');
    final result = await Process.run(
      Platform.resolvedExecutable,
      [
        '--packages=${Directory.current.absolute.path}/.dart_tool/package_config.json',
        '${Directory.current.absolute.path}/bin/dart_zig.dart',
        'generate',
      ],
      workingDirectory: directory.path,
      environment: {
        'PATH': '${directory.path}:${Platform.environment['PATH'] ?? ''}',
      },
    );
    expect(result.exitCode, 1);
    expect(result.stderr, contains('Unsupported Zig version "0.17.1"'));
    // On macOS hosts the Apple guidance replaces the generic list.
    expect(
      result.stderr,
      anyOf(contains('0.15.2 or 0.16.0'), contains('require Zig 0.16.0')),
    );
    expect(Directory('${directory.path}/lib').existsSync(), isFalse);
  }, skip: Platform.isWindows ? 'POSIX PATH shim' : false);

  test('accepts supported releases and trims command output', () {
    expect(validateZigVersion('0.15.2\n'), '0.15.2');
    expect(validateZigVersion(' 0.16.0\r\n'), '0.16.0');
  });

  test('Apple targets require Zig 0.16.0', () {
    expect(
      () => validateZigVersion('0.15.2', appleTarget: true),
      throwsA(
        isA<StateError>()
            .having(
              (error) => error.message,
              'detected version',
              contains('"0.15.2"'),
            )
            .having(
              (error) => error.message,
              'required version',
              contains('require Zig 0.16.0'),
            ),
      ),
    );
    expect(validateZigVersion('0.16.0', appleTarget: true), '0.16.0');
    // Unsupported versions on Apple targets get the Apple guidance too,
    // not the generic supported-versions list.
    expect(
      () => validateZigVersion('0.17.1', appleTarget: true),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'required version',
          allOf(contains('for Apple builds'), contains('require Zig 0.16.0')),
        ),
      ),
    );
    // Non-Apple builds keep accepting 0.15.2.
    expect(validateZigVersion('0.15.2'), '0.15.2');
    expect(validateZigVersion('0.15.2', appleTarget: false), '0.15.2');
  });

  for (final version in [
    '0.17.1',
    '0.15.1',
    '0.15.3',
    '0.16.1',
    '0.16.0-dev.1',
    '',
    'not a version',
  ]) {
    test('rejects unsupported or malformed version: $version', () {
      expect(
        () => validateZigVersion(version),
        throwsA(
          isA<StateError>()
              .having(
                (error) => error.message,
                'detected version',
                contains(version.isEmpty ? '(empty output)' : version),
              )
              .having(
                (error) => error.message,
                'supported versions',
                contains('0.15.2 or 0.16.0'),
              )
              .having(
                (error) => error.message,
                'selection guidance',
                contains('PATH'),
              ),
        ),
      );
    });
  }
}
