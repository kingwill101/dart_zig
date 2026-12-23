import 'package:dart_zig/build.dart';

Future<void> main(List<String> args) async {
  await buildZigAsset(
    args,
    libraryName: 'streams_example',
    prepareSources: false,
  );
}
