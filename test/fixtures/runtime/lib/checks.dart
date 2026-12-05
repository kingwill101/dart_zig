import 'dart:async';
import 'dart:typed_data';

import 'runtime_fixture.dart';

void check(bool condition, String message) {
  if (!condition) throw StateError(message);
}

Future<void> expectFailure(
  Future<Object?> future, {
  bool Function(Object)? matches,
}) async {
  try {
    await future;
  } catch (error) {
    if (matches != null && !matches(error)) rethrow;
    return;
  }
  throw StateError('Expected operation to fail');
}

Future<void> runPortableChecks({bool checkNativeRetention = false}) async {
  await initializeZig();
  final diagnostics = <String>[];
  final session = createSession(
    onDiagnostic: (event) => diagnostics.add(event.kind),
    // A leaked stream/callback task would leave only one backend slot and
    // deadlock the subsequent callback's reentrant call.
    options: const SessionOptions(maxPending: 2),
  );
  final baselineBuffers = session.liveBuffers;
  final api = ZigApi(session);
  Uint8List? ownedView;
  final releaseCallback = Completer<void>();
  try {
    check(await api.add(20, 22) == 42, 'generated positional call');
    check(await api.startAdd(30, 12).result == 42, 'cancellable call');
    await expectFailure(
      api.add(0x7fffffff, 1),
      matches: (error) => error is NativeException,
    );
    check(
      (await api.count(2, 3).toList()).toString() == '[2, 3, 4]',
      'stream completion',
    );
    final iterator = StreamIterator(api.count(5, 100));
    check(
      await iterator.moveNext() && iterator.current == 5,
      'first stream credit',
    );
    check(await api.add(1, 2) == 3, 'call while stream is paused');
    await iterator.cancel();
    check(await api.add(1, 2) == 3, 'call after stream cancellation');

    final logged = session.logs.first;
    await api.logMessage();
    final log = await logged;
    check(
      log.scope == 'subsystem' && log.message == 'log message',
      'native/Web logging',
    );
    check(
      diagnostics.contains('started') && diagnostics.contains('completed'),
      'session diagnostics',
    );
    check(session.stats.delivered > 0, 'runtime delivery counters');

    final notice = api.notice.stream.first;
    final state = api.current.values.first;
    await api.publish(7);
    final pack = await notice;
    try {
      check(pack.message == 7, 'signal metadata');
      check(
        pack.attachment.copy().toString() == '[3, 1, 4]',
        'attachment envelope',
      );
    } finally {
      pack.dispose();
    }
    check(await state == 7, 'state delivery');
    check(await api.current.values.first == 7, 'state replay');

    final callbackId = session.registerCallback((bytes) async {
      check(await api.add(20, 22) == 42, 'callback reentry');
      return Uint8List.fromList([bytes.single * 6]);
    });
    final request = BinaryWriter()
      ..u32(callbackId)
      ..u8(7);
    check(
      (await session.call(100, request.finish()).result).single == 42,
      'native/Web deferred callback roundtrip',
    );
    session.unregisterCallback(callbackId);
    await expectFailure(
      session.call(100, request.finish()).result,
      matches: (error) => error is NativeException,
    );

    final entered = Completer<void>();
    final returned = Completer<void>();
    final blockedId = session.registerCallback((bytes) async {
      entered.complete();
      await releaseCallback.future;
      returned.complete();
      return bytes;
    });
    final blockedRequest = BinaryWriter()
      ..u32(blockedId)
      ..u8(1);
    final blocked = session.call(100, blockedRequest.finish());
    final cancelled = expectFailure(
      blocked.result,
      matches: (error) => error is NativeException && error.code == 'cancelled',
    );
    await entered.future;
    blocked.cancel();
    await cancelled;
    releaseCallback.complete();
    await returned.future;
    final afterCancelId = session.registerCallback((bytes) async {
      check(await api.add(20, 22) == 42, 'cancel returned backend task credit');
      return bytes;
    });
    final afterCancel = BinaryWriter()
      ..u32(afterCancelId)
      ..u8(9);
    check(
      (await session.call(100, afterCancel.finish()).result).single == 9,
      'deferred cancellation releases both backend slots',
    );

    final buffer = await session
        .callBuffer(
          ZigApi.addRoute,
          const AddRequestCodec().encode((arg0: 20, arg1: 22)),
        )
        .result;
    final slice = buffer.slice(0, 1);
    ownedView = slice.asOwnedView();
    buffer.dispose();
    slice.dispose();
    check(ownedView.single == 42, 'owned view survives originating buffers');
  } finally {
    if (!releaseCallback.isCompleted) releaseCallback.complete();
    await session.close();
  }
  if (checkNativeRetention) {
    check(
      session.liveBuffers == baselineBuffers + 1,
      'the live view retains exactly one native allocation after session close',
    );
  }
  check(ownedView.single == 42, 'owned view survives session destruction');
  // GC finalization is intentionally not asserted: its timing is nondeterministic.
}
