import 'dart:io';
import 'dart:isolate';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

import 'src/generator/api_source.dart';
import 'src/generator/project_initializer.dart';

export 'src/zig_version.dart' show checkZigVersion;

/// Refreshes the Zig sources used by an initialized dart_zig project.
///
/// Only the package's public build inputs are copied; pub caches and build
/// output are never mirrored. Managed files marked by dart_zig (the source
/// selector and `zig/build.zig`) are refreshed to the current templates.
Future<void> prepareZigSources({required Directory project}) async {
  refreshManagedSourceConfig(project);
  refreshManagedBuild(project);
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

/// Computes the Zig build arguments needed for an Android target.
///
/// Returns an empty list for non-Android targets. For Android it
/// resolves the NDK from `ANDROID_NDK_HOME`, or from the newest NDK
/// under `ANDROID_HOME`, and returns `-Dndk=...` plus
/// `-Dandroid-api=<target NDK API>`. Pass the result as
/// `extraArguments` to `ZigBuilder`. The generated `build.zig` picks
/// the sysroot API directory nearest to (but not above) the target.
///
/// Zig no longer bundles Android libc stubs, so the generated
/// `build.zig` turns those values into a generated libc stub file.
List<String> androidExtraArguments(BuildInput input) {
  if (!input.config.buildCodeAssets) return const [];
  final code = input.config.code;
  if (code.targetOS != OS.android) return const [];
  return [
    '-Dndk=${_resolveAndroidNdk(input.packageRoot)}',
    '-Dandroid-api=${code.android.targetNdkApi}',
  ];
}

String _resolveAndroidNdk(Uri packageRoot) {
  final env = Platform.environment;
  for (final name in const [
    'ANDROID_NDK_HOME',
    'ANDROID_NDK_ROOT',
    'NDK_HOME',
  ]) {
    final value = env[name];
    if (value != null && value.isNotEmpty) return value;
  }

  final localProperties = _readLocalProperties(packageRoot);
  final sdk =
      _firstNonEmpty([
        env['ANDROID_HOME'],
        env['ANDROID_SDK_ROOT'],
        localProperties['sdk.dir'],
      ]) ??
      _defaultAndroidSdk();
  if (sdk != null) {
    final ndk = _newestNdk('$sdk/ndk');
    if (ndk != null) return ndk;
    final fromProperties = localProperties['ndk.dir'];
    if (fromProperties != null && fromProperties.isNotEmpty) {
      return fromProperties;
    }
  }
  throw StateError(
    'Android NDK not found. Set ANDROID_NDK_HOME to the NDK folder, '
    'or ANDROID_HOME to the SDK folder, before building for Android.',
  );
}

String? _firstNonEmpty(List<String?> values) {
  for (final value in values) {
    if (value != null && value.isNotEmpty) return value;
  }
  return null;
}

Map<String, String> _readLocalProperties(Uri packageRoot) {
  final directory = Directory.fromUri(packageRoot);
  final file = File.fromUri(directory.uri.resolve('android/local.properties'));
  if (!file.existsSync()) return const {};
  final properties = <String, String>{};
  for (final line in file.readAsLinesSync()) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
    final separator = trimmed.indexOf('=');
    if (separator <= 0) continue;
    properties[trimmed.substring(0, separator).trim()] = trimmed
        .substring(separator + 1)
        .trim();
  }
  return properties;
}

String? _newestNdk(String path) {
  final ndkRoot = Directory(path);
  if (!ndkRoot.existsSync()) return null;
  final versions =
      ndkRoot
          .listSync()
          .whereType<Directory>()
          .map((d) => d.uri.pathSegments.where((s) => s.isNotEmpty).last)
          .toList()
        ..sort();
  return versions.isEmpty ? null : '${ndkRoot.path}/${versions.last}';
}

String? _defaultAndroidSdk() {
  final home = Platform.environment['HOME'];
  if (home == null || home.isEmpty) return null;
  for (final candidate in ['$home/Android/Sdk', '$home/Library/Android/sdk']) {
    if (Directory(candidate).existsSync()) return candidate;
  }
  return null;
}
