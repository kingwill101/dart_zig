import 'package:signals_state_example/signals_state_example.dart';

Future<void> main() async {
  await initializeZig();
  final session = createSession();
  try {
    final api = ZigApi(session);
    final event = api.notifications.values.first;
    await api.publish('hello');
    final notification = await event;
    print('Signal: $notification');

    final updates = api.updates;
    final first = updates.values.first;
    await updates.send('ready');
    final received = await first;
    print('State: $received');
    final replay = await updates.values.first;
    print('Replay: $replay');
  } finally {
    await session.close();
  }
  if (session.liveBuffers != 0) {
    throw StateError('Value subscriptions retained native attachment leases');
  }
}
