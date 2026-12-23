import 'dart:io';
import 'dart:isolate';

import 'package:dart_zig/src/generator/backend_generator.dart';
import 'package:dart_zig/src/generator/api_source.dart';
import 'package:dart_zig/build.dart';
import 'package:dart_zig/src/generator/project_initializer.dart';
import 'package:dart_zig/src/generator/protocol_generator.dart';
import 'package:dart_zig/src/generator/public_entrypoint_generator.dart';
import 'package:dart_zig/src/flutter/wasm_transformer.dart';
import 'package:native_toolchain_zig/native_toolchain_zig.dart';

/// Initializes a project or generates its Dart bindings from Zig exports.
Future<void> main(List<String> arguments) async {
  try {
    if (arguments.any(
      (argument) => argument == '--input' || argument.startsWith('--input='),
    )) {
      await transformZigWasm(arguments, workingDirectory: Directory.current);
      return;
    }
    await _run(arguments);
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    exitCode = 65;
  } on StateError catch (error) {
    stderr.writeln(error.message);
    exitCode = 1;
  }
}

Future<void> _run(List<String> arguments) async {
  final webdev =
      arguments.length == 2 &&
      arguments[0] == 'init' &&
      arguments[1] == '--webdev';
  if ((!webdev && arguments.length != 1) ||
      !(arguments.firstOrNull == 'init' ||
          arguments.firstOrNull == 'generate')) {
    stderr.writeln(
      'Usage: dart run dart_zig:dart_zig <init|generate> [--webdev]',
    );
    exitCode = 64;
    return;
  }

  final project = Directory.current.absolute;
  configuredHandlerSource(project); // Validate configuration before writing.
  await checkZigVersion(appleTarget: Platform.isMacOS);
  final name = _packageName(project);
  const rootSource = 'src/exports.zig';
  final ffiOutput = name == 'dart_zig'
      ? 'lib/src/runtime_abi.g.dart'
      : 'lib/src/ffi.g.dart';
  final library = await Isolate.resolvePackageUri(
    Uri.parse('package:dart_zig/dart_zig.dart'),
  );
  if (library == null) throw StateError('Cannot locate the dart_zig package');
  final sharedZigDir = Directory.fromUri(library.resolve('../zig/'));

  if (arguments.first == 'init') {
    try {
      initializeProject(project: project, packageName: name, webdev: webdev);
    } on StateError catch (error) {
      stderr.writeln(error.message);
      exitCode = 1;
      return;
    }
  }

  if (webdev) {
    stdout.writeln('Run: dart pub get');
    stdout.writeln('Develop: dart run webdev serve --auto=refresh');
    stdout.writeln('Build: dart run webdev build --output web:build/web');
  }

  if (name != 'dart_zig') resolveApiSource(project);
  refreshManagedSourceConfig(project);
  refreshManagedBuild(project);
  final manifest = File('${project.path}/zig/build.zig.zon');
  if (manifest.existsSync() &&
      manifest.readAsStringSync().contains(
        '.path = "../.dart_tool/dart_zig/zig"',
      )) {
    await prepareZigSources(project: project);
  }

  final assetId = 'package:$name/$name.dart';
  final sharedBindings = await _generateFfi(
    project: project,
    zigDir: sharedZigDir.path,
    rootSource: rootSource,
    output: ffiOutput,
    assetId: assetId,
    typesOnly: name == 'dart_zig',
    // The shared runtime module always links libc in application builds.
    linkLibc: true,
  );

  const extraExports = 'zig/src/extra_exports.zig';
  if (File('${project.path}/$extraExports').existsSync()) {
    await _generateFfi(
      project: project,
      zigDir: 'zig',
      rootSource: 'src/extra_exports.zig',
      output: 'lib/src/ffi_app.g.dart',
      assetId: assetId,
      linkLibc: false,
    );
  }

  if (name != 'dart_zig') {
    await generateBackend(
      project: project,
      functions: sharedBindings.functions,
    );
    await generateProtocol(project: project, sharedZigDir: sharedZigDir);
    await generatePublicEntrypoint(project: project, packageName: name);
    await _buildWebAsset(project: project, packageName: name);
  }
}

Future<void> _buildWebAsset({
  required Directory project,
  required String packageName,
}) async {
  if (!Directory('${project.path}/web').existsSync() ||
      !File('${project.path}/zig/build.zig').existsSync()) {
    return;
  }
  if (File('${project.path}/web/$packageName.wasm.asset').existsSync()) {
    stdout.writeln('Wasm asset managed by build_runner: $packageName.wasm');
    return;
  }
  if (File('${project.path}/assets/$packageName.wasm.asset').existsSync()) {
    stdout.writeln(
      'Wasm asset managed by Flutter transformer: $packageName.wasm',
    );
    return;
  }

  const prefix = 'build/wasm';
  final arguments = [
    'build',
    'wasm',
    '--build-file',
    'zig/build.zig',
    '--prefix',
    prefix,
    '-Doptimize=ReleaseSafe',
  ];
  final result = await Process.run(
    'zig',
    arguments,
    workingDirectory: project.path,
  );
  if (result.exitCode != 0) {
    throw ProcessException(
      'zig',
      arguments,
      '${result.stdout}${result.stderr}',
      result.exitCode,
    );
  }

  final source = File('${project.path}/$prefix/bin/$packageName.wasm');
  final output = File('${project.path}/web/$packageName.wasm');
  await output.writeAsBytes(await source.readAsBytes());
  stdout.writeln('Wrote ${output.path}');
}

Future<GeneratedBindingsResult> _generateFfi({
  required Directory project,
  required String zigDir,
  required String rootSource,
  required String output,
  required String assetId,
  bool? linkLibc,
  bool typesOnly = false,
}) async {
  final result = await generateBindingsSource(
    ZigBindingsOptions(
      packageRoot: project.path,
      zigDirectory: zigDir,
      rootSourceFile: rootSource,
      output: output,
      assetId: assetId,
      linkLibc: linkLibc,
    ),
  );
  final file = File(result.outputPath);
  await file.parent.create(recursive: true);
  await file.writeAsString(typesOnly ? result.typesSource : result.source);
  stdout.writeln('Wrote ${result.outputPath}');
  return result;
}

String _packageName(Directory project) {
  final pubspec = File('${project.path}/pubspec.yaml');
  if (!pubspec.existsSync()) {
    throw const FormatException('Expected pubspec.yaml in the package');
  }
  final match = RegExp(
    r'^name:\s*([a-z][a-z0-9_]*)\s*$',
    multiLine: true,
  ).firstMatch(pubspec.readAsStringSync());
  if (match == null) {
    throw const FormatException('Expected a package name in pubspec.yaml');
  }
  return match.group(1)!;
}
