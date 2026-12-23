import 'dart:convert';
import 'dart:io';

import 'package:build/build.dart';
import 'package:glob/glob.dart';
import 'package:path/path.dart' as p;

import 'zig_version.dart';
import 'wasm_marker.dart';

/// Builds a WebAssembly artifact for each `web/*.wasm.asset` marker.
Builder wasmBuilder(BuilderOptions options) => _WasmBuilder();

class _WasmBuilder implements Builder {
  @override
  Map<String, List<String>> get buildExtensions => const {
    '.wasm.asset': ['.wasm'],
  };

  @override
  Future<void> build(BuildStep buildStep) async {
    final marker = buildStep.inputId;
    final zigDirectory = parseZigDirectory(
      await buildStep.readAsString(marker),
      markerPath: marker.path,
    );
    if (!await buildStep.canRead(
      AssetId(marker.package, '$zigDirectory/build.zig'),
    )) {
      throw StateError(
        'Missing tracked $zigDirectory/build.zig. Include the Zig directory '
        'in your build.yaml target sources.',
      );
    }

    await checkZigVersion(appleTarget: Platform.isMacOS);
    final output = await Directory.systemTemp.createTemp('dart_zig_wasm_');
    try {
      final project = Directory(p.join(output.path, 'project'));
      final sdk = Directory(p.join(project.path, '.dart_tool/dart_zig/zig'));
      final appZig = p.join(project.path, zigDirectory);
      await _snapshotTree(buildStep, zigDirectory, appZig);
      await _snapshotSdk(buildStep, sdk);
      await _validateZigDependencies(buildStep, zigDirectory);

      final artifactName = p.basenameWithoutExtension(
        p.basenameWithoutExtension(marker.path),
      );
      final prefix = Directory(p.join(output.path, 'prefix'));
      await prefix.create(recursive: true);
      final result = await Process.run('zig', [
        'build',
        'wasm',
        '--build-file',
        p.join(appZig, 'build.zig'),
        '--prefix',
        prefix.path,
        '-Doptimize=ReleaseSafe',
      ], workingDirectory: project.path);
      if (result.exitCode != 0) {
        throw StateError(
          'zig build wasm failed (exit ${result.exitCode}): '
          '${result.stderr.toString().trim()}',
        );
      }
      final wasm = File(p.join(prefix.path, 'bin', '$artifactName.wasm'));
      if (!await wasm.exists()) {
        throw StateError(
          'zig build wasm did not produce bin/$artifactName.wasm',
        );
      }
      await buildStep.writeAsBytes(
        buildStep.allowedOutputs.single,
        await wasm.readAsBytes(),
      );
    } finally {
      await output.delete(recursive: true);
    }
  }

  Future<void> _snapshotTree(
    BuildStep step,
    String sourceDirectory,
    String destination,
  ) async {
    await for (final id in step.findAssets(Glob('$sourceDirectory/**'))) {
      if (id.path.endsWith('/')) continue;
      final relative = p.posix.relative(id.path, from: sourceDirectory);
      if (relative
          .split('/')
          .any(
            (part) =>
                part == '.zig-cache' ||
                part == 'zig-out' ||
                part == '.dart_tool',
          )) {
        continue;
      }
      final target = File(p.join(destination, relative));
      await target.parent.create(recursive: true);
      await target.writeAsBytes(await step.readAsBytes(id));
    }
  }

  Future<void> _snapshotSdk(BuildStep step, Directory destination) async {
    final bundleId = AssetId('dart_zig', 'dart_zig_sources.bundle');
    final sources = jsonDecode(await step.readAsString(bundleId)) as Map;
    for (final entry in sources.entries) {
      final path = entry.key as String;
      if (p.posix.isAbsolute(path) ||
          p.posix.normalize(path) != path ||
          path == '..' ||
          path.startsWith('../') ||
          path.contains(r'\') ||
          path.contains(':')) {
        throw StateError('Invalid SDK bundle path: $path');
      }
      final target = File(p.join(destination.path, path));
      await target.parent.create(recursive: true);
      await target.writeAsBytes(base64Decode(entry.value as String));
    }
  }

  Future<void> _validateZigDependencies(
    BuildStep step,
    String zigDirectory,
  ) async {
    await for (final manifest in step.findAssets(Glob('$zigDirectory/**'))) {
      if (!manifest.path.endsWith('.zon')) continue;
      final contents = await step.readAsString(manifest);
      if (RegExp(r'\.url\s*=').hasMatch(contents)) {
        throw StateError(
          'URL-based Zig dependencies are not supported by the Wasm builder '
          'yet: ${manifest.path}',
        );
      }
      for (final match in RegExp(
        r'\.path\s*=\s*"([^"]+)"',
      ).allMatches(contents)) {
        final dependency = match.group(1)!;
        final resolved = p.posix.normalize(
          p.posix.join(p.posix.dirname(manifest.path), dependency),
        );
        if (!dependency.contains(r'\') &&
            !dependency.contains(':') &&
            !p.posix.isAbsolute(dependency) &&
            (resolved == '.dart_tool/dart_zig/zig' ||
                p.posix.isWithin(zigDirectory, resolved))) {
          continue;
        }
        throw StateError(
          'Untracked Zig dependency "$dependency" in ${manifest.path}; '
          'keep dependencies inside zig_directory, except the dart_zig SDK mirror.',
        );
      }
    }
  }
}
