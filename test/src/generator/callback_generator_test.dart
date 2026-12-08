import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dart_zig/src/generator/protocol_generator.dart';
import 'package:test/test.dart';

void main() {
  late Directory project;
  late Directory shared;
  late File source;

  setUp(() async {
    project = await Directory.systemTemp.createTemp('dart_zig_callbacks_');
    final library = await Isolate.resolvePackageUri(
      Uri.parse('package:dart_zig/dart_zig.dart'),
    );
    shared = Directory.fromUri(library!.resolve('../zig/'));
    source = File('${project.path}/zig/src/handlers.zig')
      ..createSync(recursive: true);
  });
  tearDown(() => project.delete(recursive: true));

  test('callback signatures and private codecs compile alongside colliding event names', () async {
    source.writeAsStringSync('''
const dz = @import("dart_zig");
pub const events = dz.events.define(.{
    .unaryCallback0Input = dz.signal(u8),
    .callbackSession = dz.signal(u8),
});
pub fn unary(context: *dz.Context, callback: dz.Callback(u8, u8)) !dz.Deferred(u8) {
    return callback.call(context, 7);
}
pub fn empty(context: *dz.Context, callback: dz.Callback(void, void)) !dz.Deferred(void) {
    return callback.call(context, {});
}
pub const Record = struct { value: i32, child: struct { text: dz.protocol.Text } };
pub fn record(context: *dz.Context, value: Record, callback: dz.Callback(Record, Record)) !dz.Deferred(Record) {
    return callback.call(context, value);
}
''');
    await generateProtocol(project: project, sharedZigDir: shared);
    final output = File('${project.path}/lib/src/generated/api.g.dart');
    final generated = output.readAsStringSync();
    expect(generated, contains('FutureOr<int> Function(int) request'));
    expect(generated, contains('FutureOr<void> Function() request'));
    expect(generated, contains(r'_Unary$Callback0$InputCodec'));
    expect(generated, contains('_UnaryCallback0InputCodec'));
    expect(generated, contains('registration.dispose()'));

    // Resolve the same dependencies as the root without downloading a test package.
    final configUri = Directory.current.absolute.uri.resolve(
      '.dart_tool/package_config.json',
    );
    final config = jsonDecode(
      File.fromUri(configUri).readAsStringSync(),
    ) as Map<String, dynamic>;
    for (final package in config['packages'] as List<dynamic>) {
      package['rootUri'] = configUri
          .resolve(package['rootUri'] as String)
          .toString();
    }
    final configFile = File('${project.path}/.dart_tool/package_config.json')
      ..createSync(recursive: true);
    configFile.writeAsStringSync(jsonEncode(config));
    final analysis = await Process.run('dart', ['analyze', output.path]);
    expect(
      analysis.exitCode,
      0,
      reason: '${analysis.stdout}${analysis.stderr}',
    );
  });

  for (final stateType in [
    '[]const u8',
    '?dz.protocol.Text',
    '[1][]const u8',
    'union(enum) { text: dz.protocol.Text, number: u8 }',
    '@Vector(2, [*]const u8)',
  ]) {
    test(
      'continuation compilation rejects borrowed state $stateType',
      () async {
        source.writeAsStringSync('''
const dz = @import("dart_zig");
const State = struct { value: $stateType };
fn finish(_: *dz.Context, _: State, reply: u8) u8 { return reply; }
pub fn unsafe(context: *dz.Context, callback: dz.Callback(u8, u8)) !dz.Deferred(u8) {
    return callback.then(context, 1, State{ .value = undefined }, finish);
}
test "instantiate handler" {
    var context: dz.Context = undefined;
    try dz.handlers.dispatch(@This(), @import("std").testing.allocator,
        &context, .call, dz.handlers.routeId("unsafe"), &.{ 1, 0, 0, 0 });
}
''');
        final compiled = await Process.run('zig', [
          'test',
          '-fno-emit-bin',
          '--dep',
          'dart_zig',
          '-Mroot=${source.path}',
          '-Mdart_zig=${shared.path}/src/root.zig',
        ]);
        expect(compiled.exitCode, isNot(0));
        expect(
          compiled.stderr,
          contains('Callback continuation state cannot contain borrowed'),
        );
      },
    );
  }

  for (final declaration in [
    'pub fn invalid(_: dz.Callback(u8, u8)) u8 { return 1; }',
    'pub fn invalid(_: struct { callback: dz.Callback(u8, u8) }) void {}',
  ]) {
    test('rejects unsupported callback placement: $declaration', () async {
      source.writeAsStringSync(
        'const dz = @import("dart_zig");\n$declaration\n',
      );
      await expectLater(
        generateProtocol(project: project, sharedZigDir: shared),
        throwsA(
          isA<ProcessException>().having(
            (error) => error.message.toLowerCase(),
            'message',
            contains('callback'),
          ),
        ),
      );
    });
  }
}
