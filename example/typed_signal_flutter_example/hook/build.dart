import 'package:dart_zig/build.dart';

Future<void> main(List<String> args) async {
  await buildZigAsset(
    args,
    libraryName: 'typed_signal_flutter_example',
    prepareSources: false,
  );
}
