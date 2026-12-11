import 'dart:io';

import 'package:dart_zig/build.dart';
import 'package:dart_zig/src/generator/project_initializer.dart';
import 'package:test/test.dart';

void main() {
  test(
    'initialized projects use a stable dependency and refresh hook',
    () async {
      final project = await Directory.systemTemp.createTemp('dart_zig_init_');
      addTearDown(() => project.delete(recursive: true));
      initializeProject(project: project, packageName: 'portable_test');
      final manifest = File('${project.path}/zig/build.zig.zon')
          .readAsStringSync();
      expect(manifest, contains('.path = "../.dart_tool/dart_zig/zig"'));
      expect(manifest, isNot(contains(project.path)));
      final hook = File('${project.path}/hook/build.dart').readAsStringSync();
      expect(hook, contains("import 'dart:io';"));
      expect(hook, contains("import 'package:dart_zig/build.dart';"));
      expect(hook, contains('Directory.fromUri(input.packageRoot)'));
      expect(hook.indexOf('await checkZigVersion();'), greaterThanOrEqualTo(0));
      expect(
        hook.indexOf('await checkZigVersion();'),
        lessThan(hook.indexOf('await prepareZigSources(')),
      );
      expect(
        hook.indexOf('await prepareZigSources('),
        lessThan(hook.indexOf('await ZigBuilder(')),
      );
    },
  );

  test(
    'prepares a cache-free mirror and leaves unchanged files untouched',
    () async {
      final project = await Directory.systemTemp.createTemp(
        'dart_zig_project_',
      );
      addTearDown(() => project.delete(recursive: true));

      await prepareZigSources(project: project);
      final mirror = Directory('${project.path}/.dart_tool/dart_zig/zig');
      expect(File('${mirror.path}/build.zig').existsSync(), isTrue);
      expect(File('${mirror.path}/src/exports.zig').existsSync(), isTrue);
      expect(
        File('${mirror.path}/src/runtime/runtime.zig').existsSync(),
        isTrue,
      );
      expect(
        File('${mirror.path}/vendor/dart/internal/dart_api_dl_impl.h')
            .existsSync(),
        isTrue,
      );
      expect(Directory('${mirror.path}/.zig-cache').existsSync(), isFalse);

      final build = File('${mirror.path}/build.zig');
      final modified = await build.lastModified();
      await prepareZigSources(project: project);
      expect(await build.lastModified(), modified);

      final external = File('${project.path}_external.txt')
        ..writeAsStringSync('unchanged');
      addTearDown(() => external.delete());
      await build.delete();
      await Link(build.path).create(external.path);
      await prepareZigSources(project: project);
      expect(external.readAsStringSync(), 'unchanged');
      expect(
        FileSystemEntity.typeSync(build.path, followLinks: false),
        FileSystemEntityType.file,
      );

      final stale = File('${mirror.path}/stale.txt')
        ..writeAsStringSync('stale');
      await prepareZigSources(project: project);
      expect(stale.existsSync(), isFalse);
    },
  );

  test('refuses directory symlinks inside the mirror', () async {
    final project = await Directory.systemTemp.createTemp('dart_zig_links_');
    addTearDown(() => project.delete(recursive: true));
    final external = await Directory.systemTemp.createTemp('dart_zig_outside_');
    addTearDown(() => external.delete(recursive: true));
    final mirror = Directory('${project.path}/.dart_tool/dart_zig/zig');
    await mirror.create(recursive: true);
    await Link('${mirror.path}/src').create(external.path);
    await expectLater(prepareZigSources(project: project), throwsStateError);
    expect(external.listSync(), isEmpty);
  });
}
