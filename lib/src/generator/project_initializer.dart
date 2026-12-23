import 'dart:io';

import 'package:yaml/yaml.dart';
import 'package:yaml_edit/yaml_edit.dart';

import 'api_source.dart';

/// Creates the native files needed by a Dart package using dart_zig.
void initializeProject({
  required Directory project,
  required String packageName,
  bool webdev = false,
}) {
  final handlerSource =
      configuredHandlerSource(project) ?? defaultHandlerSource;
  final paths = [
    'zig/build.zig.zon',
    'zig/build.zig',
    handlerSource,
    managedSourceConfig,
    'hook/build.dart',
    if (webdev) 'web/$packageName.wasm.asset',
    if (webdev) 'build.yaml',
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

  final pubspec = File('${project.path}/pubspec.yaml');
  final updatedPubspec = webdev
      ? _webdevPubspec(pubspec.readAsStringSync())
      : null;

  const dependencyPath = '../.dart_tool/dart_zig/zig';
  final fingerprint = _fingerprint(packageName);
  final files = <String, String>{
    'zig/build.zig.zon': _zon(packageName, fingerprint, dependencyPath),
    'zig/build.zig': _build(packageName),
    handlerSource: _handlers,
    managedSourceConfig: sourceConfigContents(handlerSource),
    'hook/build.dart': _hook(packageName),
    if (webdev) 'web/$packageName.wasm.asset': 'zig_directory: zig\n',
    if (webdev) 'build.yaml': _webdevBuildConfig,
  };

  for (final entry in files.entries) {
    final file = File('${project.path}/${entry.key}');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(entry.value);
    stdout.writeln('Created ${entry.key}');
  }
  if (updatedPubspec != null) {
    pubspec.writeAsStringSync(updatedPubspec);
    stdout.writeln('Updated pubspec.yaml with webdev dependencies');
  }
}

String _webdevPubspec(String contents) {
  final document = loadYaml(contents);
  if (document is! YamlMap) {
    throw StateError(
      'Cannot add webdev dependencies: pubspec.yaml must contain a YAML mapping.',
    );
  }
  final dependencies = document['dependencies'];
  final devDependencies = document['dev_dependencies'];
  if (_usesFlutter(dependencies) || _usesFlutter(devDependencies)) {
    throw StateError(
      'The --webdev option supports plain Dart web packages, not Flutter projects. '
      'Use Flutter\'s build flow or initialize a separate Dart web package.',
    );
  }
  if (dependencies != null && dependencies is! YamlMap) {
    throw StateError(
      'Cannot add webdev dependencies: dependencies must be a YAML mapping.',
    );
  }
  if (devDependencies != null && devDependencies is! YamlMap) {
    throw StateError(
      'Cannot add webdev dependencies: dev_dependencies must be a YAML mapping.',
    );
  }

  final editor = YamlEditor(contents);
  if (dependencies == null) {
    editor.update(['dependencies'], <String, Object?>{});
  }
  if (devDependencies == null) {
    editor.update(['dev_dependencies'], <String, Object?>{});
  }
  _addMissing(editor, 'dependencies', const {'web': '^1.1.1'});
  _addMissing(editor, 'dev_dependencies', const {
    'build_runner': '^2.16.2',
    'build_web_compilers': '^4.3.0',
    'webdev': '^4.0.3',
  });
  return editor.toString();
}

bool _usesFlutter(Object? dependencies) {
  if (dependencies is! YamlMap) return false;
  final flutter = dependencies['flutter'];
  return flutter is YamlMap && flutter['sdk'] == 'flutter';
}

void _addMissing(
  YamlEditor editor,
  String section,
  Map<String, String> required,
) {
  final dependencies = editor.parseAt([section]).value;
  if (dependencies is! YamlMap) {
    throw StateError(
      'Cannot add webdev dependencies: $section must be a YAML mapping.',
    );
  }
  for (final entry in required.entries) {
    if (!dependencies.containsKey(entry.key)) {
      editor.update([section, entry.key], entry.value);
    }
  }
}

const _webdevBuildConfig = '''
targets:
  \$default:
    sources:
      include:
        - \$package\$
        - pubspec.*
        - lib/**
        - web/**
        - zig/**
      exclude:
        - zig/.zig-cache/**
        - zig/zig-out/**
    builders:
      dart_zig:wasm:
        enabled: true
''';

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
    const ndk = b.option([]const u8, "ndk", "Path to the Android NDK");
    const android_api = b.option(u32, "android-api", "Target Android API level");
    const api_source = b.option([]const u8, "api-source", "Typed handler source relative to zig/ (defaults to the generated selector)") orelse api_config.source;
    const apple_sysroot = b.option([]const u8, "apple-sysroot", "Path to the Apple SDK sysroot (autodetected on macOS hosts)");
    const dependency = b.dependency("dart_zig", .{ .target = target, .optimize = optimize, .ndk = ndk, .@"android-api" = android_api, .@"apple-sysroot" = apple_sysroot });
    // Propagate the shared build's resolved SDK sysroot before creating
    // any modules or compile steps, so every module (application,
    // exports, and any C-importing helpers) compiles against it; Zig
    // derives system include/lib/framework search paths from b.sysroot.
    if (dependency.builder.sysroot) |sdk| b.sysroot = sdk;
    const core = dependency.module("dart_zig");
    const application = b.createModule(.{ .root_source_file = b.path(api_source), .target = target, .optimize = optimize });
    application.addImport("dart_zig", core);
    const exports = b.createModule(.{ .root_source_file = dependency.path("src/exports.zig"), .target = target, .optimize = optimize, .link_libc = true, .pic = true });
    exports.addImport("dart_zig", core);
    exports.addImport("application", application);
    // Point C imports at the SDK. Include paths are absolute (the
    // compiler does not prefix them); framework/library paths are
    // sysroot-rooted and prefixed by the linker via b.sysroot above
    // (absolute SDK paths there would be prefixed a second time).
    if (dependency.builder.sysroot) |sdk| {
        application.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/include" }) });
        application.addSystemFrameworkPath(.{ .cwd_relative = "/System/Library/Frameworks" });
        application.addLibraryPath(.{ .cwd_relative = "/usr/lib" });
        exports.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/include" }) });
        exports.addSystemFrameworkPath(.{ .cwd_relative = "/System/Library/Frameworks" });
    }
    const abi_name = @tagName(target.result.abi);
    if (target.result.os.tag == .linux and (std.mem.eql(u8, abi_name, "android") or std.mem.eql(u8, abi_name, "androideabi"))) {
        const android_api_level = b.fmt("{d}", .{android_api orelse target.result.os.version_range.linux.android});
        application.addCMacro("__ANDROID_MIN_SDK_VERSION__", android_api_level);
        exports.addCMacro("__ANDROID_MIN_SDK_VERSION__", android_api_level);
    }
    const library = b.addLibrary(.{ .name = "$name", .linkage = .dynamic, .root_module = exports });
    // Flutter's code-assets packaging rewrites the install name to
    // @rpath/<name>.framework/<name> on Apple platforms. Reserve Mach-O
    // headerpad slack so install_name_tool can grow the load commands;
    // this is a no-op for non-Darwin targets. Current Apple SDKs also
    // dropped the dyld symbol std.debug references on iOS, so tolerate
    // that one undefined symbol at link time.
    if (target.result.os.tag.isDarwin()) {
        library.headerpad_max_install_names = true;
        if (target.result.os.tag != .macos) library.linker_allow_shlib_undefined = true;
    }
    if (dependency.builder.libc_file) |libc_file| library.setLibCFile(dependency.path(libc_file));
    b.installArtifact(library);

    const web_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const web_dependency = b.dependency("dart_zig", .{ .target = web_target, .optimize = optimize });
    const web_core = web_dependency.module("dart_zig_web");
    const web_application = b.createModule(.{ .root_source_file = b.path(api_source), .target = web_target, .optimize = optimize, .single_threaded = true });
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

/// Refreshes the generated build script owned by initialized projects.
///
/// Only builds carrying [managedBuildMarker] are rewritten, so manual
/// builds remain untouched. The package name is read from the project's
/// `pubspec.yaml`.
void refreshManagedBuild(Directory project) {
  final build = File('${project.path}/zig/build.zig');
  if (!build.existsSync() ||
      !build.readAsLinesSync().any(
        (line) => line.trim() == managedBuildMarker,
      )) {
    return;
  }
  final pubspec = File('${project.path}/pubspec.yaml');
  if (!pubspec.existsSync()) return;
  final document = loadYaml(pubspec.readAsStringSync());
  final name = document is Map ? document['name'] : null;
  if (name is! String || name.isEmpty) return;
  if (FileSystemEntity.typeSync('${project.path}/zig', followLinks: false) !=
      FileSystemEntityType.directory) {
    throw StateError(
      'Refusing to write through non-directory ${project.path}/zig',
    );
  }
  final type = FileSystemEntity.typeSync(build.path, followLinks: false);
  if (type != FileSystemEntityType.notFound &&
      type != FileSystemEntityType.file) {
    throw StateError('Refusing to overwrite non-file ${build.path}');
  }
  final contents = _build(name);
  if (build.readAsStringSync() != contents) build.writeAsStringSync(contents);
}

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
// Generated by dart_zig init. Zig version: 0.16.0 is required on macOS
// hosts and for Apple targets (0.15.2 cannot link the `zig build` runner
// on current macOS); 0.15.2 remains supported on Linux/Windows hosts for
// non-Apple targets.
import 'package:dart_zig/build.dart';

Future<void> main(List<String> args) async {
  await buildZigAsset(args, libraryName: '$name');
}
''';
