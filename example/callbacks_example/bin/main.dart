import 'package:callbacks_example/callbacks_example.dart';

Future<void> main() async {
  await initializeZig();
  final session = createSession(options: const SessionOptions(workers: 1));
  try {
    final api = ZigApi(session);
    final result = await api.askDart(
      21,
      (value) async => await api.add(value, value),
    );
    if (result != 42) throw StateError('Callback returned $result');
    print('Callback result: $result');
  } finally {
    await session.close();
  }
}
