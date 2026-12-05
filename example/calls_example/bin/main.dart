import 'package:calls_example/calls_example.dart';

Future<void> main() async {
  await initializeZig();
  final session = createSession();
  try {
    if (!await ZigApi(session).health()) {
      throw StateError('Native health check failed');
    }
    // #region typed-call
    final sum = await ZigApi(session).add(20, 22);
    // #endregion
    if (sum != 42 ||
        await ZigApi(session).addRecord((a: 20, b: 22)) != 42 ||
        await ZigApi(session)
                .startAdd(20, 22, timeout: const Duration(seconds: 5))
                .result !=
            42) {
      throw StateError('Positional or record call failed');
    }
    print('20 + 22 = $sum');
  } finally {
    await session.close();
  }
}
