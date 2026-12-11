import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dart_zig/src/flutter/wasm_transformer.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test(
    'builds Wasm from the standard generated SDK mirror dependency',
    () async {
      final packageUri = await Isolate.resolvePackageUri(
        Uri.parse('package:dart_zig/dart_zig.dart'),
      );
      expect(packageUri, isNotNull);
      final packageRoot = Directory.fromUri(packageUri!.resolve('../'));
      final example = Directory(
        p.join(packageRoot.path, 'example/typed_signal_flutter_example'),
      );
      final project = await Directory.systemTemp.createTemp(
        'dart_zig_flutter_transform_',
      );
      addTearDown(() => project.delete(recursive: true));

      await _copyDirectory(
        Directory(p.join(example.path, 'zig')),
        Directory(p.join(project.path, 'zig')),
      );
      final packageConfig = File(
        p.join(project.path, '.dart_tool/package_config.json'),
      )..createSync(recursive: true);
      packageConfig.writeAsStringSync(
        jsonEncode({
          'configVersion': 2,
          'packages': [
            {
              'name': 'dart_zig',
              'rootUri': Uri.directory(packageRoot.path).toString(),
              'packageUri': 'lib/',
              'languageVersion': '3.13',
            },
          ],
        }),
      );
      final mirrorSentinel = File(
        p.join(project.path, '.dart_tool/dart_zig/zig/sentinel'),
      )..createSync(recursive: true);
      mirrorSentinel.writeAsStringSync('must remain untouched');
      final marker = File(p.join(project.path, 'assets/wasm.asset'))
        ..createSync(recursive: true)
        ..writeAsStringSync('zig_directory: zig\n');
      final output = File(p.join(project.path, 'build/wasm.asset'));

      await transformZigWasm([
        '--input=${marker.path}',
        '--output=${output.path}',
        '--name=typed_signal_flutter_example',
      ], workingDirectory: project);

      expect((await output.readAsBytes()).take(4), [0, 97, 115, 109]);
      final depfile = await File('${output.path}.d').readAsString();
      expect(depfile, contains('build.zig.zon'));
      expect(depfile, contains('value.zig'));
      expect(depfile, contains(p.join(project.path, 'zig/src')));
      expect(await mirrorSentinel.readAsString(), 'must remain untouched');
    },
  );
}

Future<void> _copyDirectory(Directory source, Directory destination) async {
  await for (final entity in source.list(recursive: true, followLinks: false)) {
    final relative = p.relative(entity.path, from: source.path);
    final pathParts = p.split(relative);
    if (pathParts.any(
      (part) => const {'.zig-cache', 'zig-out', '.dart_tool'}.contains(part),
    )) {
      continue;
    }
    final type = await FileSystemEntity.type(entity.path, followLinks: false);
    if (type == FileSystemEntityType.link) {
      throw StateError(
        'Unexpected symlink in integration fixture: ${entity.path}',
      );
    }
    final target = p.join(destination.path, relative);
    if (entity is Directory) {
      await Directory(target).create(recursive: true);
    } else if (entity is File) {
      await File(target).parent.create(recursive: true);
      await entity.copy(target);
    }
  }
}
