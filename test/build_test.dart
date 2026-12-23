import 'dart:io';

import 'package:dart_zig/build.dart';
import 'package:dart_zig/src/generator/api_source.dart';
import 'package:dart_zig/src/generator/project_initializer.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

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
      expect(hook, contains("import 'package:dart_zig/build.dart';"));
      expect(hook, contains('0.16.0 is required on macOS'));
      expect(hook, contains('0.15.2 cannot link the `zig build` runner'));
      expect(
        hook,
        contains("await buildZigAsset(args, libraryName: 'portable_test');"),
      );
      // The whole hook pipeline lives in dart_zig/build.dart, so consumer
      // pubspecs need no hooks/logging/native_toolchain_zig entries for it.
      expect(hook, isNot(contains('native_toolchain_zig')));
      expect(hook, isNot(contains('package:hooks/hooks.dart')));
      expect(hook, isNot(contains('package:logging/logging.dart')));
    },
  );

  test('prepares managed build scripts before compiling', () async {
    final project = await Directory.systemTemp.createTemp('dart_zig_managed_');
    addTearDown(() => project.delete(recursive: true));
    File('${project.path}/pubspec.yaml')
        .writeAsStringSync('name: managed_app\n');
    final build = File('${project.path}/zig/build.zig');
    build.parent.createSync(recursive: true);
    build.writeAsStringSync('$managedBuildMarker\nfn stale() void {}\n');
    await prepareZigSources(project: project);
    final contents = build.readAsStringSync();
    expect(contents, contains('dependency.builder.libc_file'));
    expect(contents, isNot(contains('isAndroidTarget')));
  });

  test(
    'webdev initialization adds marker, builder config, and dependencies',
    () async {
      final project = await Directory.systemTemp.createTemp('dart_zig_webdev_');
      addTearDown(() => project.delete(recursive: true));
      final pubspec = File('${project.path}/pubspec.yaml')
        ..writeAsStringSync(
          'name: sample_app\ndependencies:\n  dart_zig: any\n',
        );
      initializeProject(
        project: project,
        packageName: 'sample_app',
        webdev: true,
      );
      expect(
        File('${project.path}/web/sample_app.wasm.asset').readAsStringSync(),
        'zig_directory: zig\n',
      );
      expect(
        File('${project.path}/build.yaml').readAsStringSync(),
        contains('dart_zig:wasm:'),
      );
      final parsed = loadYaml(pubspec.readAsStringSync()) as YamlMap;
      expect((parsed['dependencies'] as YamlMap)['web'], '^1.1.1');
      expect((parsed['dev_dependencies'] as YamlMap)['webdev'], '^4.0.3');
    },
  );

  test('webdev initialization preserves existing compatible dependencies and app files', () async {
    final project = await Directory.systemTemp.createTemp(
      'dart_zig_webdev_existing_deps_',
    );
    addTearDown(() => project.delete(recursive: true));
    final pubspec = File('${project.path}/pubspec.yaml')
      ..writeAsStringSync('''
name: sample_app
dependencies:
  dart_zig: any
  web: ^1.1.1
dev_dependencies:
  build_runner: ^2.4.15
  build_web_compilers: ^4.1.6
  webdev: ^4.0.3
''');
    final html = File('${project.path}/web/index.html')
      ..createSync(recursive: true)
      ..writeAsStringSync('<title>Custom app</title>');

    initializeProject(
      project: project,
      packageName: 'sample_app',
      webdev: true,
    );

    final updatedPubspec = pubspec.readAsStringSync();
    expect(
      RegExp(r'^  web:', multiLine: true).allMatches(updatedPubspec),
      hasLength(1),
    );
    expect(
      RegExp(r'^  build_runner:', multiLine: true).allMatches(updatedPubspec),
      hasLength(1),
    );
    expect(updatedPubspec, contains('build_runner: ^2.4.15'));
    expect(updatedPubspec, contains('build_web_compilers: ^4.1.6'));
    expect(html.readAsStringSync(), '<title>Custom app</title>');
  });

  test(
    'webdev initialization merges YAML maps regardless of formatting',
    () async {
      final project = await Directory.systemTemp.createTemp(
        'dart_zig_webdev_yaml_',
      );
      addTearDown(() => project.delete(recursive: true));
      final pubspec = File('${project.path}/pubspec.yaml')
        ..writeAsStringSync('''
name: sample_app
# dependencies: commented-out
dependencies:
    dart_zig: any
    web: ^1.1.1
dev_dependencies: {build_runner: ^2.4.15, lints: ^6.0.0}
''');
      initializeProject(
        project: project,
        packageName: 'sample_app',
        webdev: true,
      );
      final result = pubspec.readAsStringSync();
      expect(result, contains('web: ^1.1.1'));
      expect(result, contains('build_runner: ^2.4.15'));
      expect(result, contains('build_web_compilers'));
      expect(result, contains('webdev'));
    },
  );

  test(
    'webdev initialization rejects inline Flutter declarations before writing',
    () async {
      final project = await Directory.systemTemp.createTemp(
        'dart_zig_flutter_inline_',
      );
      addTearDown(() => project.delete(recursive: true));
      File('${project.path}/pubspec.yaml').writeAsStringSync(
        'name: flutter_app\ndependencies: {flutter: {sdk: flutter}}\n',
      );
      expect(
        () => initializeProject(
          project: project,
          packageName: 'flutter_app',
          webdev: true,
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('not Flutter projects'),
          ),
        ),
      );
      expect(File('${project.path}/zig/build.zig').existsSync(), isFalse);
      expect(File('${project.path}/build.yaml').existsSync(), isFalse);
    },
  );

  test(
    'webdev initialization preserves existing build configuration',
    () async {
      final project = await Directory.systemTemp.createTemp(
        'dart_zig_webdev_existing_',
      );
      addTearDown(() => project.delete(recursive: true));
      File('${project.path}/pubspec.yaml')
          .writeAsStringSync('name: sample_app\ndependencies:\n');
      final build = File('${project.path}/build.yaml')
        ..writeAsStringSync('custom: true\n');
      expect(
        () => initializeProject(
          project: project,
          packageName: 'sample_app',
          webdev: true,
        ),
        throwsStateError,
      );
      expect(build.readAsStringSync(), 'custom: true\n');
      expect(File('${project.path}/zig/build.zig').existsSync(), isFalse);
    },
  );

  test('webdev initialization rejects Flutter packages', () async {
    final project = await Directory.systemTemp.createTemp('dart_zig_flutter_');
    addTearDown(() => project.delete(recursive: true));
    File('${project.path}/pubspec.yaml').writeAsStringSync(
      'name: flutter_app\ndependencies:\n  flutter:\n    sdk: flutter\n',
    );
    expect(
      () => initializeProject(
        project: project,
        packageName: 'flutter_app',
        webdev: true,
      ),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('not Flutter projects'),
        ),
      ),
    );
    expect(File('${project.path}/zig/build.zig').existsSync(), isFalse);
  });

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
