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
    project = await Directory.systemTemp.createTemp('dart_zig_nominal_');
    final library = await Isolate.resolvePackageUri(
      Uri.parse('package:dart_zig/dart_zig.dart'),
    );
    shared = Directory.fromUri(library!.resolve('../zig/'));
    source = File('${project.path}/zig/src/handlers.zig')
      ..createSync(recursive: true);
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
    File('${project.path}/.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(jsonEncode(config));
  });
  tearDown(() => project.delete(recursive: true));

  Future<String> generate(String code) async {
    source.writeAsStringSync(code);
    await generateProtocol(project: project, sharedZigDir: shared);
    final analysis = await Process.run(Platform.resolvedExecutable, [
      'analyze',
      '--fatal-infos',
      '${project.path}/lib/src/generated/api.g.dart',
    ]);
    expect(
      analysis.exitCode,
      0,
      reason: '${analysis.stdout}${analysis.stderr}',
    );
    return File('${project.path}/lib/src/generated/api.g.dart')
        .readAsStringSync();
  }

  Future<void> expectRejected(String code) async {
    source.writeAsStringSync(code);
    await expectLater(
      generateProtocol(project: project, sharedZigDir: shared),
      throwsA(anyOf(isA<ProcessException>(), isA<FormatException>())),
    );
  }

  test('collects object-only nominal types', () async {
    final output = await generate('''
pub const Color = enum(u8) { red = 1, blue = 4 };
pub const objects = .{ .Widget = Widget };
const Widget = struct {
    pub fn init(_: Color) @This() { return .{}; }
};
''');
    expect(RegExp(r'enum Color\b').allMatches(output), hasLength(1));
    expect(output, contains('Color.red => 1'));
    expect(output, contains('Color.blue => 4'));
    expect(output, contains('createWidget(Color request'));
  });

  test('reuses one enum declaration across routes and aliases', () async {
    final output = await generate('''
pub const Color = enum(u8) { red = 1, blue = 4 };
const Alias = Color;
pub fn first(value: Color) Color { return value; }
pub fn second(value: Alias) Alias { return value; }
''');
    expect(RegExp(r'enum Color\b').allMatches(output), hasLength(1));
  });

  test('generates sealed classes for nonexhaustive enums', () async {
    final output = await generate('''
pub const Open = enum(u8) { known = 1, _ };
pub fn echo(value: Open) Open { return value; }
''');
    expect(output, contains('sealed class Open'));
    expect(output, contains('const factory Open.known() = OpenKnown;'));
    expect(output, contains('const factory Open.unknown(int value)'));
    expect(output, contains('final tag => Open.unknown(tag)'));
    expect(output, contains('writer.u8(value.value)'));
  });

  test('supports optional nominal enum and tagged union fields', () async {
    final output = await generate('''
pub const Color = enum { red, blue };
pub const Choice = union(enum) { none, color: Color, count: u8 };
pub const Request = struct { color: ?Color, choice: ?Choice };
pub fn echo(value: Request) Request { return value; }
''');
    expect(output, contains('Color? color'));
    expect(output, contains('Choice? choice'));
    expect(output, contains('switch (reader.u8())'));
    expect(output, contains('Unknown Choice tag'));
  });

  for (final identicalSchema in [false, true]) {
    test(
      'distinct types with colliding Zig names (same schema: $identicalSchema)',
      () async {
        File('${project.path}/zig/src/a/schema.zig')
          ..createSync(recursive: true)
          ..writeAsStringSync('pub const Shape = enum(u8) { one = 1 };');
        File('${project.path}/zig/src/a.schema.zig').writeAsStringSync(
          identicalSchema
              ? 'pub const Shape = enum(u8) { one = 1 };'
              : 'pub const Shape = enum(u16) { two = 513 };',
        );
        await expectRejected('''
const One = @import("a/schema.zig").Shape;
const Two = @import("a.schema.zig").Shape;
pub fn one(value: One) One { return value; }
pub fn two(value: Two) Two { return value; }
''');
      },
    );
  }

  test('union factories may use ordinary Object member names', () async {
    final output = await generate('''
pub const Choice = union(enum) { hashCode, values, name, ChoiceRed, red };
pub fn echo(value: Choice) Choice { return value; }
''');
    expect(output, contains('factory Choice.hashCode()'));
    expect(output, contains('class ChoiceChoiceRed'));
    expect(output, contains('class ChoiceRed'));
  });

  for (final entry in <(String, String)>[
    (
      'duplicate union variant Dart names',
      '''
pub const Choice = union(enum) { a: u8, A: u8 };
pub fn echo(value: Choice) Choice { return value; }
''',
    ),
    (
      'union variant colliding with another nominal type',
      '''
pub const Choice = union(enum) { red: u8 };
pub const ChoiceRed = enum { value };
pub fn echo(value: Choice) Choice { return value; }
pub fn echoRed(value: ChoiceRed) ChoiceRed { return value; }
''',
    ),
    (
      'nominal name colliding with the generated route codec',
      '''
pub const EchoRequestCodec = enum { value };
pub fn echo(value: EchoRequestCodec) EchoRequestCodec { return value; }
''',
    ),
    (
      'nominal name colliding with a Dart SDK type',
      '''
pub const List = enum { value };
pub fn echo(value: List) List { return value; }
''',
    ),
    (
      'reserved enum case names',
      '''
pub const Item = enum { noSuchMethod, class };
pub fn echo(value: Item) Item { return value; }
''',
    ),
    (
      'lowercase nominal Dart type name',
      '''
pub const color = enum { red };
pub fn echo(value: color) color { return value; }
''',
    ),
    (
      'empty enum',
      '''
pub const Empty = enum {};
pub fn echo(value: Empty) Empty { return value; }
''',
    ),
    (
      'anonymous enum',
      '''
pub const Request = struct { color: enum { red, blue } };
pub fn echo(value: Request) Request { return value; }
''',
    ),
    (
      'anonymous tagged union',
      '''
pub const Request = struct { choice: union(enum) { text: u8, count: u16 } };
pub fn echo(value: Request) Request { return value; }
''',
    ),
    (
      'enum backing width over 32 bits',
      '''
pub const Wide = enum(u64) { value = 1 };
pub fn echo(value: Wide) Wide { return value; }
''',
    ),
    (
      'usize enum backing type',
      '''
pub const PointerSized = enum(usize) { value = 1 };
pub fn echo(value: PointerSized) PointerSized { return value; }
''',
    ),
    (
      'isize enum backing type',
      '''
pub const PointerSized = enum(isize) { value = 1 };
pub fn echo(value: PointerSized) PointerSized { return value; }
''',
    ),
  ]) {
    test('rejects ${entry.$1}', () async {
      await expectRejected(entry.$2);
    });
  }
}
