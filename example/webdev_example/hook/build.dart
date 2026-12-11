import 'dart:io';

import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:dart_zig/build.dart';
import 'package:native_toolchain_zig/native_toolchain_zig.dart';

Future<void> main(List<String> args) async {
  await build(args, (input, output) async {
    output.dependencies.add(input.packageRoot.resolve('pubspec.yaml'));
    await checkZigVersion();
    await prepareZigSources(project: Directory.fromUri(input.packageRoot));
    await ZigBuilder(
      assetName: 'webdev_example.dart',
      libraryName: 'webdev_example',
      zigDir: 'zig',
    ).run(input: input, output: output, logger: Logger('webdev_example'));
  });
}
