import 'dart:io';
import 'dart:isolate';

import 'package:dart_zig/src/generator/protocol_generator.dart';
import 'package:test/test.dart';

void main() {
  group('generateProtocol', () {
    Future<Directory> projectFor(String source) async {
      final project = await Directory.systemTemp.createTemp(
        'dart_zig_handlers_',
      );
      addTearDown(() => project.delete(recursive: true));
      final file = File('${project.path}/zig/src/handlers.zig');
      await file.parent.create(recursive: true);
      await file.writeAsString(source);
      return project;
    }

    Future<void> generate(Directory project) async {
      final library = await Isolate.resolvePackageUri(
        Uri.parse('package:dart_zig/dart_zig.dart'),
      );
      await generateProtocol(
        project: project,
        sharedZigDir: Directory.fromUri(library!.resolve('../zig/')),
      );
    }

    test(
      'bound events generate exactly the same routes as legacy specs',
      () async {
        const fields = '''
  .notifications = dz.signal(dz.protocol.Text),
  .updates = dz.state(u32),
  .legacy = .{ .id = 77, .kind = dz.protocol.RouteKind.signal, .message = bool },
  .highId = .{ .id = 4294967282, .kind = dz.protocol.RouteKind.signal, .message = u8 },
''';
        Future<String> sourceFor(String declaration) async {
          final project = await projectFor(
            'const dz = @import("dart_zig");\n'
            'pub const events = $declaration;\n',
          );
          await generate(project);
          return File('${project.path}/lib/src/generated/api.g.dart')
              .readAsString();
        }

        final legacy = await sourceFor('.{$fields}');
        final bound = await sourceFor('dz.events.define(.{$fields})');
        expect(bound, legacy);
      },
    );

    test('bound events reject duplicate and zero IDs', () async {
      final project = await projectFor('''
const dz = @import("dart_zig");
pub const events = dz.events.define(.{
  .bad = .{ .id = 0, .kind = dz.protocol.RouteKind.signal, .message = bool },
});
''');
      await expectLater(
        generate(project),
        throwsA(
          isA<ProcessException>().having(
            (e) => e.message,
            'message',
            contains('Invalid event route ID for bad'),
          ),
        ),
      );
      final duplicate = await projectFor('''
const dz = @import("dart_zig");
pub const events = dz.events.define(.{
  .first = .{ .id = 77, .kind = dz.protocol.RouteKind.signal, .message = bool },
  .second = .{ .id = 77, .kind = dz.protocol.RouteKind.state, .message = u32 },
});
''');
      await expectLater(
        generate(duplicate),
        throwsA(
          isA<ProcessException>().having(
            (e) => e.message,
            'message',
            contains('Duplicate event route ID for second'),
          ),
        ),
      );
    });

    test('bound event tables support empty and larger schemas', () async {
      for (final count in [0, 50]) {
        final fields = List.generate(
          count,
          (i) => '.event$i = dz.signal(u8),',
        ).join('\n');
        final project = await projectFor('''
const dz = @import("dart_zig");
pub const events = dz.events.define(.{$fields});
pub fn health() bool { return true; }
''');
        await generate(project);
        final generated = await File(
          '${project.path}/lib/src/generated/api.g.dart',
        ).readAsString();
        expect(generated, contains('Future<bool> health('));
        expect(
          RegExp('final SignalEndpoint<int>').allMatches(generated).length,
          count,
        );
      }
    });

    test('omits only genuinely absent request parameters', () async {
      final project = await projectFor('''
const dz = @import("dart_zig");
pub fn health() bool { return true; }
pub fn fail() !void { return error.Deliberate; }
pub fn noop() void {}
pub fn contextual(context: *dz.Context) !bool { try context.check(); return true; }
pub fn scalar(value: u8) u8 { return value; }
pub fn explicit(_: dz.protocol.Empty) void {}
pub fn values() Values { return .{}; }
pub const Values = struct {
    pub const Item = u8;
    pub fn next(_: *Values) !?Item { return null; }
};
''');
      await generate(project);
      final source = await File('${project.path}/lib/src/generated/api.g.dart')
          .readAsString();
      expect(source, contains('Future<bool> health({Duration? timeout})'));
      expect(
        source,
        contains('TypedCall<bool> startHealth({Duration? timeout})'),
      );
      expect(source, contains('Future<void> noop({Duration? timeout})'));
      expect(source, contains('Future<void> fail({Duration? timeout})'));
      expect(source, contains('Future<bool> contextual({Duration? timeout})'));
      expect(source, contains('Future<int> scalar(int request'));
      expect(source, contains('Future<void> explicit(Null request'));
      expect(source, contains('Stream<int> values({Duration? timeout})'));
    });

    test(
      'unsupported nested types identify their declaration and field',
      () async {
        final project = await projectFor('''
pub const Request = struct { child: struct { value: *const u8 } };
pub fn bad(_: Request) void {}
''');
        await expectLater(
          generate(project),
          throwsA(
            isA<ProcessException>().having(
              (error) => error.message,
              'message',
              contains('bad.request.child.value'),
            ),
          ),
        );
      },
    );

    test('generates nullable values and fixed arrays', () async {
      final project = await projectFor('''
pub const Request = struct { maybe: ?u16, values: [3]u8 };
pub fn echo(value: Request) Request { return value; }
''');
      await generate(project);
      final source = await File('${project.path}/lib/src/generated/api.g.dart')
          .readAsString();
      expect(source, contains('({int? maybe, List<int> values})'));
      expect(source, contains('writer.boolean(value.maybe != null)'));
      expect(source, contains('Expected array of length 3'));
      expect(source, contains('List<int> values'));
      expect(source, contains('reader.boolean() ?'));
    });

    test(
      'generates nominal enums and tagged unions with numeric tags',
      () async {
        final project = await projectFor('''
pub const Color = enum(u2) { red = 0, blue = 2 };
pub const Choice = union(enum(u2)) { none, color: Color, count: u8 };
pub const Request = struct { color: Color, choices: [2]Choice, maybe: ?Color };
pub fn echo(value: Request) Request { return value; }
''');
        await generate(project);
        final source = await File(
          '${project.path}/lib/src/generated/api.g.dart',
        ).readAsString();
        expect(source, contains('enum Color { red, blue }'));
        expect(source, contains('Color.red => 0'));
        expect(source, contains('Color.blue => 2'));
        expect(source, contains('sealed class Choice'));
        expect(source, contains('writer.u8(switch'));
        expect(source, contains('Unknown Choice tag'));
        expect(source, contains('List<Choice> choices'));
      },
    );

    test(
      'generates rich Optional states for nested and empty optionals',
      () async {
        final cases = <(String, String)>[
          ('??u8', 'Optional<int?> value'),
          ('?void', 'Optional<Null> value'),
          ('?dz.protocol.Empty', 'Optional<Null> value'),
        ];
        for (final (type, fragment) in cases) {
          final project = await projectFor('''
const dz = @import("dart_zig");
pub const Request = struct { value: $type };
pub fn bad(_: Request) void {}
''');
          await generate(project);
          final generated = await File(
            '${project.path}/lib/src/generated/api.g.dart',
          ).readAsString();
          expect(generated, contains(fragment), reason: type);
          expect(generated, contains('.some('), reason: type);
          expect(generated, contains('value is Some'), reason: type);
        }
      },
    );

    test('generates deferred and streaming object methods', () async {
      final project = await projectFor('''
const dz = @import("dart_zig");
const Counter = struct {
    value: i32,
    pub fn init(_: *dz.Context, initial: i32) !@This() { return .{ .value = initial }; }
    pub fn plusCallback(self: *@This(), context: *dz.Context, delta: i32, callback: dz.Callback(i32, i32)) !dz.Deferred(i32) {
        return callback.call(context, self.value + delta);
    }
    pub fn countDown(self: *@This(), amount: u32) Down { return .{ .value = self.value, .remaining = amount }; }
};
const Down = struct {
    pub const Item = i32;
    value: i32,
    remaining: u32,
    pub fn next(self: *@This()) ?i32 {
        if (self.remaining == 0) return null;
        self.remaining -= 1;
        const value = self.value;
        self.value -= 1;
        return value;
    }
};
pub const objects = .{ .Counter = Counter };
pub const dart_zig_options = .{ .object_capacity = 4 };
pub fn ping() void {}
''');
      await generate(project);
      final generated = await File(
        '${project.path}/lib/src/generated/api.g.dart',
      ).readAsString();
      expect(generated, contains('registerTypedCallback'));
      expect(generated, contains('writer.u32(callback1Id)'));
      expect(generated, contains('Stream<int> countDown'));
      expect(generated, contains('.streamEndpoint<Uint8List, int>'));
    });

    test('generates session-bound codecs for object references', () async {
      final project = await projectFor('''
const dz = @import("dart_zig");
const Counter = struct {
    value: i32,
    pub fn init(_: *dz.Context, initial: i32) !@This() { return .{ .value = initial }; }
    pub fn read(self: *const @This()) i32 { return self.value; }
};
pub const objects = .{ .Counter = Counter };
pub const dart_zig_options = .{ .object_capacity = 4 };
pub fn counterValue(context: *dz.Context, counter: dz.ObjectRef(Counter)) !i32 {
    var acquired = try counter.acquire(context);
    defer acquired.release();
    return acquired.value().value;
}
pub fn echoCounterRef(counter: dz.ObjectRef(Counter)) dz.ObjectRef(Counter) { return counter; }
''');
      await generate(project);
      final generated = await File(
        '${project.path}/lib/src/generated/api.g.dart',
      ).readAsString();
      expect(generated, contains('Counter request'));
      expect(
        generated,
        contains('_bindObject\$(_session\$, reader, Counter._)'),
      );
      expect(generated, contains('writer.u32(value._identity\$.\$1)'));
      expect(
        generated,
        contains('EchoCounterRefResponseCodec(this._session\$)'),
      );
    });

    test('generates dynamic slices with count-prefixed elements', () async {
      final project = await projectFor('''
pub const Request = struct { values: []const u16, labels: []const []const u8 };
pub fn echo(value: Request) Request { return value; }
''');
      await generate(project);
      final generated = await File(
        '${project.path}/lib/src/generated/api.g.dart',
      ).readAsString();
      expect(generated, contains('List<int> values'));
      expect(generated, contains('writer.u32(value.values.length)'));
      expect(generated, contains('reader.collectionLength()'));
    });

    test('invalid signatures identify the handler', () async {
      final project = await projectFor(
        'const dz = @import("dart_zig"); '
        'pub fn bad(a: u8, context: *dz.Context) u8 { _ = context; return a; }',
      );
      await expectLater(
        generate(project),
        throwsA(
          isA<ProcessException>().having(
            (error) => error.message,
            'message',
            contains('Invalid handler bad'),
          ),
        ),
      );
    });

    test('supports empty request, response, and nested structs', () async {
      final library = await Isolate.resolvePackageUri(
        Uri.parse('package:dart_zig/dart_zig.dart'),
      );
      expect(library, isNotNull);
      final sharedZigDir = Directory.fromUri(library!.resolve('../zig/'));
      final project = await Directory.systemTemp.createTemp(
        'dart_zig_empty_struct_test_',
      );
      addTearDown(() => project.delete(recursive: true));

      final handlers = File('${project.path}/zig/src/handlers.zig');
      await handlers.parent.create(recursive: true);
      await handlers.writeAsString('''
pub const Empty = struct {};
pub const Nested = struct { marker: Empty };

pub fn ping(_: Empty) !Empty {
    return .{};
}

pub fn nested(_: Nested) !Empty {
    return .{};
}

''');

      await generateProtocol(project: project, sharedZigDir: sharedZigDir);
      final generated = await File(
        '${project.path}/lib/src/generated/api.g.dart',
      ).readAsString();
      expect(generated, contains('CallEndpoint<Null, Null> _ping'));
      expect(generated, contains('Future<void> ping(Null request'));
      expect(generated, contains('Null marker'));
      expect(generated, contains('marker: null'));
      expect(generated, contains('Future<void> nested('));
    });
  });
}
