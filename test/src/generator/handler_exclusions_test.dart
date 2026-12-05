import 'dart:io';
import 'dart:isolate';

import 'package:dart_zig/src/generator/protocol_generator.dart';
import 'package:test/test.dart';

void main() {
  group('typed handler exclusions', () {
    Future<(Directory, Directory)> setup(String source) async {
      final project = await Directory.systemTemp.createTemp('dz_exclusions_');
      addTearDown(() => project.delete(recursive: true));
      final handlers = File('${project.path}/zig/src/handlers.zig')
        ..createSync(recursive: true);
      await handlers.writeAsString(source);
      final library = await Isolate.resolvePackageUri(
        Uri.parse('package:dart_zig/dart_zig.dart'),
      );
      return (project, Directory.fromUri(library!.resolve('../zig/')));
    }

    Future<String> generate((Directory, Directory) fixture) async {
      await generateProtocol(project: fixture.$1, sharedZigDir: fixture.$2);
      return File('${fixture.$1.path}/lib/src/generated/api.g.dart')
          .readAsString();
    }

    test('excludes generic helpers from reflected routes', () async {
      final fixture = await setup('''
pub const dart_zig_options = .{ .exclude = .{"debugHelper"} };
pub fn health() bool { return true; }
pub fn debugHelper(_: anytype) void {}
''');
      final generated = await generate(fixture);
      expect(generated, contains('health'));
      expect(generated, isNot(contains('debugHelper')));
    });

    test('allows an empty exclusion list', () async {
      final fixture = await setup('''
pub const dart_zig_options = .{ .exclude = .{} };
pub fn health() bool { return true; }
''');
      expect(await generate(fixture), contains('health'));
    });

    test('excludes multiple helpers with different-length names', () async {
      final fixture = await setup('''
pub const dart_zig_options = .{ .exclude = .{"debugHelper", "inspect"} };
pub fn health() bool { return true; }
pub fn debugHelper(_: anytype) void {}
pub fn inspect(_: anytype) void {}
''');
      final generated = await generate(fixture);
      expect(generated, contains('health'));
      expect(generated, isNot(contains('debugHelper')));
      expect(generated, isNot(contains('inspect')));
    });

    test('rejects misspelled option names', () async {
      final fixture = await setup('''
pub const dart_zig_options = .{ .exlude = .{"health"} };
pub fn health() bool { return true; }
''');
      await expectLater(
        generate(fixture),
        throwsA(
          isA<ProcessException>().having(
            (error) => error.message,
            'message',
            contains("Unknown dart_zig_options field 'exlude'"),
          ),
        ),
      );
    });

    test('supports large same-prefix exclusion lists', () async {
      final names = List.generate(
        100,
        (i) => 'debugHelper${i.toString().padLeft(3, '0')}',
      );
      final fixture = await setup('''
pub const dart_zig_options = .{ .exclude = .{${names.map((name) => '"$name"').join(',')}} };
pub fn health() bool { return true; }
${names.map((name) => 'pub fn $name(_: anytype) void {}').join('\n')}
''');
      final generated = await generate(fixture);
      expect(generated, contains('health'));
      expect(generated, isNot(contains('debugHelper')));
    });

    test('requires at least one route after exclusions', () async {
      final fixture = await setup('''
pub const dart_zig_options = .{ .exclude = .{"helper"} };
pub fn helper(_: anytype) void {}
''');
      await expectLater(generate(fixture), throwsFormatException);
    });

    for (final invalid in <(String, String)>[
      (' .{"health", "health"}', 'Duplicate dart_zig_options.exclude'),
      (' .{"missing"}', 'no declaration'),
      (' .{"events"}', 'not a function'),
      (' .{"dispatch"}', "exclusion 'dispatch'"),
    ]) {
      test('rejects invalid exclusions: ${invalid.$2}', () async {
        final fixture = await setup('''
pub const dart_zig_options = .{ .exclude =${invalid.$1} };
pub const events = .{};
pub fn health() bool { return true; }
''');
        await expectLater(
          generate(fixture),
          throwsA(
            isA<ProcessException>().having(
              (error) => error.message,
              'message',
              contains(invalid.$2),
            ),
          ),
        );
      });
    }

    test('validates exclusions in event-only modules', () async {
      final fixture = await setup('''
pub const dart_zig_options = .{ .exclude = .{"typo"} };
pub const events = .{};
''');
      await expectLater(
        generate(fixture),
        throwsA(
          isA<ProcessException>().having(
            (error) => error.message,
            'message',
            contains('no declaration'),
          ),
        ),
      );
    });
  });
}
