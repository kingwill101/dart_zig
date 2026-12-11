import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Flutter asset-transformer entrypoint implementation.
///
/// The transformer reports every Zig source file through Flutter's depfile
/// protocol so edits to imported files invalidate the transformed asset.
Future<void> transformZigWasm(
  List<String> arguments, {
  required Directory workingDirectory,
}) async {
  final options = _parseArguments(arguments);
  final artifactName = options['--name'];
  if (artifactName == null ||
      !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(artifactName)) {
    throw const FormatException(
      'Flutter Wasm transformer requires a valid --name argument.',
    );
  }
  final input = File(options['--input']!);
  final output = File(options['--output']!);
  if (await FileSystemEntity.type(input.path, followLinks: false) !=
      FileSystemEntityType.file) {
    throw StateError(
      'Flutter Wasm marker must be a regular file: ${input.path}',
    );
  }
  if (await FileSystemEntity.type(output.path, followLinks: false) ==
      FileSystemEntityType.link) {
    throw StateError('Refusing to write through output symlink ${output.path}');
  }
  final project = workingDirectory.absolute;
  final marker = await input.readAsString();
  final match = RegExp(
    r'^zig_directory:\s*(\S+)\s*$',
    multiLine: true,
  ).firstMatch(marker);
  final zigRelative = match?.group(1);
  if (zigRelative == null ||
      p.posix.isAbsolute(zigRelative) ||
      p.isAbsolute(zigRelative) ||
      RegExp(r'^[A-Za-z]:').hasMatch(zigRelative) ||
      p.posix.normalize(zigRelative) != zigRelative ||
      zigRelative == '.' ||
      zigRelative == '..' ||
      zigRelative.startsWith('../') ||
      zigRelative.contains(r'\') ||
      zigRelative.contains(':')) {
    throw const FormatException(
      'Flutter Wasm marker must contain a project-relative zig_directory.',
    );
  }
  final zigDirectory = Directory(p.join(project.path, zigRelative));
  await _rejectSymlinkedPath(project, zigDirectory);
  final buildFile = File(p.join(zigDirectory.path, 'build.zig'));
  if (!await buildFile.exists()) {
    throw StateError('Missing Zig build file: ${buildFile.path}');
  }

  final packageConfig = File(
    p.join(project.path, '.dart_tool/package_config.json'),
  );
  if (!await packageConfig.exists()) {
    throw StateError(
      'Missing Dart package configuration: ${packageConfig.path}',
    );
  }
  final config = jsonDecode(await packageConfig.readAsString()) as Map;
  final packages = config['packages'] as List;
  final dartZig = packages.cast<Map>().where(
    (entry) => entry['name'] == 'dart_zig',
  );
  if (dartZig.isEmpty) {
    throw StateError('dart_zig is absent from package_config.json');
  }
  final rootUri = packageConfig.absolute.uri.resolve(
    dartZig.first['rootUri'] as String,
  );
  if (rootUri.scheme != 'file') {
    throw StateError('dart_zig package root must use a file URI: $rootUri');
  }
  final packageRoot = p.normalize(rootUri.toFilePath());
  final sdkZigSource = Directory(p.join(packageRoot, 'zig'));
  if (await FileSystemEntity.type(sdkZigSource.path, followLinks: false) !=
          FileSystemEntityType.directory ||
      !await File(p.join(sdkZigSource.path, 'build.zig')).exists()) {
    throw StateError('Missing dart_zig Zig sources at ${sdkZigSource.path}');
  }
  final sdkMirrorRelative = '.dart_tool/dart_zig/zig';

  final temp = await Directory.systemTemp.createTemp('dart_zig_flutter_');
  try {
    final snapshotProject = Directory(p.join(temp.path, 'project'));
    final snapshotApp = Directory(p.join(snapshotProject.path, zigRelative));
    final snapshotSdk = Directory(
      p.join(snapshotProject.path, sdkMirrorRelative),
    );
    await _copyTree(zigDirectory, snapshotApp);
    await _copyTree(sdkZigSource, snapshotSdk);
    final snapshotAppFiles = await _sourceFiles(snapshotApp);
    final snapshotSdkFiles = await _sourceFiles(snapshotSdk);
    await _validateDependencies(snapshotApp, snapshotSdk, snapshotSdk, [
      ...snapshotAppFiles,
      ...snapshotSdkFiles,
    ]);
    final appInputs = _originalPaths(
      snapshotApp,
      zigDirectory,
      snapshotAppFiles,
    );
    final sdkInputs = _originalPaths(
      snapshotSdk,
      sdkZigSource,
      snapshotSdkFiles,
    );
    final snapshotBuildFile = File(p.join(snapshotApp.path, 'build.zig'));
    final result = await Process.run('zig', [
      'build',
      'wasm',
      '--build-file',
      snapshotBuildFile.path,
      '--prefix',
      temp.path,
      '-Doptimize=ReleaseSafe',
    ], workingDirectory: snapshotProject.path);
    if (result.exitCode != 0) {
      throw StateError(
        'zig build wasm failed (${result.exitCode}): ${result.stderr}',
      );
    }
    final wasm = File(p.join(temp.path, 'bin', '$artifactName.wasm'));
    if (!await wasm.exists()) {
      throw StateError('zig build wasm did not produce bin/$artifactName.wasm');
    }
    await output.parent.create(recursive: true);
    await wasm.copy(output.path);
    await File('${output.path}.d').writeAsString(
      '${_depEscape(output.path)}: ${[...appInputs, ...sdkInputs, packageConfig.path].map(_depEscape).join(' ')}\n',
    );
  } finally {
    await temp.delete(recursive: true);
  }
}

List<String> _originalPaths(
  Directory snapshot,
  Directory original,
  List<String> snapshotPaths,
) => snapshotPaths
    .map((path) => p.join(original.path, p.relative(path, from: snapshot.path)))
    .toList();

Map<String, String> _parseArguments(List<String> arguments) {
  final result = <String, String>{};
  for (final argument in arguments) {
    final separator = argument.indexOf('=');
    if (separator <= 2 || !argument.startsWith('--')) {
      throw FormatException('Expected --name=value: $argument');
    }
    final key = argument.substring(0, separator);
    final value = argument.substring(separator + 1);
    if (!const {'--input', '--output', '--name'}.contains(key) ||
        value.isEmpty ||
        result.containsKey(key)) {
      throw FormatException('Invalid or duplicate transformer option: $key');
    }
    result[key] = value;
  }
  for (final key in const ['--input', '--output', '--name']) {
    if (result[key] == null) throw FormatException('Missing required $key');
  }
  return result;
}

Future<void> _rejectSymlinkedPath(Directory root, Directory target) async {
  var current = root.absolute;
  final rootType = await FileSystemEntity.type(
    current.path,
    followLinks: false,
  );
  if (rootType != FileSystemEntityType.directory) {
    throw StateError('Project root must be a real directory: ${current.path}');
  }
  for (final segment in p.split(p.relative(target.path, from: current.path))) {
    current = Directory(p.join(current.path, segment));
    final type = await FileSystemEntity.type(current.path, followLinks: false);
    if (type == FileSystemEntityType.link) {
      throw StateError(
        'Symlinked Zig project paths are unsupported: ${current.path}',
      );
    }
    if (current.path == target.path && type != FileSystemEntityType.directory) {
      throw StateError(
        'Zig directory must be a real project directory: ${target.path}',
      );
    }
  }
}

Future<List<String>> _sourceFiles(Directory root) async {
  final files = <String>[root.absolute.path];
  await for (final entity in root.list(recursive: true, followLinks: false)) {
    final relative = p
        .relative(entity.path, from: root.path)
        .split(p.separator);
    if (relative.any(
      (part) => const {'.zig-cache', 'zig-out', '.dart_tool'}.contains(part),
    )) {
      continue;
    }
    if (await FileSystemEntity.type(entity.path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw StateError(
        'Symlinked Zig build inputs are unsupported: ${entity.path}',
      );
    }
    if (entity is Directory || entity is File) files.add(entity.absolute.path);
  }
  files.sort();
  return files;
}

Future<void> _copyTree(Directory source, Directory destination) async {
  await destination.create(recursive: true);
  await for (final entity in source.list(recursive: true, followLinks: false)) {
    final relative = p.relative(entity.path, from: source.path);
    final parts = relative.split(p.separator);
    if (parts.any(
      (part) => const {'.zig-cache', 'zig-out', '.dart_tool'}.contains(part),
    )) {
      continue;
    }
    if (await FileSystemEntity.type(entity.path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw StateError(
        'Symlinked Zig SDK inputs are unsupported: ${entity.path}',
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

Future<void> _validateDependencies(
  Directory app,
  Directory sdk,
  Directory sdkMirror,
  List<String> sourceFiles,
) async {
  for (final filePath in sourceFiles.where((path) => path.endsWith('.zon'))) {
    final isSdkManifest =
        filePath == sdk.path || p.isWithin(sdk.path, filePath);
    final contents = await File(filePath).readAsString();
    if (RegExp(r'\.url\s*=').hasMatch(contents)) {
      throw StateError('URL-based Zig dependencies are unsupported: $filePath');
    }
    for (final match in RegExp(
      r'\.path\s*=\s*"([^"]+)"',
    ).allMatches(contents)) {
      final dependency = match.group(1)!;
      final resolved = p.normalize(p.join(p.dirname(filePath), dependency));
      final insideSdk = resolved == sdk.path || p.isWithin(sdk.path, resolved);
      final insideSdkMirror =
          resolved == sdkMirror.path || p.isWithin(sdkMirror.path, resolved);
      final insideApp = resolved == app.path || p.isWithin(app.path, resolved);
      final ownerRoot = isSdkManifest ? sdk : app;
      final withinOwner =
          resolved == ownerRoot.path || p.isWithin(ownerRoot.path, resolved);
      final excluded =
          withinOwner &&
          _hasExcludedPathPart(p.relative(resolved, from: ownerRoot.path));
      final validRoot = isSdkManifest
          ? insideSdk
          : insideApp || insideSdkMirror;
      if (p.isAbsolute(dependency) ||
          p.normalize(dependency) != dependency ||
          excluded ||
          !validRoot) {
        throw StateError(
          'Untracked Zig dependency "$dependency" in $filePath; '
          'keep dependencies inside zig_directory or the dart_zig SDK mirror.',
        );
      }
    }
  }
}

bool _hasExcludedPathPart(String path) => p
    .split(p.normalize(path))
    .any(
      (part) => const {'.zig-cache', 'zig-out', '.dart_tool'}.contains(part),
    );

String _depEscape(String path) => path
    .replaceAll(r'\', r'\\')
    .replaceAll(' ', r'\ ')
    .replaceAll('#', r'\#')
    .replaceAll(':', r'\:');
