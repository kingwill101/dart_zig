import 'dart:io';
import 'dart:isolate';

import 'src/generator/api_source.dart';

export 'src/zig_version.dart' show checkZigVersion;

/// Refreshes the Zig sources used by an initialized dart_zig project.
///
/// Only the package's public build inputs are copied; pub caches and build
/// output are never mirrored.
Future<void> prepareZigSources({required Directory project}) async {
  refreshManagedSourceConfig(project);
  final packageUri = await Isolate.resolvePackageUri(
    Uri.parse('package:dart_zig/dart_zig.dart'),
  );
  if (packageUri == null) {
    throw StateError('Cannot locate the dart_zig package');
  }
  final sourceRoot = Directory.fromUri(packageUri.resolve('../zig/'));
  final destination = Directory('${project.path}/.dart_tool/dart_zig/zig');
  var directory = project.absolute;
  for (final segment in const ['.dart_tool', 'dart_zig', 'zig']) {
    directory = Directory('${directory.path}/$segment');
    final type = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.link ||
        (type != FileSystemEntityType.notFound &&
            type != FileSystemEntityType.directory)) {
      throw StateError(
        'Refusing to write through non-directory ${directory.path}',
      );
    }
    await directory.create();
  }

  const entries = ['build.zig', 'build.zig.zon', 'src', 'vendor'];
  final expected = <String>{};
  for (final entry in entries) {
    final source = FileSystemEntity.typeSync('${sourceRoot.path}/$entry');
    if (source == FileSystemEntityType.notFound) {
      throw StateError('Missing dart_zig build input: $entry');
    }
    await _copyEntry(
      '${sourceRoot.path}/$entry',
      '${destination.path}/$entry',
      entry,
      expected,
    );
  }
  final stale = <FileSystemEntity>[];
  await for (final entity in destination.list(
    recursive: true,
    followLinks: false,
  )) {
    final relative = entity.path.substring(destination.path.length + 1);
    if (!expected.contains(relative)) stale.add(entity);
  }
  stale.sort((a, b) => b.path.length.compareTo(a.path.length));
  for (final entity in stale) {
    if (await FileSystemEntity.type(entity.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      await entity.delete(recursive: true);
    }
  }
}

Future<void> _copyEntry(
  String source,
  String target,
  String relative,
  Set<String> expected,
) async {
  final type = await FileSystemEntity.type(source, followLinks: false);
  if (type == FileSystemEntityType.link ||
      type == FileSystemEntityType.notFound) {
    return;
  }
  if (type == FileSystemEntityType.directory) {
    expected.add(relative);
    final targetType = await FileSystemEntity.type(target, followLinks: false);
    if (targetType != FileSystemEntityType.directory &&
        targetType != FileSystemEntityType.notFound) {
      throw StateError('Refusing to write through non-directory $target');
    }
    await Directory(target).create(recursive: true);
    await for (final child in Directory(source).list(followLinks: false)) {
      final name = child.uri.pathSegments.where((part) => part.isNotEmpty).last;
      if (const {'.zig-cache', 'zig-out', '.dart_tool'}.contains(name)) {
        continue;
      }
      await _copyEntry(
        child.path,
        '$target/$name',
        '$relative/$name',
        expected,
      );
    }
  } else if (type == FileSystemEntityType.file) {
    expected.add(relative);
    final from = File(source);
    final to = File(target);
    await to.parent.create(recursive: true);
    await _removeLinkIfPresent(target);
    if (!await to.exists() ||
        await from.length() != await to.length() ||
        !_same(await from.readAsBytes(), await to.readAsBytes())) {
      await from.copy(target);
    }
  }
}

Future<void> _removeLinkIfPresent(String path) async {
  if (await FileSystemEntity.type(path, followLinks: false) ==
      FileSystemEntityType.link) {
    await Link(path).delete();
  }
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
