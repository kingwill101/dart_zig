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
    expect('b.path(api_config.source)'.allMatches(build), hasLength(2));
    expect(build, contains('dependency.builder.libc_file'));
    expect(build, isNot(contains('isAndroidTarget')));
    expect(
      File('${project.path}/$managedSourceConfig').readAsStringSync(),
      contains('"src/api/service.zig"'),
    );
    final hook = File('${project.path}/hook/build.dart').readAsStringSync();
    expect(
      hook,
      contains(
        "output.dependencies.add(input.packageRoot.resolve('pubspec.yaml'))",
      ),
    );
    expect(hook, contains('androidExtraArguments(input)'));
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
    final before = build.lastModifiedSync();
    refreshManagedBuild(project);
    expect(build.lastModifiedSync(), before);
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
