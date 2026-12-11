import 'dart:io';

import 'api_source.dart';

/// Creates the native files needed by a Dart package using dart_zig.
void initializeProject({
  required Directory project,
  required String packageName,
}) {
  final handlerSource =
      configuredHandlerSource(project) ?? defaultHandlerSource;
  final paths = [
    'zig/build.zig.zon',
    'zig/build.zig',
    handlerSource,
    managedSourceConfig,
    'hook/build.dart',
  ];
  // Check every parent before writing any file, including parents of the
  // configurable source. A leaf-only check can follow directory symlinks.
  for (final path in paths) {
    final segments = path.split('/');
    var parent = project.path;
    for (final segment in segments.take(segments.length - 1)) {
      parent = '$parent/$segment';
      final type = FileSystemEntity.typeSync(parent, followLinks: false);
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.directory) {
        throw StateError('Refusing to write through non-directory $parent');
      }
    }
  }
  final existing = paths
      .where(
        (path) =>
            FileSystemEntity.typeSync(
              '${project.path}/$path',
              followLinks: false,
            ) !=
            FileSystemEntityType.notFound,
      )
      .toList();
  if (existing.isNotEmpty) {
    throw StateError(
      'Cannot initialize without replacing existing files: '
      '${existing.join(', ')}. Integrate these files manually.',
    );
  }

  const dependencyPath = '../.dart_tool/dart_zig/zig';
  final fingerprint = _fingerprint(packageName);
  final files = <String, String>{
    'zig/build.zig.zon': _zon(packageName, fingerprint, dependencyPath),
    'zig/build.zig': _build(packageName),
    handlerSource: _handlers,
    managedSourceConfig: sourceConfigContents(handlerSource),
    'hook/build.dart': _hook(packageName),
  };

  for (final entry in files.entries) {
    final file = File('${project.path}/${entry.key}');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(entry.value);
    stdout.writeln('Created ${entry.key}');
  }
}

String _fingerprint(String packageName) {
  final scratch = Directory.systemTemp.createTempSync('dart_zig_fingerprint_');
  try {
    final package = Directory('${scratch.path}/$packageName')..createSync();
    final result = Process.runSync('zig', [
      'init',
      '--minimal',
    ], workingDirectory: package.path);
    if (result.exitCode != 0) {
      throw StateError(
        'zig init could not create a package fingerprint: ${result.stderr}',
      );
    }
    final zon = File('${package.path}/build.zig.zon').readAsStringSync();
    final fingerprint = RegExp(r'\.fingerprint\s*=\s*0x([a-fA-F0-9]+)')
        .firstMatch(zon);
    if (fingerprint == null) {
      throw StateError('zig init did not produce a package fingerprint');
    }
    return fingerprint.group(1)!;
  } finally {
    scratch.deleteSync(recursive: true);
  }
}

String _zon(String name, String fingerprint, String dependencyPath) =>
    '''
.{
    .name = .$name,
    .fingerprint = 0x$fingerprint,
    .version = "0.1.0",
    .minimum_zig_version = "0.15.2",
    .dependencies = .{
        .dart_zig = .{ .path = "$dependencyPath" },
    },
    .paths = .{ "build.zig", "build.zig.zon", "dart_zig_config.g.zig", "src" },
}
''';

String _build(String name) =>
    '''
$managedBuildMarker
const std = @import("std");
const api_config = @import("dart_zig_config.g.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dependency = b.dependency("dart_zig", .{ .target = target, .optimize = optimize });
    const core = dependency.module("dart_zig");
    const application = b.createModule(.{ .root_source_file = b.path(api_config.source), .target = target, .optimize = optimize });
    application.addImport("dart_zig", core);
    const exports = b.createModule(.{ .root_source_file = dependency.path("src/exports.zig"), .target = target, .optimize = optimize, .link_libc = true, .pic = true });
    exports.addImport("dart_zig", core);
    exports.addImport("application", application);
    const library = b.addLibrary(.{ .name = "$name", .linkage = .dynamic, .root_module = exports });
    b.installArtifact(library);

    const web_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const web_dependency = b.dependency("dart_zig", .{ .target = web_target, .optimize = optimize });
    const web_core = web_dependency.module("dart_zig_web");
    const web_application = b.createModule(.{ .root_source_file = b.path(api_config.source), .target = web_target, .optimize = optimize, .single_threaded = true });
    web_application.addImport("dart_zig", web_core);
    const web_exports = b.createModule(.{ .root_source_file = web_dependency.path("src/exports_web.zig"), .target = web_target, .optimize = optimize, .single_threaded = true });
    web_exports.addImport("dart_zig", web_core);
    web_exports.addImport("application", web_application);
    const wasm = b.addExecutable(.{ .name = "$name", .root_module = web_exports });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    wasm.export_memory = true;
    const wasm_step = b.step("wasm", "Build the WebAssembly asset");
    wasm_step.dependOn(&b.addInstallArtifact(wasm, .{}).step);
}
''';

const _handlers = '''
pub const AddRequest = struct {
    a: i64,
    b: i64,
};

pub fn add(request: AddRequest) !i64 {
    const sum = @addWithOverflow(request.a, request.b);
    if (sum[1] != 0) return error.Overflow;
    return sum[0];
}
''';

String _hook(String name) =>
    '''
import 'dart:io';

import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:dart_zig/build.dart';
import 'package:native_toolchain_zig/native_toolchain_zig.dart';

Future<void> main(List<String> args) async {
  await build(args, (input, output) async {
    output.dependencies.add(input.packageRoot.resolve('pubspec.yaml'));
    await checkZigVersion();
    await prepareZigSources(
      project: Directory.fromUri(input.packageRoot),
    );
    await ZigBuilder(
      assetName: '$name.dart',
      libraryName: '$name',
      zigDir: 'zig',
    ).run(input: input, output: output, logger: Logger('$name'));
  });
}
''';
