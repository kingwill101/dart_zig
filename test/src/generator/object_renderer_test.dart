import 'dart:convert';
import 'dart:io';

import 'package:dart_zig/src/generator/protocol_generator.dart';
import 'package:test/test.dart';

void main() {
  test(
    'renders valid Dart for object-only, route, and callback metadata',
    () async {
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
      final project = await Directory.systemTemp.createTemp('object_renderer_');
      addTearDown(() => project.delete(recursive: true));
      File('${project.path}/.dart_tool/package_config.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(jsonEncode(config));
      final empty = <String, Object?>{'kind': 'empty'};
      final u32 = <String, Object?>{'kind': 'int', 'bits': 32, 'signed': false};
      final object = <String, Object?>{
        'name': 'Counter',
        'create': {
          'id': 100,
          'request': empty,
          'hasRequest': false,
          'positionalArgs': false,
        },
        'closeId': 101,
        'methods': [
          {
            'name': 'read',
            'id': 103,
            'request': empty,
            'hasRequest': false,
            'positionalArgs': false,
            'response': u32,
          },
          {
            'name': 'reset',
            'id': 104,
            'request': empty,
            'hasRequest': false,
            'positionalArgs': false,
            'response': empty,
          },
          {
            'name': 'add',
            'id': 102,
            'request': {
              'kind': 'struct',
              'fields': [
                {'name': 'amount', 'type': u32},
              ],
            },
            'hasRequest': true,
            'positionalArgs': true,
            'response': u32,
          },
        ],
      };
      final callback = <String, Object?>{
        'index': 0,
        'input': u32,
        'output': u32,
      };
      final route = <String, Object?>{
        'name': 'run',
        'id': 1,
        'kind': 'call',
        'request': u32,
        'response': u32,
        'callbacks': [callback],
      };
      for (final routes in [
        <Map<String, Object?>>[],
        [
          <String, Object?>{
            'name': 'ping',
            'id': 1,
            'kind': 'call',
            'request': u32,
            'response': u32,
          },
        ],
        [route],
      ]) {
        final generated = File('${project.path}/generated.dart')
          ..writeAsStringSync(
            renderProtocolMetadata(
              routes,
              objects: [object],
              typedHandlers: true,
              sourcePath: 'handlers.zig',
            ),
          );
        final result = await Process.run('dart', ['analyze', generated.path]);
        expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
      }
    },
  );
}
