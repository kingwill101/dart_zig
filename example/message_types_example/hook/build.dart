import 'package:dart_zig/build.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_zig/native_toolchain_zig.dart';

Future<void> main(List<String> args) async {
  await build(args, (input, output) async {
    await checkZigVersion();
    await ZigBuilder(
      assetName: 'message_types_example.dart',
      libraryName: 'message_types_example',
      zigDir: 'zig',
    ).run(
      input: input,
      output: output,
      logger: Logger('message_types_example'),
    );
  });
}
