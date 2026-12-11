import 'dart:convert';
import 'dart:io';

import 'api_source.dart';
import '../zig_version.dart';

/// Generates typed endpoints from Zig handlers or explicit route declarations.
Future<void> generateProtocol({
  required Directory project,
  required Directory sharedZigDir,
}) async {
  final selected = resolveApiSource(project);
  if (selected == null) return;
  final typedHandlers = selected.typedHandlers;
  final moduleName = typedHandlers ? 'handlers' : 'protocol';
  final sourceFile = selected.file;
  final outputPath = typedHandlers
      ? 'lib/src/generated/api.g.dart'
      : 'lib/src/generated/protocol.g.dart';

  final version = await checkZigVersion();
  final minor = version.split('.')[1];
  final dump =
      '${sharedZigDir.path}/src/${typedHandlers ? 'handler' : 'protocol'}_dump_0$minor.zig';
  final arguments = [
    'run',
    '--dep',
    moduleName,
    '--dep',
    'dart_zig',
    '-Mroot=$dump',
    '--dep',
    'dart_zig',
    '-M$moduleName=${sourceFile.absolute.path}',
    '-Mdart_zig=${sharedZigDir.path}/src/root.zig',
  ];
  final result = await Process.run(
    'zig',
    arguments,
    workingDirectory: project.path,
  );
  if (result.exitCode != 0) {
    throw ProcessException(
      'zig',
      arguments,
      '${result.stderr}',
      result.exitCode,
    );
  }
  final metadata = jsonDecode('${result.stdout}') as Map<String, Object?>;
  final routes = (metadata['routes'] as List<Object?>)
      .cast<Map<String, Object?>>();
  final objects = (metadata['objects'] as List<Object?>? ?? const [])
      .cast<Map<String, Object?>>();
  if (routes.isEmpty && objects.isEmpty) {
    throw const FormatException('Protocol has no routes or objects');
  }
  final ids = <int>{};
  for (final route in routes) {
    final id = route['id'];
    if (id is! int || id < 1 || id > 0xffffffff || !ids.add(id)) {
      throw FormatException(
        'Invalid or duplicate protocol route ID $id for ${route['name']} '
        'in ${sourceFile.path}',
      );
    }
  }
  for (final object in objects) {
    final methods = (object['methods'] as List<Object?>)
        .cast<Map<String, Object?>>();
    for (final id in [
      (object['create'] as Map<String, Object?>)['id'],
      object['closeId'],
      ...methods.map((method) => method['id']),
    ]) {
      if (id is! int || id < 1 || id > 0xffffffff || !ids.add(id)) {
        throw FormatException('Invalid or duplicate native object ID $id');
      }
    }
  }
  final source = _render(
    routes,
    objects: objects,
    typedHandlers: typedHandlers,
    sourcePath: sourceFile.path.substring(project.path.length + 1),
  );
  final output = File('${project.path}/$outputPath');
  await output.parent.create(recursive: true);
  await output.writeAsString(source);
  final formatted = await Process.run('dart', ['format', output.path]);
  if (formatted.exitCode != 0) {
    throw ProcessException(
      'dart',
      ['format', output.path],
      '${formatted.stderr}',
      formatted.exitCode,
    );
  }
  stdout.writeln('Wrote ${output.path}');
}

const _reservedTypeNames = {
  'ZigApi',
  'ProtocolApi',
  'BinaryWriter',
  'BinaryReader',
  'BinaryCodec',
  'NativeSession',
  'NativeBridge',
  'NativeBuffer',
  'NativeRequest',
  'NativeException',
  'NativeCall',
  'NativeBufferCall',
  'NativeSignal',
  'OwnedNativeSignal',
  'NativeLog',
  'SessionStats',
  'SessionOptions',
  'SessionTransport',
  'TransportFrame',
  'TransportStats',
  'ReplyKind',
  'SignalPack',
  'SignalBus',
  'OverflowPolicy',
  'CancellationScope',
  'CancelledException',
  'CleanupException',
  'CleanupScope',
  'RestartableResource',
  'RuntimeDiagnostic',
  'DiagnosticSink',
  'MessageEncoder',
  'MessageDecoder',
  'MemoryHandler',
  'MemoryTransport',
  'MemoryContext',
  'CallEndpoint',
  'StreamEndpoint',
  'SignalEndpoint',
  'TypedCall',
  'CallbackRegistration',
  'Future',
  'FutureOr',
  'Stream',
  'Duration',
  'StateError',
  'FormatException',
  'UnimplementedError',
  'Object',
  'String',
  'Null',
  'Uint8List',
  'List',
  'Map',
  'Set',
  'Completer',
  'Function',
  'Optional',
  'Some',
  'None',
  'Record',
  'Never',
  'Type',
};

const _reservedMemberNames = {
  'noSuchMethod',
  'hashCode',
  'runtimeType',
  'toString',
  'assert',
  'break',
  'case',
  'catch',
  'class',
  'const',
  'continue',
  'default',
  'do',
  'else',
  'enum',
  'extends',
  'false',
  'final',
  'finally',
  'for',
  'if',
  'in',
  'is',
  'new',
  'null',
  'rethrow',
  'return',
  'super',
  'switch',
  'this',
  'throw',
  'true',
  'try',
  'var',
  'void',
  'while',
  'with',
  'await',
  'yield',
};

const _objectMemberNames = {
  'noSuchMethod',
  'hashCode',
  'runtimeType',
  'toString',
};

bool _sameSchema(Object? left, Object? right) {
  if (left is Map<Object?, Object?> && right is Map<Object?, Object?>) {
    return left.length == right.length &&
        left.keys.every(
          (key) => right.containsKey(key) && _sameSchema(left[key], right[key]),
        );
  }
  if (left is List<Object?> && right is List<Object?>) {
    return left.length == right.length &&
        Iterable.generate(left.length)
            .every((i) => _sameSchema(left[i], right[i]));
  }
  return left == right;
}

String _render(
  List<Map<String, Object?>> routes, {
  List<Map<String, Object?>> objects = const [],
  required bool typedHandlers,
  required String sourcePath,
}) {
  final apiName = typedHandlers ? 'ZigApi' : 'ProtocolApi';
  final objectNames = objects.map((o) => _identifier(o['name'])).toSet();
  for (final name in objectNames) {
    if (_reservedTypeNames.contains(name) ||
        !RegExp(r'^[A-Z]').hasMatch(name) ||
        routes.any(
          (r) => {
            '${_title(_identifier(r['name']))}RequestCodec',
            '${_title(_identifier(r['name']))}ResponseCodec',
          }.contains(name),
        ) ||
        routes.any(
          (r) => {'create$name', name}.contains(_identifier(r['name'])),
        )) {
      throw FormatException('Generated native object name collides: $name');
    }
  }
  for (final object in objects) {
    final name = _identifier(object['name']);
    for (final method
        in (object['methods'] as List<Object?>).cast<Map<String, Object?>>()) {
      final member = _identifier(method['name']);
      if ({
        name,
        'close',
        'isClosed',
        ..._reservedMemberNames,
      }.contains(member)) {
        throw FormatException('Reserved native object method: $name.$member');
      }
    }
  }
  final callbackRoutes = routes.where(
    (route) => (route['callbacks'] as List<Object?>? ?? const []).isNotEmpty,
  );
  final hasObjectCallbacks = objects.any(
    (object) =>
        (object['methods'] as List<Object?>).cast<Map<String, Object?>>().any(
          (method) =>
              (method['callbacks'] as List<Object?>? ?? const []).isNotEmpty,
        ),
  );
  final hasCallbacks = callbackRoutes.isNotEmpty || hasObjectCallbacks;
  final declarations = <String, Map<String, Object?>>{};
  var needsObjectBinding = false;
  void collect(Map<String, Object?> schema) {
    final kind = schema['kind'];
    if (kind == 'object') needsObjectBinding = true;
    if (kind == 'enum' || kind == 'union') {
      final identity = schema['identity'] as String?;
      final name = schema['name'] as String?;
      if (identity == null || name == null) {
        throw FormatException(
          'Nominal $kind metadata is missing its identity or name',
        );
      }
      final existing = declarations[identity];
      if (existing != null && !_sameSchema(existing, schema)) {
        throw FormatException('Inconsistent nominal declaration for $identity');
      }
      declarations[identity] = schema;
    }
    if (kind == 'optional' || kind == 'array' || kind == 'slice') {
      collect(schema['type'] as Map<String, Object?>);
    } else if (kind == 'struct') {
      for (final field in schema['fields'] as List<Object?>) {
        collect(
          (field as Map<String, Object?>)['type'] as Map<String, Object?>,
        );
      }
    } else if (kind == 'union') {
      for (final variant in schema['cases'] as List<Object?>) {
        collect(
          (variant as Map<String, Object?>)['type'] as Map<String, Object?>,
        );
      }
    }
  }

  for (final route in routes) {
    for (final key in ['request', 'response', 'message']) {
      if (route[key] case final Map<String, Object?> schema) collect(schema);
    }
    for (final callback in route['callbacks'] as List<Object?>? ?? const []) {
      final item = callback as Map<String, Object?>;
      collect(item['input'] as Map<String, Object?>);
      collect(item['output'] as Map<String, Object?>);
    }
  }
  for (final object in objects) {
    collect(
      (object['create'] as Map<String, Object?>)['request']
          as Map<String, Object?>,
    );
    for (final method in object['methods'] as List<Object?>) {
      final item = method as Map<String, Object?>;
      collect(item['request'] as Map<String, Object?>);
      collect(item['response'] as Map<String, Object?>);
      for (final callback
          in (item['callbacks'] as List<Object?>? ?? const [])) {
        final cb = callback as Map<String, Object?>;
        collect(cb['input'] as Map<String, Object?>);
        collect(cb['output'] as Map<String, Object?>);
      }
    }
  }
  final nominalNames = <String, String>{
    for (final name in _reservedTypeNames) name: 'SDK/core type',
    for (final name in objectNames) name: 'native object',
    for (final route in routes)
      if (route['kind'] == 'call' || route['kind'] == 'stream')
        '${_title(_identifier(route['name']))}RequestCodec': 'route codec',
    for (final route in routes)
      if (route['kind'] == 'call' || route['kind'] == 'stream')
        '${_title(_identifier(route['name']))}ResponseCodec': 'route codec',
    for (final object in objects)
      for (final method
          in (object['methods'] as List<Object?>).cast<Map<String, Object?>>())
        for (final callback
            in (method['callbacks'] as List<Object?>? ?? const [])
                .cast<Map<String, Object?>>())
          for (final direction in ['Input', 'Output'])
            '${_identifier(object['name'])}${_title(_identifier(method['name']))}\$Callback${callback['index']}\$$direction\$Codec':
                'native object callback codec',
  };
  void reserveNominal(String name, String identity) {
    if (!RegExp(r'^[A-Z]').hasMatch(name)) {
      throw FormatException(
        'Nominal type names must begin with uppercase: $name',
      );
    }
    final previous = nominalNames[name];
    if (previous != null) {
      throw FormatException(
        'Nominal type name collision: $name ($previous and $identity); rename the Zig declarations',
      );
    }
    nominalNames[name] = identity;
  }

  for (final entry in declarations.entries) {
    final name = _identifier(entry.value['name']);
    reserveNominal(
      name,
      '${entry.value['qualifiedName'] ?? name} (${entry.key})',
    );
  }
  for (final entry in declarations.entries) {
    if (entry.value['kind'] != 'union' &&
        !(entry.value['kind'] == 'enum' &&
            entry.value['exhaustive'] == false)) {
      continue;
    }
    final name = _identifier(entry.value['name']);
    for (final item
        in (entry.value['cases'] as List<Object?>)
            .cast<Map<String, Object?>>()) {
      final member = _identifier(item['name']);
      reserveNominal('$name${_title(member)}', '${entry.key}.$member');
    }
    if (entry.value['kind'] == 'enum') {
      reserveNominal('${name}Unknown', '${entry.key}.unknown');
    }
  }
  final out = StringBuffer()
    ..writeln('// GENERATED by dart_zig generate. DO NOT EDIT.')
    ..writeln('// Declaration names intentionally preserve the Zig API.')
    ..writeln(
      '// ignore_for_file: camel_case_types, constant_identifier_names, non_constant_identifier_names, use_super_parameters',
    )
    ..writeln("import 'dart:typed_data';")
    ..writelnIf(hasCallbacks, "import 'dart:async';")
    ..writeln("import 'package:dart_zig/dart_zig.dart';")
    ..writeln();
  for (final schema in declarations.values) {
    _writeNominalDeclaration(out, schema);
  }
  out
    ..writeln(
      '/// Typed ${typedHandlers ? 'handlers' : 'routes'} declared in $sourcePath.',
    )
    ..writeln('final class $apiName {')
    ..writeln('  /// Binds all routes to one native session.')
    ..writeln(
      '  $apiName(NativeSession session)${objects.isEmpty ? '' : ' : _session\$ = session${routes.isEmpty ? '' : ','}'}${routes.isEmpty ? ';' : ''}',
    );
  for (var i = 0; i < routes.length; i++) {
    final route = routes[i];
    final name = _identifier(route['name']);
    final title = _title(name);
    final kind = route['kind'];
    if (kind != 'call' &&
        kind != 'stream' &&
        kind != 'signal' &&
        kind != 'state') {
      throw FormatException('Unsupported route kind: $kind');
    }
    final initializer = switch (kind) {
      'call' || 'stream' => () {
        final input = _type(route['request'] as Map<String, Object?>);
        final output = _type(route['response'] as Map<String, Object?>);
        final endpoint = kind == 'call' ? 'callEndpoint' : 'streamEndpoint';
        return '_$name = session.$endpoint<$input, $output>(route: ${route['id']}, input: ${_codecInstance('${title}RequestCodec', route['request'] as Map<String, Object?>, 'session')}, output: ${_codecInstance('${title}ResponseCodec', route['response'] as Map<String, Object?>, 'session')})';
      }(),
      _ =>
        '$name = SignalEndpoint(session, ${route['id']}, ${_codecInstance('_${title}Codec', route['message'] as Map<String, Object?>, 'session')}, state: ${kind == 'state'})',
    };
    out.writeln(
      "    ${i == 0 && objects.isEmpty
          ? ':'
          : i == 0
          ? ''
          : ','} ${i == 0 && hasCallbacks ? '_callbackSession\$ = session, ' : ''}$initializer${i == routes.length - 1 ? ';' : ''}",
    );
  }
  out.writeln();
  if (objects.isNotEmpty) out.writeln('  final NativeSession _session\$;');
  if (hasCallbacks) {
    // '$' cannot occur in a validated Zig route name, avoiding endpoint collisions.
    out.writeln('  final NativeSession _callbackSession\$;');
  }
  for (final route in routes) {
    final name = _identifier(route['name']);
    final title = _title(name);
    final kind = route['kind'];
    if (kind == 'signal' || kind == 'state') {
      out.writeln(
        '  /// ${kind == 'state' ? 'Replaying state' : 'Signal'} endpoint for the Zig $name route.',
      );
      out.writeln(
        '  final SignalEndpoint<${_type(route['message'] as Map<String, Object?>)}> $name;',
      );
      continue;
    }
    final input = _type(route['request'] as Map<String, Object?>);
    final hasRequest = route['hasRequest'] != false;
    final positionalArgs = route['positionalArgs'] == true;
    final argumentFields = positionalArgs
        ? ((route['request'] as Map<String, Object?>)['fields']
              as List<Object?>)
        : <Object?>[];
    final argumentParameters = argumentFields.indexed
        .map((entry) {
          final index = entry.$1;
          final field = entry.$2;
          final item = field as Map<String, Object?>;
          final callback = _callbackAt(route, index);
          final type = item['type'] as Map<String, Object?>;
          return '${callback == null ? _type(type) : _callbackType(callback)} ${_identifier(item['name'])}';
        })
        .join(', ');
    final argumentRecord = argumentFields
        .map((field) {
          final item = field as Map<String, Object?>;
          return '${_identifier(item['name'])}: ${_identifier(item['name'])}';
        })
        .join(', ');
    final callbacks = (route['callbacks'] as List<Object?>? ?? const [])
        .cast<Map<String, Object?>>();
    final parameters = !hasRequest
        ? '{Duration? timeout}'
        : positionalArgs
        ? '$argumentParameters, {Duration? timeout}'
        : '${callbacks.isEmpty ? input : _callbackType(callbacks.single)} request, {Duration? timeout}';
    final requestValue = !hasRequest
        ? 'null'
        : positionalArgs
        ? '($argumentRecord)'
        : 'request';
    final output = _type(route['response'] as Map<String, Object?>);
    final publicOutput =
        route['response'] is Map<String, Object?> &&
            _isEmpty(route['response'] as Map<String, Object?>)
        ? 'void'
        : output;
    final call = route['kind'] == 'call';
    out.writeln('  /// Stable route ID for the Zig $name handler.');
    out.writeln('  static const int ${name}Route = ${route['id']};');
    out.writeln(
      '  final ${call ? 'CallEndpoint' : 'StreamEndpoint'}<$input, $output> _$name;',
    );
    out.writeln('  /// Invokes the Zig $name route.');
    if (callbacks.isEmpty) {
      out.writeln(
        '  ${call ? 'Future' : 'Stream'}<$publicOutput> $name($parameters) => _$name.${call ? 'call' : 'open'}($requestValue, timeout: timeout);',
      );
    } else {
      final arguments = positionalArgs
          ? argumentFields
                .map(
                  (field) =>
                      _identifier((field as Map<String, Object?>)['name']),
                )
                .join(', ')
          : 'request';
      out.writeln(
        '  Future<$publicOutput> $name($parameters) => start${_title(name)}($arguments, timeout: timeout).result;',
      );
    }
    if (call) {
      out.writeln('  /// Starts a cancellable $name call.');
      if (callbacks.isEmpty) {
        out.writeln(
          '  TypedCall<$publicOutput> start${_title(name)}($parameters) => _$name.start($requestValue, timeout: timeout);',
        );
      } else {
        final records = positionalArgs
            ? argumentFields
                  .map((field) {
                    final item = field as Map<String, Object?>;
                    final fieldName = _identifier(item['name']);
                    final callback = _callbackAt(
                      route,
                      argumentFields.indexOf(field),
                    );
                    return '$fieldName: ${callback == null ? fieldName : 'callback${callback['index']}Id'}';
                  })
                  .join(', ')
            : null;
        final wireRequest = positionalArgs
            ? '($records)'
            : 'callback${callbacks.single['index']}Id';
        out.writeln(
          '  TypedCall<$publicOutput> start${_title(name)}($parameters) {',
        );
        out.writeln('    final registrations = <CallbackRegistration>[];');
        out.writeln('    try {');
        for (final callback in callbacks) {
          final index = callback['index'] as int;
          final fieldName = positionalArgs
              ? _identifier(
                  (argumentFields[index] as Map<String, Object?>)['name'],
                )
              : 'request';
          final inputType = _type(callback['input'] as Map<String, Object?>);
          final emptyInput = _isEmpty(
            callback['input'] as Map<String, Object?>,
          );
          final emptyOutput = _isEmpty(
            callback['output'] as Map<String, Object?>,
          );
          final outputType = emptyOutput
              ? 'Null'
              : _type(callback['output'] as Map<String, Object?>);
          final cb = emptyInput
              ? (emptyOutput
                    ? '(Null _) async { await $fieldName(); return null; }'
                    : '(Null _) => $fieldName()')
              : (emptyOutput
                    ? '($inputType value) async { await $fieldName(value); return null; }'
                    : fieldName);
          out.writeln(
            '      final callback$index = _callbackSession\$.registerTypedCallback<$inputType, $outputType>($cb, input: ${_codecInstance(_callbackCodecName(title, index, 'Input'), callback['input'] as Map<String, Object?>, '_callbackSession\$')}, output: ${_codecInstance(_callbackCodecName(title, index, 'Output'), callback['output'] as Map<String, Object?>, '_callbackSession\$')});',
          );
          out.writeln('      registrations.add(callback$index);');
          out.writeln('      final callback${index}Id = callback$index.id;');
        }
        out.writeln(
          '      final call = _$name.start($wireRequest, timeout: timeout);',
        );
        out.writeln(
          '      final result = call.result.whenComplete(() { for (final registration in registrations) { registration.dispose(); } });',
        );
        out.writeln(
          '      return TypedCall<$publicOutput>(result, call.cancel);',
        );
        out.writeln(
          '    } catch (_) { for (final registration in registrations) { registration.dispose(); } rethrow; }',
        );
        out.writeln('  }');
      }
    }
  }
  for (final object in objects) {
    final name = _identifier(object['name']);
    final create = object['create'] as Map<String, Object?>;
    final request = create['request'] as Map<String, Object?>;
    final fields = create['positionalArgs'] == true
        ? (request['fields'] as List<Object?>).cast<Map<String, Object?>>()
        : <Map<String, Object?>>[];
    final params = create['hasRequest'] == false
        ? ''
        : create['positionalArgs'] == true
        ? fields
              .map(
                (f) =>
                    '${_type(f['type'] as Map<String, Object?>)} ${_identifier(f['name'])}',
              )
              .join(', ')
        : '${_type(request)} request';
    final value = create['hasRequest'] == false
        ? 'null'
        : create['positionalArgs'] == true
        ? '(${fields.map((f) => '${_identifier(f['name'])}: ${_identifier(f['name'])}').join(', ')})'
        : 'request';
    out
      ..writeln('  Future<$name> create$name($params) async {')
      ..writeln(
        '    final identity = await _session\$.callEndpoint<${_type(request)}, (int, int, int)>(route: ${create['id']}, input: const _\$${name}CreateRequestCodec(), output: const _\$IdentityCodec()).call($value);',
      )
      ..writeln('    return $name._(_session\$, identity);')
      ..writeln('  }');
  }
  out.writeln('}');

  if (objects.isNotEmpty) {
    out
      ..writeln(
        'final class _\$IdentityCodec implements BinaryCodec<(int, int, int)> { const _\$IdentityCodec(); @override Uint8List encode((int, int, int) value) { final writer = BinaryWriter()..u32(value.\$1)..u32(value.\$2)..u32(value.\$3); return writer.finish(); } @override (int, int, int) decode(Uint8List bytes) { final reader = BinaryReader(bytes); final value = (reader.u32(), reader.u32(), reader.u32()); reader.finish(); return value; } }',
      )
      ..writeln(
        'final class _\$EmptyCodec implements BinaryCodec<Null> { const _\$EmptyCodec(); @override Uint8List encode(Null value) => Uint8List(0); @override Null decode(Uint8List bytes) { if (bytes.isNotEmpty) throw FormatException("Expected empty response"); return null; } }',
      )
      ..writelnIf(
        needsObjectBinding,
        'T _bindObject\$<T>(NativeSession? session, BinaryReader reader, T Function(NativeSession, (int, int, int)) bind) { final bound = session ?? (throw StateError(\'Decoding a native object reference requires a session-bound codec\')); return bind(bound, (reader.u32(), reader.u32(), reader.u32())); }',
      )
      ..writelnIf(
        objects.any(
          (object) => (object['methods'] as List<Object?>).isNotEmpty,
        ),
        'final class _\$RawBytesCodec implements BinaryCodec<Uint8List> { const _\$RawBytesCodec(); @override Uint8List encode(Uint8List value) => value; @override Uint8List decode(Uint8List bytes) => bytes; }',
      );
  }

  for (final object in objects) {
    final name = _identifier(object['name']);
    final request =
        (object['create'] as Map<String, Object?>)['request']
            as Map<String, Object?>;
    out.writeln(
      'final class _\$${name}CreateRequestCodec implements BinaryCodec<${_type(request)}> { const _\$${name}CreateRequestCodec(); @override Uint8List encode(${_type(request)} value) { final writer = BinaryWriter();',
    );
    _write(out, request, 'value', '    ');
    out.writeln(
      'return writer.finish(); } @override ${_type(request)} decode(Uint8List bytes) => throw UnimplementedError(); }',
    );
  }
  for (final object in objects) {
    final name = _identifier(object['name']);
    final hasMethods = (object['methods'] as List<Object?>).isNotEmpty;
    out
      ..writeln('final class $name {')
      ..writeln('  $name._(this._session\$, this._identity\$);')
      ..writeln('  final NativeSession _session\$;')
      ..writeln('  final (int, int, int) _identity\$;')
      ..writelnIf(hasMethods, '  bool _closed\$ = false;')
      ..writeln('  Future<void>? _closeFuture\$;');
    for (final method
        in (object['methods'] as List<Object?>).cast<Map<String, Object?>>()) {
      final methodName = _identifier(method['name']);
      final request = method['request'] as Map<String, Object?>;
      final positional = method['positionalArgs'] == true;
      final fields = positional
          ? (request['fields'] as List<Object?>).cast<Map<String, Object?>>()
          : <Map<String, Object?>>[];
      final callbacks = (method['callbacks'] as List<Object?>? ?? const [])
          .cast<Map<String, Object?>>();
      final isStream = method['kind'] == 'stream';
      final callbackTitle = '$name${_title(methodName)}';
      final params = method['hasRequest'] == false
          ? ''
          : positional
          ? fields.indexed
                .map((entry) {
                  final item = entry.$2;
                  final cb = _callbackIn(callbacks, entry.$1);
                  return '${cb == null ? _type(item['type'] as Map<String, Object?>) : _callbackType(cb)} ${_identifier(item['name'])}';
                })
                .join(', ')
          : callbacks.isEmpty
          ? '${_type(request)} request'
          : '${_callbackType(callbacks.single)} request';
      final response = method['response'] as Map<String, Object?>;
      final result = _isEmpty(response) ? 'void' : _type(response);
      final methodId = method['id'];
      final responseCodec = '_\$$name\$${methodName}ResponseCodec';
      out.writeln(
        '  ${isStream ? 'Stream<$result>' : 'Future<$result>'} $methodName(${params.isEmpty ? '' : '$params, '}{Duration? timeout}) {',
      );
      out.writeln(
        "    if (_closed\$ || _session\$.isClosed) { throw StateError('Native object is closed'); }",
      );
      final indent = callbacks.isEmpty ? '    ' : '      ';
      if (callbacks.isNotEmpty) {
        out.writeln('    final registrations = <CallbackRegistration>[];');
        out.writeln('    try {');
        for (final callback in callbacks) {
          final index = callback['index'] as int;
          final fieldName = positional
              ? _identifier(fields[index]['name'])
              : 'request';
          final inputType = _type(callback['input'] as Map<String, Object?>);
          final emptyInput = _isEmpty(
            callback['input'] as Map<String, Object?>,
          );
          final emptyOutput = _isEmpty(
            callback['output'] as Map<String, Object?>,
          );
          final outputType = emptyOutput
              ? 'Null'
              : _type(callback['output'] as Map<String, Object?>);
          final cb = emptyInput
              ? (emptyOutput
                    ? '(Null _) async { await $fieldName(); return null; }'
                    : '(Null _) => $fieldName()')
              : (emptyOutput
                    ? '($inputType value) async { await $fieldName(value); return null; }'
                    : fieldName);
          out.writeln(
            '      final callback$index = _session\$.registerTypedCallback<$inputType, $outputType>($cb, input: ${_codecInstance(_callbackCodecName(callbackTitle, index, 'Input'), callback['input'] as Map<String, Object?>, '_session\$')}, output: ${_codecInstance(_callbackCodecName(callbackTitle, index, 'Output'), callback['output'] as Map<String, Object?>, '_session\$')});',
          );
          out.writeln('      registrations.add(callback$index);');
          out.writeln('      final callback${index}Id = callback$index.id;');
        }
      }
      out.writeln(
        '${indent}final writer = BinaryWriter()..u32(_identity\$.\$1)..u32(_identity\$.\$2)..u32(_identity\$.\$3);',
      );
      if (method['hasRequest'] != false) {
        if (positional) {
          for (final (index, field) in fields.indexed) {
            if (_callbackIn(callbacks, index) != null) {
              out.writeln('$indent writer.u32(callback${index}Id);');
            } else {
              _write(
                out,
                field['type'] as Map<String, Object?>,
                _identifier(field['name']),
                indent,
              );
            }
          }
        } else if (callbacks.isNotEmpty) {
          out.writeln(
            '$indent writer.u32(callback${callbacks.single['index']}Id);',
          );
        } else {
          _write(out, request, 'request', indent);
        }
      }
      if (isStream) {
        out.writeln(
          '$indent return _session\$.streamEndpoint<Uint8List, $result>(route: $methodId, input: const _\$RawBytesCodec(), output: ${_codecInstance(responseCodec, response, '_session\$')}).open(writer.finish(), timeout: timeout);',
        );
      } else if (callbacks.isEmpty) {
        out.writeln(
          '$indent return _session\$.callEndpoint<Uint8List, $result>(route: $methodId, input: const _\$RawBytesCodec(), output: ${_codecInstance(responseCodec, response, '_session\$')}).call(writer.finish(), timeout: timeout);',
        );
      } else {
        out.writeln(
          '$indent return _session\$.callEndpoint<Uint8List, $result>(route: $methodId, input: const _\$RawBytesCodec(), output: ${_codecInstance(responseCodec, response, '_session\$')}).call(writer.finish(), timeout: timeout).whenComplete(() { for (final registration in registrations) { registration.dispose(); } });',
        );
        out.writeln(
          '    } catch (_) { for (final registration in registrations) { registration.dispose(); } rethrow; }',
        );
      }
      out.writeln('  }');
    }
    out
      ..writeln('  Future<void> close() {')
      ..writelnIf(hasMethods, '    _closed\$ = true;')
      ..writeln(
        '    return _closeFuture\$ ??= Future<void>.microtask(() async { if (_session\$.isClosed) return; await _session\$.callEndpoint<(int, int, int), Null>(route: ${object['closeId']}, input: const _\$IdentityCodec(), output: const _\$EmptyCodec()).call(_identity\$); });',
      )
      ..writeln('  }')
      ..writeln('}');
    for (final method
        in (object['methods'] as List<Object?>).cast<Map<String, Object?>>()) {
      final response = method['response'] as Map<String, Object?>;
      final methodName = _identifier(method['name']);
      final type = _type(response);
      final responseCodec = '_\$$name\$${methodName}ResponseCodec';
      out.writeln(
        'final class $responseCodec implements BinaryCodec<$type> { ${_containsObject(response) ? '$responseCodec(this._session\$); final NativeSession? _session\$;' : 'const $responseCodec();'} @override Uint8List encode($type value) { final writer = BinaryWriter();',
      );
      _write(out, response, 'value', '    ');
      out.writeln(
        'return writer.finish(); } @override $type decode(Uint8List bytes) { final reader = BinaryReader(bytes); final value = ${_read(response)}; reader.finish(); return value; } }',
      );
    }
    for (final method
        in (object['methods'] as List<Object?>).cast<Map<String, Object?>>()) {
      final methodName = _identifier(method['name']);
      final title = '$name${_title(methodName)}';
      for (final callback
          in (method['callbacks'] as List<Object?>? ?? const [])
              .cast<Map<String, Object?>>()) {
        final index = callback['index'] as int;
        for (final direction in ['input', 'output']) {
          final schema = callback[direction] as Map<String, Object?>;
          final type = _type(schema);
          final suffix = direction == 'input' ? 'Input' : 'Output';
          final codecName = _callbackCodecName(title, index, suffix);
          out.writeln(
            'final class $codecName implements BinaryCodec<$type> { ${_containsObject(schema) ? '$codecName(this._session\$); final NativeSession? _session\$;' : 'const $codecName();'} @override Uint8List encode($type value) { final writer = BinaryWriter();',
          );
          _write(out, schema, 'value', '    ');
          out.writeln(
            'return writer.finish(); } @override $type decode(Uint8List bytes) { final reader = BinaryReader(bytes); final value = ${_read(schema)}; reader.finish(); return value; } }',
          );
        }
      }
    }
  }

  for (final route in routes) {
    final name = _identifier(route['name']);
    final title = _title(name);
    if (route['kind'] == 'signal' || route['kind'] == 'state') {
      final message = route['message'] as Map<String, Object?>;
      out
        ..writeln(
          'final class _${title}Codec implements BinaryCodec<${_type(message)}> {',
        )
        ..writeln(
          _containsObject(message)
              ? '  _${title}Codec(this._session\$);'
              : '  const _${title}Codec();',
        )
        ..writelnIf(
          _containsObject(message),
          '  final NativeSession? _session\$;',
        )
        ..writeln('  @override Uint8List encode(${_type(message)} value) {')
        ..writeln('    final writer = BinaryWriter();');
      _write(out, message, 'value', '    ');
      out
        ..writeln('    return writer.finish();')
        ..writeln('  }')
        ..writeln('  @override ${_type(message)} decode(Uint8List bytes) {')
        ..writeln('    final reader = BinaryReader(bytes);')
        ..writeln('    final value = ${_read(message)};')
        ..writeln('    reader.finish();')
        ..writeln('    return value;')
        ..writeln('  }')
        ..writeln('}');
      continue;
    }
    final request = route['request'] as Map<String, Object?>;
    final response = route['response'] as Map<String, Object?>;
    out
      ..writeln(
        'final class ${title}RequestCodec implements BinaryCodec<${_type(request)}> {',
      )
      ..writeln('  /// Encodes and decodes the Zig $name request.')
      ..writeln(
        _containsObject(request)
            ? '  ${title}RequestCodec(this._session\$);'
            : '  const ${title}RequestCodec();',
      )
      ..writelnIf(
        _containsObject(request),
        '  final NativeSession? _session\$;',
      )
      ..writeln('  @override Uint8List encode(${_type(request)} value) {')
      ..writeln('    final writer = BinaryWriter();');
    _write(out, request, 'value', '    ');
    out
      ..writeln('    return writer.finish();')
      ..writeln('  }')
      ..writeln('  @override ${_type(request)} decode(Uint8List bytes) {')
      ..writeln('    final reader = BinaryReader(bytes);')
      ..writeln('    final value = ${_read(request)};')
      ..writeln('    reader.finish();')
      ..writeln('    return value;')
      ..writeln('  }')
      ..writeln('}')
      ..writeln(
        'final class ${title}ResponseCodec implements BinaryCodec<${_type(response)}> {',
      )
      ..writeln('  /// Encodes and decodes the Zig $name response.')
      ..writeln(
        _containsObject(response)
            ? '  ${title}ResponseCodec(this._session\$);'
            : '  const ${title}ResponseCodec();',
      )
      ..writelnIf(
        _containsObject(response),
        '  final NativeSession? _session\$;',
      )
      ..writeln('  @override Uint8List encode(${_type(response)} value) {')
      ..writeln('    final writer = BinaryWriter();');
    _write(out, response, 'value', '    ');
    out
      ..writeln('    return writer.finish();')
      ..writeln('  }')
      ..writeln('  @override ${_type(response)} decode(Uint8List bytes) {')
      ..writeln('    final reader = BinaryReader(bytes);')
      ..writeln('    final value = ${_read(response)};')
      ..writeln('    reader.finish();')
      ..writeln('    return value;')
      ..writeln('  }')
      ..writeln('}');
    for (final callback
        in (route['callbacks'] as List<Object?>? ?? const [])
            .cast<Map<String, Object?>>()) {
      final index = callback['index'] as int;
      for (final direction in ['input', 'output']) {
        final schema = callback[direction] as Map<String, Object?>;
        final type = _type(schema);
        final suffix = direction == 'input' ? 'Input' : 'Output';
        final codecName = _callbackCodecName(title, index, suffix);
        out
          ..writeln('final class $codecName implements BinaryCodec<$type> {')
          ..writeln(
            _containsObject(schema)
                ? '  $codecName(this._session\$);'
                : '  const $codecName();',
          )
          ..writelnIf(
            _containsObject(schema),
            '  final NativeSession? _session\$;',
          )
          ..writeln('  @override Uint8List encode($type value) {')
          ..writeln('    final writer = BinaryWriter();');
        _write(out, schema, 'value', '    ');
        out
          ..writeln('    return writer.finish();')
          ..writeln('  }')
          ..writeln('  @override $type decode(Uint8List bytes) {')
          ..writeln('    final reader = BinaryReader(bytes);')
          ..writeln('    final value = ${_read(schema)};')
          ..writeln('    reader.finish();')
          ..writeln('    return value;')
          ..writeln('  }')
          ..writeln('}');
      }
    }
  }
  return out.toString();
}

/// Renders protocol metadata without invoking the Zig metadata dumper.
String renderProtocolMetadata(
  List<Map<String, Object?>> routes, {
  List<Map<String, Object?>> objects = const [],
  required bool typedHandlers,
  required String sourcePath,
}) => _render(
  routes,
  objects: objects,
  typedHandlers: typedHandlers,
  sourcePath: sourcePath,
);

Map<String, Object?>? _callbackIn(
  List<Map<String, Object?>> callbacks,
  int index,
) {
  for (final callback in callbacks) {
    if (callback['index'] == index) return callback;
  }
  return null;
}

Map<String, Object?>? _callbackAt(Map<String, Object?> route, int index) {
  for (final item in (route['callbacks'] as List<Object?>? ?? const [])) {
    final callback = item as Map<String, Object?>;
    if (callback['index'] == index) return callback;
  }
  return null;
}

String _callbackCodecName(String title, int index, String direction) =>
    '_$title\$Callback$index\$${direction}Codec';

String _callbackType(Map<String, Object?> callback) {
  final input = callback['input'] as Map<String, Object?>;
  final output = callback['output'] as Map<String, Object?>;
  final result = _isEmpty(output) ? 'void' : _type(output);
  return 'FutureOr<$result> Function(${_isEmpty(input) ? '' : _type(input)})';
}

extension on StringBuffer {
  void writelnIf(bool condition, String value) {
    if (condition) writeln(value);
  }
}

String _identifier(Object? value) {
  final name = '$value';
  if (!RegExp(r'^[a-zA-Z][a-zA-Z0-9_]*$').hasMatch(name)) {
    throw FormatException('Invalid Zig protocol identifier: $name');
  }
  return name;
}

String _title(String name) => name[0].toUpperCase() + name.substring(1);

void _writeNominalDeclaration(StringBuffer out, Map<String, Object?> schema) {
  final name = _identifier(schema['name']);
  final cases = (schema['cases'] as List<Object?>).cast<Map<String, Object?>>();
  final names = <String>{};
  for (final item in cases) {
    final caseName = _identifier(item['name']);
    if (!names.add(caseName) ||
        (_reservedMemberNames.contains(caseName) &&
            (schema['kind'] == 'enum' ||
                !_objectMemberNames.contains(caseName))) ||
        (schema['kind'] == 'enum' &&
            (caseName == name ||
                {
                  'values',
                  'index',
                  'name',
                  'hashCode',
                  'runtimeType',
                  'toString',
                }.contains(caseName) ||
                (schema['exhaustive'] == false &&
                    (caseName == 'value' || caseName == 'unknown'))))) {
      throw FormatException(
        'Reserved or duplicate ${schema['kind']} case name: $name.$caseName',
      );
    }
  }
  if (schema['kind'] == 'enum') {
    if (schema['exhaustive'] == false) {
      out.writeln('sealed class $name {');
      out.writeln('  const $name._(this.value);');
      out.writeln('  final int value;');
      for (final item in cases) {
        final caseName = _identifier(item['name']);
        out.writeln(
          '  const factory $name.$caseName() = $name${_title(caseName)};',
        );
      }
      out.writeln('  const factory $name.unknown(int value) = ${name}Unknown;');
      out.writeln('}');
      for (final item in cases) {
        final caseName = _identifier(item['name']);
        final variant = '$name${_title(caseName)}';
        out.writeln(
          'final class $variant extends $name { const $variant() : super._(${item['value']}); }',
        );
      }
      out.writeln(
        'final class ${name}Unknown extends $name { const ${name}Unknown(int value) : super._(value); }',
      );
      out.writeln();
      return;
    }
    out.writeln(
      'enum $name {${cases.map((item) => _identifier(item['name'])).join(', ')}}',
    );
    return;
  }
  out.writeln('sealed class $name {');
  out.writeln('  const $name._();');
  for (final item in cases) {
    final caseName = _identifier(item['name']);
    final variant = '$name${_title(caseName)}';
    final type = _type(item['type'] as Map<String, Object?>);
    out.writeln(
      '  ${type == 'Null' ? 'const factory $name.$caseName() = $variant;' : 'const factory $name.$caseName($type value) = $variant;'}',
    );
  }
  out.writeln('}');
  for (final item in cases) {
    final caseName = _identifier(item['name']);
    final variant = '$name${_title(caseName)}';
    final type = _type(item['type'] as Map<String, Object?>);
    out.writeln(
      type == 'Null'
          ? 'final class $variant extends $name { const $variant() : super._(); }'
          : 'final class $variant extends $name { final $type value; const $variant(this.value) : super._(); }',
    );
  }
  out.writeln();
}

bool _isEmpty(Map<String, Object?> metadata) =>
    metadata['kind'] == 'empty' ||
    (metadata['kind'] == 'struct' &&
        (metadata['fields'] as List<Object?>).isEmpty);

/// True when plain Dart `T?` cannot represent an optional value: the inner
/// value is itself optional or empty, so present-null would read as absent.
bool _isLossyOptional(Map<String, Object?> metadata) {
  if (metadata['kind'] != 'optional') return false;
  final child = metadata['type'] as Map<String, Object?>;
  return child['kind'] == 'optional' || _isEmpty(child);
}

bool _containsObject(Map<String, Object?> schema) => switch (schema['kind']) {
  'object' => true,
  'optional' ||
  'array' ||
  'slice' => _containsObject(schema['type'] as Map<String, Object?>),
  'struct' =>
    (schema['fields'] as List<Object?>).cast<Map<String, Object?>>().any(
      (f) => _containsObject(f['type'] as Map<String, Object?>),
    ),
  'union' =>
    (schema['cases'] as List<Object?>).cast<Map<String, Object?>>().any(
      (c) => _containsObject(c['type'] as Map<String, Object?>),
    ),
  _ => false,
};

String _codecInstance(
  String className,
  Map<String, Object?> schema,
  String sessionExpression,
) => _containsObject(schema)
    ? '$className($sessionExpression)'
    : 'const $className()';

String _type(Map<String, Object?> metadata) => switch (metadata['kind']) {
  'enum' || 'union' || 'object' => _identifier(metadata['name']),
  'optional' =>
    _isLossyOptional(metadata)
        ? 'Optional<${_type(metadata['type'] as Map<String, Object?>)}>'
        : '${_type(metadata['type'] as Map<String, Object?>)}?',
  'array' ||
  'slice' => 'List<${_type(metadata['type'] as Map<String, Object?>)}>',
  'int' when const [8, 16, 32, 64].contains(metadata['bits']) => 'int',
  'float' when const [32, 64].contains(metadata['bits']) => 'double',
  'bool' => 'bool',
  'text' => 'String',
  'bytes' => 'Uint8List',
  'empty' => 'Null',
  'struct' when (metadata['fields'] as List<Object?>).isEmpty => 'Null',
  'struct' =>
    '({${(metadata['fields'] as List<Object?>).map((field) {
      final item = field as Map<String, Object?>;
      return '${_type(item['type'] as Map<String, Object?>)} ${_identifier(item['name'])}';
    }).join(', ')}})',
  final Object? kind => throw FormatException(
    'Unsupported protocol type: $kind',
  ),
};

String _method(Map<String, Object?> metadata) => switch (metadata['kind']) {
  'int' when const [8, 16, 32, 64].contains(metadata['bits']) =>
    '${metadata['signed'] == true ? 'i' : 'u'}${metadata['bits']}',
  'float' when const [32, 64].contains(metadata['bits']) =>
    'f${metadata['bits']}',
  'bool' => 'boolean',
  'text' => 'string',
  'bytes' => 'bytes',
  final Object? kind => throw FormatException('Unsupported scalar type: $kind'),
};

// Empty records need neither encoding nor validation. Arrays still validate
// their length, even when their elements carry no bytes.
bool _writesValue(Map<String, Object?> metadata) {
  if (_isEmpty(metadata)) return false;
  if (metadata['kind'] == 'struct') {
    return (metadata['fields'] as List<Object?>)
        .cast<Map<String, Object?>>()
        .any((field) => _writesValue(field['type'] as Map<String, Object?>));
  }
  return true;
}

void _write(
  StringBuffer out,
  Map<String, Object?> metadata,
  String value,
  String indent,
) {
  if (metadata['kind'] == 'optional') {
    final child = metadata['type'] as Map<String, Object?>;
    if (_isLossyOptional(metadata)) {
      out.writeln('$indent writer.boolean($value is Some);');
      if (!_writesValue(child)) return;
      out.writeln('$indent if ($value case Some(value: final present)) {');
      _write(out, child, 'present', '$indent  ');
      out.writeln('$indent}');
      return;
    }
    out.writeln('$indent writer.boolean($value != null);');
    if (!_writesValue(child)) return;
    out.writeln('if ($value case final present?) {');
    _write(out, child, 'present', '$indent  ');
    out.writeln('}');
    return;
  }
  if (metadata['kind'] == 'array') {
    final length = metadata['length'] as int;
    out.writeln(
      'if (${length == 0 ? '$value.isNotEmpty' : '$value.length != $length'}) {',
    );
    out.writeln(
      "$indent  throw FormatException('Expected array of length $length');",
    );
    out.writeln('}');
    if (length == 0 ||
        !_writesValue(metadata['type'] as Map<String, Object?>)) {
      return;
    }
    out.writeln('for (final item in $value) {');
    _write(out, metadata['type'] as Map<String, Object?>, 'item', '$indent  ');
    out.writeln('}');
    return;
  }
  if (metadata['kind'] == 'slice') {
    final child = metadata['type'] as Map<String, Object?>;
    out.writeln('$indent writer.u32($value.length);');
    if (!_writesValue(child)) return;
    out.writeln('$indent for (final item in $value) {');
    _write(out, child, 'item', '$indent  ');
    out.writeln('$indent}');
    return;
  }
  if (metadata['kind'] == 'object') {
    out.writeln('$indent writer.u32($value._identity\$.\$1);');
    out.writeln('$indent writer.u32($value._identity\$.\$2);');
    out.writeln('$indent writer.u32($value._identity\$.\$3);');
    return;
  }
  if (metadata['kind'] == 'struct') {
    for (final field in metadata['fields'] as List<Object?>) {
      final item = field as Map<String, Object?>;
      _write(
        out,
        item['type'] as Map<String, Object?>,
        '$value.${_identifier(item['name'])}',
        indent,
      );
    }
    return;
  }
  if (metadata['kind'] == 'enum') {
    final name = _identifier(metadata['name']);
    if (metadata['exhaustive'] == false) {
      final bits = metadata['bits'] as int;
      final signed = metadata['signed'] == true;
      final min = signed ? -(1 << (bits - 1)) : 0;
      final max = signed ? (1 << (bits - 1)) - 1 : (1 << bits) - 1;
      out.writeln('$indent if ($value.value < $min || $value.value > $max) {');
      out.writeln(
        "$indent  throw FormatException('Tag for $name out of range: \${$value.value}');",
      );
      out.writeln('$indent}');
      out.writeln('$indent writer.${signed ? 'i' : 'u'}$bits($value.value);');
      return;
    }
    out.writeln(
      '$indent writer.${metadata['signed'] == true ? 'i' : 'u'}${metadata['bits']}(switch ($value) {',
    );
    for (final item
        in (metadata['cases'] as List<Object?>).cast<Map<String, Object?>>()) {
      out.writeln(
        '$indent $name.${_identifier(item['name'])} => ${item['value']},',
      );
    }
    out.writeln('$indent });');
    return;
  }
  if (metadata['kind'] == 'union') {
    final name = _identifier(metadata['name']);
    final cases = (metadata['cases'] as List<Object?>)
        .cast<Map<String, Object?>>();
    final method =
        '${metadata['signed'] == true ? 'i' : 'u'}${metadata['bits']}';
    out.writeln('$indent switch ($value) {');
    for (final item in cases) {
      final caseName = _identifier(item['name']);
      final type = item['type'] as Map<String, Object?>;
      final variant = '$name${_title(caseName)}';
      out.writeln(
        '$indent  case $variant ${_writesValue(type) ? '(:final value)' : '()'}: {',
      );
      out.writeln('$indent    writer.$method(${item['value']});');
      if (_writesValue(type)) _write(out, type, 'value', '$indent    ');
      out.writeln('$indent  }');
    }
    out.writeln('$indent}');
    return;
  }
  if (metadata['kind'] == 'empty') return;
  out.writeln('$indent writer.${_method(metadata)}($value);');
}

String _read(Map<String, Object?> metadata) {
  if (metadata['kind'] == 'optional') {
    final child = metadata['type'] as Map<String, Object?>;
    if (_isLossyOptional(metadata)) {
      final childType = _type(child);
      return 'reader.boolean() ? Optional<$childType>.some(${_read(child)}) : const Optional<$childType>.none()';
    }
    return 'reader.boolean() ? ${_read(child)} : null';
  }
  if (metadata['kind'] == 'array') {
    final length = metadata['length'] as int;
    final child = metadata['type'] as Map<String, Object?>;
    return 'List.generate($length, (_) => ${_read(child)}, growable: false)';
  }
  if (metadata['kind'] == 'slice') {
    final child = metadata['type'] as Map<String, Object?>;
    return 'List.generate(reader.collectionLength(), (_) => ${_read(child)}, growable: false)';
  }
  if (metadata['kind'] == 'object') {
    return '_bindObject\$(_session\$, reader, ${_identifier(metadata['name'])}._)';
  }
  if (_isEmpty(metadata)) return 'null';
  if (metadata['kind'] == 'bytes') return 'Uint8List.fromList(reader.bytes())';
  if (metadata['kind'] == 'struct') {
    final fields = (metadata['fields'] as List<Object?>).map((field) {
      final item = field as Map<String, Object?>;
      return '${_identifier(item['name'])}: ${_read(item['type'] as Map<String, Object?>)}';
    });
    return '(${fields.join(', ')})';
  }
  if (metadata['kind'] == 'enum') {
    final name = _identifier(metadata['name']);
    final cases = (metadata['cases'] as List<Object?>)
        .cast<Map<String, Object?>>();
    final method =
        '${metadata['signed'] == true ? 'i' : 'u'}${metadata['bits']}';
    if (metadata['exhaustive'] == false) {
      return 'switch (reader.$method()) {${cases.map((item) => "${item['value']} => $name.${_identifier(item['name'])}(),").join(' ')}'
          ' final tag => $name.unknown(tag),}';
    }
    return 'switch (reader.$method()) {${cases.map((item) => "${item['value']} => $name.${_identifier(item['name'])},").join(' ')}'
        " _ => throw FormatException('Unknown $name tag'),}";
  }
  if (metadata['kind'] == 'union') {
    final name = _identifier(metadata['name']);
    final method =
        '${metadata['signed'] == true ? 'i' : 'u'}${metadata['bits']}';
    final cases = (metadata['cases'] as List<Object?>)
        .cast<Map<String, Object?>>();
    return 'switch (reader.$method()) {${cases.map((item) {
      final type = item['type'] as Map<String, Object?>;
      final variant = '$name${_title(_identifier(item['name']))}';
      return '${item['value']} => ${_isEmpty(type) ? '$variant()' : '$variant(${_read(type)})'},';
    }).join(' ')} _ => throw FormatException(\'Unknown $name tag\'),}';
  }
  return 'reader.${_method(metadata)}()';
}
