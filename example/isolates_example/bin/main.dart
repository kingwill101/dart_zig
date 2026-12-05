import 'dart:isolate';

import 'package:isolates_example/isolates_example.dart';

Future<int> calculate() async {
  final session = createSession();
  try {
    return await ZigApi(session).add(20, 22);
  } finally {
    await session.close();
  }
}

Future<void> main() async {
  await initializeZig();
  final results = await Future.wait([
    Isolate.run(calculate),
    Isolate.run(calculate),
  ]);
  if (results.any((result) => result != 42)) {
    throw StateError('An isolate returned an incorrect sum: $results');
  }
  print('Isolate results: $results');
}
