import 'dart:convert';

import 'package:build/build.dart';
import 'package:glob/glob.dart';
import 'package:path/path.dart' as p;

Builder zigSourcesBuilder(BuilderOptions options) => _ZigSourcesBuilder();

class _ZigSourcesBuilder implements Builder {
  static const output = 'dart_zig_sources.bundle';

  @override
  Map<String, List<String>> get buildExtensions => const {
    '^zig/build.zig': [output],
  };

  @override
  Future<void> build(BuildStep step) async {
    if (step.inputId.package != 'dart_zig') return;
    final files = <String, String>{};
    final assets = await step.findAssets(Glob('zig/**')).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final id in assets) {
      final relative = p.posix.relative(id.path, from: 'zig');
      if (relative
          .split('/')
          .any((part) => part == '.zig-cache' || part == 'zig-out')) {
        continue;
      }
      files[relative] = base64Encode(await step.readAsBytes(id));
    }
    await step.writeAsString(
      AssetId(step.inputId.package, output),
      jsonEncode(files),
    );
  }
}
