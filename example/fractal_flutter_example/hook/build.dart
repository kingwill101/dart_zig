import 'package:dart_zig/build.dart';

Future<void> main(List<String> args) async {
  await buildZigAsset(
    args,
    libraryName: 'fractal_flutter_example',
    prepareSources: false,
    optimization: Optimization.releaseFast,
  );
}
