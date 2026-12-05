import 'package:memory_transport_example/memory_transport_example.dart';

Future<void> main() async {
  final transport = MemoryTransport(
    handler: (context, bytes) async {
      if (context.route != ZigApi.addRoute) {
        await context.fail('Unknown operation');
        return;
      }
      final request = const AddRequestCodec().decode(bytes);
      await context.complete(
        const AddResponseCodec().encode(request.arg0 + request.arg1),
      );
    },
  );
  final session = NativeSession(transport: transport);
  try {
    final sum = await ZigApi(session).add(20, 22);
    if (sum != 42) throw StateError('In-memory call returned $sum');
    print('In-memory sum: $sum');
  } finally {
    await session.close();
  }
}
