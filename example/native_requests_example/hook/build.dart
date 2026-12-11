import 'package:dart_zig/build.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_zig/native_toolchain_zig.dart';

Future<void> main(List<String> args) async {
  await build(args, (input, output) async {
    await checkZigVersion();
    await ZigBuilder(
      assetName: 'native_requests_example.dart',
      libraryName: 'native_requests_example',
      zigDir: 'zig',
    ).run(
      input: input,
      output: output,
      logger: Logger('native_requests_example'),
    );
  });
}
