import 'dart:io';

import 'package:dart_zig/src/flutter/wasm_transformer.dart';
import 'package:test/test.dart';

void main() {
  test(
    'rejects markers that do not name a safe project-relative Zig folder',
    () async {
      final project = await Directory.systemTemp.createTemp('dart_zig_marker_');
      addTearDown(() => project.delete(recursive: true));
      final input = File('${project.path}/input.asset')
        ..writeAsStringSync('zig_directory: ../outside\n');
      final output = File('${project.path}/output.asset');

      await expectLater(
        transformZigWasm([
          '--input=${input.path}',
          '--output=${output.path}',
          '--name=sample',
        ], workingDirectory: project),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('project-relative'),
          ),
        ),
      );
    },
  );

  test(
    'rejects an invalid name before touching an existing SDK mirror',
    () async {
      final project = await Directory.systemTemp.createTemp('dart_zig_name_');
      addTearDown(() => project.delete(recursive: true));
      final marker = File('${project.path}/marker.asset')
        ..writeAsStringSync('zig_directory: zig\n');
      final output = File('${project.path}/output.asset');
      final sentinel = File('${project.path}/.dart_tool/dart_zig/zig/sentinel')
        ..createSync(recursive: true);
      sentinel.writeAsStringSync('preserve');

      await expectLater(
        transformZigWasm([
          '--input=${marker.path}',
          '--output=${output.path}',
          '--name=../invalid',
        ], workingDirectory: project),
        throwsA(isA<FormatException>()),
      );

      expect(await sentinel.readAsString(), 'preserve');
      expect(await output.exists(), isFalse);
    },
  );

  test('rejects Windows drive paths in Zig markers', () async {
    final project = await Directory.systemTemp.createTemp('dart_zig_drive_');
    addTearDown(() => project.delete(recursive: true));
    final marker = File('${project.path}/marker.asset')
      ..writeAsStringSync('zig_directory: D:/outside\n');

    await expectLater(
      transformZigWasm([
        '--input=${marker.path}',
        '--output=${project.path}/output.asset',
        '--name=sample',
      ], workingDirectory: project),
      throwsA(isA<FormatException>()),
    );
    expect(Directory('${project.path}/.dart_tool').existsSync(), isFalse);
  });

  test(
    'rejects a symlinked Zig project root before writing SDK files',
    () async {
      final project = await Directory.systemTemp.createTemp('dart_zig_link_');
      final outside = await Directory.systemTemp.createTemp(
        'dart_zig_outside_',
      );
      addTearDown(() => project.delete(recursive: true));
      addTearDown(() => outside.delete(recursive: true));
      await Link('${project.path}/zig').create(outside.path);
      final marker = File('${project.path}/marker.asset')
        ..writeAsStringSync('zig_directory: zig\n');

      await expectLater(
        transformZigWasm([
          '--input=${marker.path}',
          '--output=${project.path}/output.asset',
          '--name=sample',
        ], workingDirectory: project),
        throwsA(isA<StateError>()),
      );
      expect(Directory('${project.path}/.dart_tool').existsSync(), isFalse);
    },
  );

  test('rejects duplicate transformer options', () async {
    final project = await Directory.systemTemp.createTemp(
      'dart_zig_duplicate_option_',
    );
    addTearDown(() => project.delete(recursive: true));

    await expectLater(
      transformZigWasm([
        '--input=${project.path}/one',
        '--input=${project.path}/two',
        '--output=${project.path}/out',
        '--name=sample',
      ], workingDirectory: project),
      throwsA(isA<FormatException>()),
    );
    expect(Directory('${project.path}/.dart_tool').existsSync(), isFalse);
  });
}
