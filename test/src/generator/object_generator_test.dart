import 'dart:io';
import 'dart:isolate';

import 'package:dart_zig/src/generator/protocol_generator.dart';
import 'package:test/test.dart';

void main() {
  late Directory project;
  late Directory shared;
  late File source;
  setUp(() async {
    project = await Directory.systemTemp.createTemp('dart_zig_objects_');
    final library = await Isolate.resolvePackageUri(
      Uri.parse('package:dart_zig/dart_zig.dart'),
    );
    shared = Directory.fromUri(library!.resolve('../zig/'));
    source = File('${project.path}/zig/src/handlers.zig')
      ..createSync(recursive: true);
  });
  tearDown(() => project.delete(recursive: true));

  test('objects-only API permits pointer-sized private state', () async {
    source.writeAsStringSync('''
pub const objects = .{ .Counter = Counter };
const Counter = struct {
    value: usize,
    pub fn init() @This() { return .{ .value = 42 }; }
    pub fn read(self: *const @This()) u32 { return @intCast(self.value); }
};
''');
    await generateProtocol(project: project, sharedZigDir: shared);
    final output = File('${project.path}/lib/src/generated/api.g.dart')
        .readAsStringSync();
    expect(output, contains('Future<Counter> createCounter()'));
    expect(output, contains('Future<int> read({Duration? timeout})'));
    expect(output, contains('Future<void> close()'));
  });

  for (final type in ['usize', 'isize', 'struct { value: usize }']) {
    test('rejects nonportable object wire input $type', () async {
      source.writeAsStringSync('''
pub const objects = .{ .Counter = Counter };
const Counter = struct {
    pub fn init(_: $type) @This() { return .{}; }
};
''');
      await expectLater(
        generateProtocol(project: project, sharedZigDir: shared),
        throwsA(
          isA<ProcessException>().having(
            (error) => error.message,
            'diagnostic',
            contains('fixed-width integers'),
          ),
        ),
      );
    });
  }

  test('rejects pointer-sized method results', () async {
    source.writeAsStringSync('''
pub const objects = .{ .Counter = Counter };
const Counter = struct {
    pub fn init() @This() { return .{}; }
    pub fn read(_: *const @This()) usize { return 0; }
};
''');
    await expectLater(
      generateProtocol(project: project, sharedZigDir: shared),
      throwsA(
        isA<ProcessException>().having(
          (error) => error.message,
          'diagnostic',
          contains('fixed-width integers'),
        ),
      ),
    );
  });

  test('ordinary handlers use the same portable integer rule', () async {
    source.writeAsStringSync('pub fn read() usize { return 0; }');
    await expectLater(
      generateProtocol(project: project, sharedZigDir: shared),
      throwsA(
        isA<ProcessException>().having(
          (error) => error.message,
          'diagnostic',
          contains('fixed-width integers'),
        ),
      ),
    );
  });
}
