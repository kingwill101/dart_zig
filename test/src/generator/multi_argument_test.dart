import 'dart:io';
import 'dart:isolate';

import 'package:dart_zig/src/generator/protocol_generator.dart';
import 'package:test/test.dart';

void main() {
  test('generates many positional routes and a wide signature', () async {
    final project = await Directory.systemTemp.createTemp('dart_zig_wide_');
    addTearDown(() => project.delete(recursive: true));
    final handlers = File('${project.path}/zig/src/handlers.zig')
      ..createSync(recursive: true);
    handlers.writeAsStringSync(
      [
        for (var i = 0; i < 40; i++)
          'pub fn route$i(_: u8, _: u8, _: u8, _: u8) u8 { return 0; }',
        'pub fn wide(${List.filled(48, '_: u8').join(', ')}) u8 { return 0; }',
      ].join('\n'),
    );
    final library = await Isolate.resolvePackageUri(
      Uri.parse('package:dart_zig/dart_zig.dart'),
    );
    await generateProtocol(
      project: project,
      sharedZigDir: Directory.fromUri(library!.resolve('../zig/')),
    );
    final generated = File('${project.path}/lib/src/generated/api.g.dart')
        .readAsStringSync();
    expect(generated, contains('Future<int> route39('));
    expect(generated, contains('int arg47,'));
  });

  for (final request in ['[]const u8', 'struct { data: dz.protocol.Text }']) {
    test('multi-input streams reject borrowed $request', () async {
      final project = await Directory.systemTemp.createTemp('dart_zig_borrow_');
      addTearDown(() => project.delete(recursive: true));
      final handlers = File('${project.path}/zig/src/handlers.zig')
        ..createSync(recursive: true);
      handlers.writeAsStringSync('''
const dz = @import("dart_zig");
pub fn unsafeStream(_: u8, _: $request) Iterator { return .{}; }
pub const Iterator = struct {
    pub const Item = u8;
    pub fn next(_: *@This()) !?u8 { return null; }
};
test "instantiate runtime dispatch" {
    try dz.handlers.dispatch(
        @This(), @import("std").testing.allocator,
        @as(*dz.Context, undefined), .stream_start,
        dz.handlers.routeId("unsafeStream"), &.{},
    );
}
''');
      final library = await Isolate.resolvePackageUri(
        Uri.parse('package:dart_zig/dart_zig.dart'),
      );
      await expectLater(
        generateProtocol(
          project: project,
          sharedZigDir: Directory.fromUri(library!.resolve('../zig/')),
        ),
        throwsA(
          isA<ProcessException>().having(
            (error) => error.message,
            'message',
            contains('Stream requests cannot contain borrowed slices'),
          ),
        ),
      );
      final compiled = await Process.run('zig', [
        'test',
        '-fno-emit-bin',
        '--dep',
        'dart_zig',
        '-Mroot=${handlers.path}',
        '-Mdart_zig=${Directory.fromUri(library.resolve('../zig/')).path}/src/root.zig',
      ]);
      expect(compiled.exitCode, isNot(0));
      expect(
        compiled.stderr,
        contains('Stream requests cannot contain borrowed slices'),
      );
    });
  }

  test(
    'generates positional calls and preserves a single request record',
    () async {
      final project = await Directory.systemTemp.createTemp('dart_zig_multi_');
      addTearDown(() => project.delete(recursive: true));
      final handlers = File('${project.path}/zig/src/handlers.zig')
        ..createSync(recursive: true);
      handlers.writeAsStringSync('''
const dz = @import("dart_zig");
pub const AddRequest = struct { a: i64, b: i64 };
pub fn add(a: i64, b: i64) !i64 { return a + b; }
pub fn addRecord(request: AddRequest) !i64 { return request.a + request.b; }
pub fn contextual(context: *dz.Context, a: i64, b: i64) !i64 {
    _ = context;
    return a - b;
}
pub fn mixed(_: bool, _: u32, _: dz.protocol.Text) void {}
pub fn range(_: u8, _: u8) Iterator { return .{}; }
pub const Iterator = struct {
    pub const Item = u8;
    pub fn next(_: *@This()) !?u8 { return null; }
};
''');
      final library = await Isolate.resolvePackageUri(
        Uri.parse('package:dart_zig/dart_zig.dart'),
      );
      await generateProtocol(
        project: project,
        sharedZigDir: Directory.fromUri(library!.resolve('../zig/')),
      );
      final generated = File('${project.path}/lib/src/generated/api.g.dart')
          .readAsStringSync();
      expect(
        generated,
        contains('add(int arg0, int arg1, {Duration? timeout})'),
      );
      expect(
        generated,
        contains('startAdd(int arg0, int arg1, {Duration? timeout})'),
      );
      expect(
        generated,
        contains('contextual(int arg0, int arg1, {Duration? timeout})'),
      );
      expect(
        generated,
        contains('addRecord(({int a, int b}) request, {Duration? timeout})'),
      );
      expect(generated, contains('(arg0: arg0, arg1: arg1)'));
      expect(generated, contains('Stream<int> range(int arg0, int arg1,'));
      expect(generated, contains('bool arg0,'));
      expect(generated, contains('String arg2,'));
    },
  );
}
