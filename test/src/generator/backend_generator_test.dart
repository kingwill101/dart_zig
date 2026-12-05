import 'dart:io';

import 'package:dart_zig/src/generator/backend_generator.dart';
import 'package:native_toolchain_zig/native_toolchain_zig.dart';
import 'package:test/test.dart';

void main() {
  test(
    'native and Web factories expose only options and diagnostics',
    () async {
      final project = Directory.systemTemp.createTempSync('dart_zig_backend_');
      addTearDown(() => project.deleteSync(recursive: true));
      Directory('${project.path}/zig/src').createSync(recursive: true);
      Directory('${project.path}/web').createSync();
      File('${project.path}/zig/src/exports.zig').writeAsStringSync(
        'export fn add(a: i32, b: i32) i32 { return a + b; }\n',
      );
      final bindings = await generateBindingsSource(
        ZigBindingsOptions(
          packageRoot: project.path,
          zigDirectory: 'zig',
          rootSourceFile: 'src/exports.zig',
          output: 'lib/src/ffi.g.dart',
          assetId: 'package:fixture/fixture.dart',
          linkLibc: false,
        ),
      );
      await generateBackend(project: project, functions: bindings.functions);
      for (final name in ['runtime_bindings.g.dart', 'web_bindings.g.dart']) {
        final source = File('${project.path}/lib/src/generated/$name')
            .readAsStringSync();
        if (name == 'runtime_bindings.g.dart') {
          expect(source, contains('get bufferFinalizerFunction'));
          expect(
            source,
            contains('ffi.Native.addressOf(native.dz_buffer_release)'),
          );
        }
        final factory = source.substring(
          source.indexOf('dz.NativeSession createSession'),
        );
        final signature = factory.substring(0, factory.indexOf('})'));
        expect(
          signature,
          contains('dz.SessionOptions options = const dz.SessionOptions()'),
        );
        expect(signature, contains('dz.DiagnosticSink? onDiagnostic'));
        for (final removed in [
          'transport',
          'stopExternal',
          'maxPending',
          'maxBytes',
          'queueCapacity',
          'workers',
          'batchSize',
        ]) {
          expect(signature, isNot(contains(removed)));
        }
        expect(factory, contains('options: options'));
        expect(factory, contains('onDiagnostic: onDiagnostic'));
        expect(
          factory.contains('bindings: const _AssetBindings()'),
          name == 'runtime_bindings.g.dart',
        );
      }
    },
  );
}
