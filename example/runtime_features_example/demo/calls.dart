/// Synchronous and asynchronous typed calls through the example facade.
library;

import 'package:runtime_features_example/runtime_features_example.dart';

Future<void> main() async {
  await initializeZig();
  final session = createSession();
  try {
    final api = FeatureApi(session);
    final synchronous = api.sumSync(20, 22);
    final asynchronous = await api.sum(const SumArgs(a: 20, b: 22));
    if (synchronous != 42 || asynchronous != 42) {
      throw StateError('Runtime call results did not match');
    }
    print('Synchronous sum: $synchronous');
    print('Asynchronous sum: $asynchronous');
  } finally {
    await session.close();
  }
}
