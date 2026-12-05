import 'package:web_example/web_example.dart';

Future<void> main() async {
  await initializeZig();
  final session = createSession();
  try {
    final api = ZigApi(session);
    final status = api.status.values.first;
    if (!await api.health() || !await status) {
      throw StateError('Web health check failed');
    }
    final sum = await api.add(20, 22);
    if (sum != 42 ||
        await api.subtract(50, 8, timeout: const Duration(seconds: 5)) != 42) {
      throw StateError('Web positional calls failed');
    }
    print('Web sum: $sum');
  } finally {
    await session.close();
  }
}
