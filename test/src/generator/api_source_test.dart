import 'dart:io';

import 'package:dart_zig/src/generator/api_source.dart';
import 'package:dart_zig/src/generator/project_initializer.dart';
import 'package:dart_zig/src/generator/protocol_generator.dart';
import 'package:dart_zig/src/generator/public_entrypoint_generator.dart';
import 'package:test/test.dart';

void main() {
  late Directory project;
  final sharedZig = Directory('zig').absolute;

  void write(String path, String contents) {
    final file = File('${project.path}/$path');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(contents);
  }

  void configure(String source) {
    write(
      'pubspec.yaml',
      'name: source_test\n'
          'hooks:\n'
          '  user_defines:\n'
          '    source_test:\n'
          '      source: $source\n',
    );
  }

  void configureLegacy(String source) {
    write('pubspec.yaml', 'name: source_test\ndart_zig:\n  source: $source\n');
  }

  setUp(() {
    project = Directory.systemTemp.createTempSync('dart_zig_source_');
  });
  tearDown(() => project.deleteSync(recursive: true));

  test('default discovery retains handlers/protocol ambiguity check', () {
    expect(resolveApiSource(project), isNull);
    write('zig/src/protocol.zig', '');
    expect(resolveApiSource(project)!.typedHandlers, isFalse);
    write(defaultHandlerSource, '');
    expect(() => resolveApiSource(project), throwsFormatException);
  });

  test('configured source wins over conventional filenames', () async {
    configure('zig/src/api/service.zig');
    write('zig/src/api/service.zig', '''
pub fn health() bool { return true; }
pub const answer = @import("math.zig").answer;
''');
    write('zig/src/api/math.zig', 'pub fn answer() i64 { return 42; }');
    write(defaultHandlerSource, 'invalid Zig that must not be inspected');
    write('zig/src/protocol.zig', 'also not the selected source');
    final selected = resolveApiSource(project)!;
    expect(selected.file.path, endsWith('/zig/src/api/service.zig'));
    expect(selected.typedHandlers, isTrue);
    await generateProtocol(project: project, sharedZigDir: sharedZig);
    await generatePublicEntrypoint(
      project: project,
      packageName: 'source_test',
    );
    final api = File('${project.path}/lib/src/generated/api.g.dart')
        .readAsStringSync();
    expect(api, contains('health('));
    expect(api, contains('answer('));
    expect(api, contains('declared in zig/src/api/service.zig'));
    final entrypoint = File('${project.path}/lib/src/generated/generated.dart')
        .readAsStringSync();
    expect(entrypoint, contains("export 'api.g.dart';"));
    expect(entrypoint, isNot(contains("export 'protocol.g.dart';")));
  });

  test('workspace-root user-defines resolve for member packages', () {
    final workspace = Directory('${project.path}/ws')..createSync();
    final app = Directory('${workspace.path}/app')..createSync();
    write(
      'ws/pubspec.yaml',
      'name: ws_root\n'
          'workspace:\n'
          '  - app\n'
          'hooks:\n'
          '  user_defines:\n'
          '    app:\n'
          '      source: zig/src/api/service.zig\n',
    );
    write('ws/app/pubspec.yaml', 'name: app\n');
    write(
      'ws/app/zig/src/api/service.zig',
      'pub fn health() bool { return true; }',
    );
    expect(configuredHandlerSource(app), 'zig/src/api/service.zig');
    final selected = resolveApiSource(app)!;
    expect(selected.file.path, endsWith('/zig/src/api/service.zig'));
    expect(selected.typedHandlers, isTrue);
  });

  test('unrelated ancestor workspace does not shadow own defines', () {
    final workspace = Directory('${project.path}/ws')..createSync();
    final app = Directory('${workspace.path}/app')..createSync();
    write(
      'ws/pubspec.yaml',
      'name: ws_root\n'
          'workspace:\n'
          '  - other\n'
          'hooks:\n'
          '  user_defines:\n'
          '    app:\n'
          '      source: zig/src/api/from_root.zig\n',
    );
    write(
      'ws/app/pubspec.yaml',
      'name: app\n'
          'hooks:\n'
          '  user_defines:\n'
          '    app:\n'
          '      source: zig/src/api/from_leaf.zig\n',
    );
    write(
      'ws/app/zig/src/api/from_leaf.zig',
      'pub fn health() bool { return true; }',
    );
    expect(configuredHandlerSource(app), 'zig/src/api/from_leaf.zig');
  });

  test('legacy dart_zig.source key still resolves', () {
    configureLegacy('zig/src/api/legacy.zig');
    write('zig/src/api/legacy.zig', 'pub fn health() bool { return true; }');
    final selected = resolveApiSource(project)!;
    expect(selected.file.path, endsWith('/zig/src/api/legacy.zig'));
    expect(selected.typedHandlers, isTrue);
    expect(configuredHandlerSource(project), 'zig/src/api/legacy.zig');
  });

  test('conflicting user-define and legacy sources fail', () {
    configure('zig/src/api/from_define.zig');
    final pubspec = File('${project.path}/pubspec.yaml');
    pubspec.writeAsStringSync(
      '${pubspec.readAsStringSync()}'
      'dart_zig:\n  source: zig/src/api/from_legacy.zig\n',
    );
    expect(() => configuredHandlerSource(project), throwsFormatException);
    // Identical values in both places are tolerated during migration.
    configureLegacy('zig/src/api/same.zig');
    pubspec.writeAsStringSync(
      '${pubspec.readAsStringSync()}'
      'hooks:\n  user_defines:\n    source_test:\n      source: zig/src/api/same.zig\n',
    );
    expect(configuredHandlerSource(project), 'zig/src/api/same.zig');
  });

  test('invalid user-define source fails validation', () {
    for (final define in ['42', 'true', '../outside.zig', '/tmp/x.zig']) {
      write(
        'pubspec.yaml',
        'name: source_test\n'
            'hooks:\n'
            '  user_defines:\n'
            '    source_test:\n'
            '      source: $define\n',
      );
      expect(
        () => configuredHandlerSource(project),
        throwsFormatException,
        reason: define,
      );
    }
  });

  test('user-defines for other packages are ignored', () {
    write(
      'pubspec.yaml',
      'name: source_test\n'
          'hooks:\n'
          '  user_defines:\n'
          '    other_package:\n'
          '      source: zig/src/api/service.zig\n',
    );
    write(defaultHandlerSource, 'pub fn health() bool { return true; }');
    final selected = resolveApiSource(project)!;
    expect(selected.file.path, endsWith('/$defaultHandlerSource'));
  });

  test('missing configured source fails without falling back', () {
    configure('zig/src/missing.zig');
    write(defaultHandlerSource, '');
    expect(() => resolveApiSource(project), throwsFormatException);
  });

  test('invalid configuration fails before initialization writes files', () {
    for (final config in [
      '[]',
      '{source: 42}',
      '{soruce: zig/src/api.zig}',
      '{source: ../api.zig}',
      '{source: zig/src/../api.zig}',
      '{source: /tmp/api.zig}',
      '{source: zig/src/api.dart}',
    ]) {
      write('pubspec.yaml', 'name: source_test\ndart_zig: $config\n');
      expect(
        () => initializeProject(project: project, packageName: 'source_test'),
        throwsFormatException,
        reason: config,
      );
      expect(Directory('${project.path}/zig').existsSync(), isFalse);
    }
  });

  test('init selects configured module for native and Web builds', () {
    configure('zig/src/api/service.zig');
    initializeProject(project: project, packageName: 'source_test');
    expect(
      File('${project.path}/zig/src/api/service.zig').existsSync(),
      isTrue,
    );
    expect(File('${project.path}/$defaultHandlerSource').existsSync(), isFalse);
    final build = File('${project.path}/zig/build.zig').readAsStringSync();
    expect(build, contains(managedBuildMarker));
    expect(build, contains('b.option([]const u8, "api-source"'));
    expect(build, contains('orelse api_config.source'));
    expect('b.path(api_source)'.allMatches(build), hasLength(2));
    expect(build, contains('dependency.builder.libc_file'));
    expect(build, isNot(contains('isAndroidTarget')));
    // Apple targets need Mach-O headerpad slack so Flutter's code-assets
    // packaging can rewrite the install name (issue #1).
    expect(build, contains('library.headerpad_max_install_names = true'));
    expect(build, contains('library.linker_allow_shlib_undefined = true'));
    expect(build, contains('target.result.os.tag.isDarwin()'));
    expect(build, contains('"apple-sysroot"'));
    expect(build, contains('dependency.builder.sysroot'));
    expect(
      File('${project.path}/$managedSourceConfig').readAsStringSync(),
      contains('"src/api/service.zig"'),
    );
    final hook = File('${project.path}/hook/build.dart').readAsStringSync();
    expect(hook, contains("import 'package:dart_zig/build.dart';"));
    expect(
      hook,
      contains("await buildZigAsset(args, libraryName: 'source_test');"),
    );
    expect(hook, isNot(contains('native_toolchain_zig')));
    expect(hook, isNot(contains('package:hooks/hooks.dart')));
    expect(hook, isNot(contains('package:logging/logging.dart')));
    expect(
      File('${project.path}/zig/build.zig.zon').readAsStringSync(),
      contains('"dart_zig_config.g.zig"'),
    );
  });

  test('managed selector refresh is idempotent and follows configuration', () {
    write(
      'zig/build.zig',
      '$managedBuildMarker\n'
          'const config = @import(\n "dart_zig_config.g.zig",\n);',
    );
    refreshManagedSourceConfig(project);
    final selector = File('${project.path}/$managedSourceConfig');
    expect(selector.readAsStringSync(), contains('"src/handlers.zig"'));
    final before = selector.lastModifiedSync();
    refreshManagedSourceConfig(project);
    expect(selector.lastModifiedSync(), before);
    configure('zig/src/api.zig');
    refreshManagedSourceConfig(project);
    expect(selector.readAsStringSync(), contains('"src/api.zig"'));
    selector.writeAsStringSync('// handwritten');
    expect(() => refreshManagedSourceConfig(project), throwsStateError);
    expect(selector.readAsStringSync(), '// handwritten');
  });

  test('manual builds are untouched', () {
    write('zig/build.zig', '// Example: @import("dart_zig_config.g.zig");');
    refreshManagedSourceConfig(project);
    expect(File('${project.path}/$managedSourceConfig').existsSync(), isFalse);
  });

  test('managed build refresh upgrades Android support and is idempotent', () {
    write('pubspec.yaml', 'name: managed_app\n');
    write('zig/build.zig', '$managedBuildMarker\nfn old() void {}\n');
    refreshManagedBuild(project);
    final build = File('${project.path}/zig/build.zig');
    final contents = build.readAsStringSync();
    expect(contents, contains(managedBuildMarker));
    expect(contents, contains('b.option([]const u8, "ndk"'));
    expect(contents, contains('.@"android-api" = android_api'));
    expect(contents, contains('dependency.builder.libc_file'));
    expect(contents, isNot(contains('findAndroidNdk')));
    expect(contents, isNot(contains('isAndroidTarget')));
    expect(contents, contains('library.headerpad_max_install_names = true'));
    expect(contents, contains('target.result.os.tag.isDarwin()'));
    final before = build.lastModifiedSync();
    refreshManagedBuild(project);
    expect(build.lastModifiedSync(), before);
  });

  test('checked-in Zig builds reserve Apple headerpad slack', () {
    // Manual (non-managed) builds are not refreshed from the template, so
    // every checked-in dynamic-library build must carry the same Apple
    // headerpad rule as the managed template (issue #1).
    final builds = <File>[
      for (final entity in Directory('example').listSync())
        if (entity is Directory &&
            File('${entity.path}/zig/build.zig').existsSync())
          File('${entity.path}/zig/build.zig'),
      File('test/fixtures/runtime/zig/build.zig'),
    ];
    expect(builds.length, greaterThan(10));
    for (final build in builds) {
      final contents = build.readAsStringSync();
      if (!contents.contains('.linkage = .dynamic')) continue;
      expect(
        contents,
        contains('library.headerpad_max_install_names = true'),
        reason: build.path,
      );
      expect(
        contents,
        contains('target.result.os.tag.isDarwin()'),
        reason: build.path,
      );
      expect(
        contents,
        contains('linker_allow_shlib_undefined'),
        reason: build.path,
      );
      // Builds using the shared dart_zig dependency must also forward the
      // platform options so Android NDK and Apple SDK handling come from
      // the shared build instead of per-project scripts.
      if (!contents.contains('b.dependency("dart_zig"')) continue;
      expect(contents, contains('.ndk = ndk'), reason: build.path);
      expect(
        contents,
        contains('__ANDROID_MIN_SDK_VERSION__'),
        reason: build.path,
      );
      expect(contents, contains('builder.libc_file'), reason: build.path);
      expect(contents, contains('"apple-sysroot"'), reason: build.path);
      expect(contents, contains('"api-source"'), reason: build.path);
      expect(contents, contains('usr/include'), reason: build.path);
      expect(contents, contains('"/usr/lib"'), reason: build.path);
      expect(contents, contains('b.sysroot = sdk'), reason: build.path);
      expect(
        contents,
        contains('dependency.builder.sysroot'),
        reason: build.path,
      );
    }
  });

  test('manual builds are not refreshed', () {
    write('pubspec.yaml', 'name: manual_app\n');
    write('zig/build.zig', '// manual build\n');
    refreshManagedBuild(project);
    expect(
      File('${project.path}/zig/build.zig').readAsStringSync(),
      '// manual build\n',
    );
  });

  test('refuses selector symlinks', () {
    write(
      'zig/build.zig',
      '$managedBuildMarker\n'
          'const config = @import("dart_zig_config.g.zig");',
    );
    write('target.zig', sourceConfigContents(defaultHandlerSource));
    Link('${project.path}/$managedSourceConfig')
        .createSync('${project.path}/target.zig');
    configure('zig/src/api.zig');
    expect(() => refreshManagedSourceConfig(project), throwsStateError);
    expect(
      File('${project.path}/target.zig').readAsStringSync(),
      sourceConfigContents(defaultHandlerSource),
    );
  });

  test('init refuses linked source parents before writing any files', () {
    configure('zig/src/api/service.zig');
    final outside = Directory('${project.path}/outside')..createSync();
    Directory('${project.path}/zig/src').createSync(recursive: true);
    Link('${project.path}/zig/src/api').createSync(outside.path);
    expect(
      () => initializeProject(project: project, packageName: 'source_test'),
      throwsStateError,
    );
    expect(outside.listSync(), isEmpty);
    expect(File('${project.path}/zig/build.zig').existsSync(), isFalse);
    expect(File('${project.path}/hook/build.dart').existsSync(), isFalse);
  });

  test('init refuses dangling file links instead of following them', () {
    configure('zig/src/api.zig');
    Directory('${project.path}/zig/src').createSync(recursive: true);
    Link('${project.path}/zig/src/api.zig')
        .createSync('${project.path}/missing.zig');
    expect(
      () => initializeProject(project: project, packageName: 'source_test'),
      throwsStateError,
    );
    expect(File('${project.path}/missing.zig').existsSync(), isFalse);
    expect(File('${project.path}/zig/build.zig').existsSync(), isFalse);
  });
}
