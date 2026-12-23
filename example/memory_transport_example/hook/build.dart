import 'package:dart_zig/build.dart';

Future<void> main(List<String> args) async {
  await buildZigAsset(
    args,
    libraryName: 'memory_transport_example',
    prepareSources: false,
  );
}
