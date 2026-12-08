import 'dart:js_interop';

import 'package:dart_zig/web.dart' show WebTransport;
import 'package:runtime_fixture/checks.dart';
import 'package:runtime_fixture/runtime_fixture.dart';

@JS()
extension type SenderApi(JSObject _) implements JSObject {
  @JS('test_web_sender_emit')
  external int emit(int value);
  @JS('test_web_sender_release')
  external void release();
}

Future<void> main() async {
  await initializeZig();
  final session = createSession(
    options: const SessionOptions(queueCapacity: 1),
  );
  final transport = session.transport as WebTransport;
  final host = SenderApi(transport.api);
  try {
    final api = ZigApi(session);
    await api.captureSender();
    final event = api.notice.stream.first;
    check(host.emit(42) == 0, 'custom Wasm host export emitted');
    check(host.emit(43) == 1, 'owned Web sender reports Full without waiting');
    transport.notifyWork();
    final pack = await event;
    try {
      check(
        pack.message == 42 && pack.attachment.copy().toString() == '[9, 8, 7]',
        'host-triggered Wasm sender delivery',
      );
    } finally {
      pack.dispose();
    }
  } finally {
    await session.close();
  }
  check(host.emit(1) == 2, 'Wasm sender detached after runtime destruction');
  host.release();
  transport
      .notifyWork(); // Safe no-op after close; must not start a polling loop.
  final tiny = createSession(options: const SessionOptions(maxBytes: 8));
  try {
    await ZigApi(tiny).captureSender();
    check(host.emit(1) == 5, 'owned Web sender enforces encoded byte limit');
  } finally {
    await tiny.close();
    host.release();
  }
  await runPortableChecks();
  print('Wasm subsystem checks passed');
}
