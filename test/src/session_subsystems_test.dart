import 'dart:async';
import 'dart:typed_data';

import 'package:dart_zig/dart_zig.dart';
import 'package:test/test.dart';

class _ByteCodec implements BinaryCodec<int> {
  const _ByteCodec();

  @override
  Uint8List encode(int value) => Uint8List.fromList([value]);

  @override
  int decode(Uint8List bytes) => bytes.single;
}

class _UnprintableError {
  @override
  String toString() => throw StateError('error formatter failed');
}

void main() {
  const codec = _ByteCodec();
  final nativeError = isA<NativeException>();

  test(
    'callback errors with a throwing toString still reply with failure',
    () async {
      late int callbackId;
      final session = NativeSession(
        transport: MemoryTransport(
          handler: (context, bytes) async {
            await context.complete(await context.callback(callbackId, bytes));
          },
        ),
      );
      addTearDown(session.close);
      callbackId = session.registerCallback((_) => throw _UnprintableError());
      await expectLater(
        session
            .call(1, codec.encode(7))
            .result
            .timeout(const Duration(seconds: 2)),
        throwsA(nativeError),
      );
    },
  );

  test(
    'a callback cancelled earlier in the drained batch is not invoked',
    () async {
      late int firstId;
      late int secondId;
      final session = NativeSession(
        transport: MemoryTransport(
          handler: (context, bytes) async {
            await context.complete(
              await context.callback(
                context.route == 1 ? firstId : secondId,
                bytes,
              ),
            );
          },
        ),
      );
      addTearDown(session.close);
      late NativeCall second;
      var secondInvocations = 0;
      firstId = session.registerCallback((bytes) {
        second.cancel();
        return bytes;
      });
      secondId = session.registerCallback((bytes) {
        secondInvocations++;
        return bytes;
      });
      final first = session.call(1, codec.encode(7));
      second = session.call(2, codec.encode(9));
      final cancelled = expectLater(second.result, throwsA(nativeError));
      expect(await first.result, [7]);
      await cancelled;
      expect(secondInvocations, 0);
    },
  );

  test(
    'failed scoped callback registration rolls back the raw registration',
    () async {
      final session = NativeSession(
        transport: MemoryTransport(
          handler: (context, bytes) async {
            await context.complete(await context.callback(1, bytes));
          },
        ),
      );
      addTearDown(session.close);
      await session.cleanup.close();
      var called = false;
      expect(
        () => session.registerTypedCallback<int, int>(
          (value) {
            called = true;
            return value;
          },
          input: codec,
          output: codec,
        ),
        throwsStateError,
      );
      await expectLater(
        session.call(1, codec.encode(7)).result,
        throwsA(nativeError),
      );
      expect(called, isFalse);
    },
  );

  test('typed callbacks round-trip, reenter, and unregister', () async {
    late int callbackId;
    final session = NativeSession(
      transport: MemoryTransport(
        handler: (context, bytes) async {
          final result = context.route == 1
              ? await context.callback(callbackId, bytes)
              : bytes;
          await context.complete(result);
        },
      ),
    );
    addTearDown(session.close);
    var invocations = 0;
    final callback = session.registerTypedCallback<int, int>(
      (value) async {
        invocations++;
        // A callback can await another operation on the same session.
        return codec.decode(
          await session.call(2, codec.encode(value * 2)).result,
        );
      },
      input: codec,
      output: codec,
    );
    callbackId = callback.id;
    expect(codec.decode(await session.call(1, codec.encode(21)).result), 42);
    expect(invocations, 1);
    callback.dispose();
    callback.dispose();
    await expectLater(
      session.call(1, codec.encode(21)).result,
      throwsA(nativeError),
    );
    expect(invocations, 1);
  });

  test('callback errors fail the call without closing the session', () async {
    late int callbackId;
    final session = NativeSession(
      transport: MemoryTransport(
        handler: (context, bytes) async {
          await context.complete(await context.callback(callbackId, bytes));
        },
      ),
    );
    addTearDown(session.close);
    var fail = true;
    final callback = session.registerTypedCallback<int, int>(
      (value) {
        if (fail) throw StateError('callback failure');
        return value;
      },
      input: codec,
      output: codec,
    );
    callbackId = callback.id;
    await expectLater(
      session.call(1, codec.encode(7)).result,
      throwsA(nativeError),
    );
    fail = false;
    expect(codec.decode(await session.call(1, codec.encode(7)).result), 7);
  });

  test(
    'close cancels a call while its Dart callback is still running',
    () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      final returned = Completer<void>();
      late int callbackId;
      final session = NativeSession(
        transport: MemoryTransport(
          handler: (context, bytes) async {
            await context.complete(await context.callback(callbackId, bytes));
          },
        ),
      );
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        await session.close();
      });
      final callback = session.registerTypedCallback<int, int>(
        (value) async {
          entered.complete();
          await release.future;
          returned.complete();
          return value;
        },
        input: codec,
        output: codec,
      );
      callbackId = callback.id;
      final pending = session.call(1, codec.encode(7));
      final failure = expectLater(
        pending.result,
        throwsA(nativeError.having((e) => e.code, 'code', 'closed')),
      );
      await entered.future;
      await session.close();
      await failure;
      // Closing cannot stop user Dart code, but a late reply must be harmless.
      release.complete();
      await returned.future;
      callback.dispose();
      expect(
        () => session.registerTypedCallback<int, int>(
          (value) => value,
          input: codec,
          output: codec,
        ),
        throwsA(nativeError),
      );
    },
  );

  test('explicit cancellation and deadlines reach the handler', () async {
    for (final deadline in [false, true]) {
      final entered = Completer<void>();
      final cancelled = Completer<void>();
      final session = NativeSession(
        transport: MemoryTransport(
          handler: (context, _) async {
            entered.complete();
            await context.cancellation.cancelled;
            cancelled.complete();
          },
        ),
      );
      addTearDown(session.close);
      final call = session.call(
        1,
        Uint8List(0),
        timeout: deadline ? const Duration(milliseconds: 20) : null,
      );
      final failure = expectLater(
        call.result,
        throwsA(
          nativeError.having(
            (e) => e.code,
            'code',
            deadline ? 'deadline' : 'cancelled',
          ),
        ),
      );
      await entered.future;
      if (!deadline) call.cancel();
      await failure;
      await cancelled.future;
      await session.close();
    }
  });

  test(
    'paused streams withhold credit and cancellation releases producer',
    () async {
      final attemptingSecond = Completer<void>();
      final released = Completer<void>();
      final first = Completer<void>();
      final second = Completer<void>();
      var emitted = 0;
      final session = NativeSession(
        transport: MemoryTransport(
          handler: (context, bytes) async {
            if (context.route == 2) {
              await context.complete(bytes);
              return;
            }
            try {
              for (var value = 1; ; value++) {
                if (value == 2) attemptingSecond.complete();
                await context.item(codec.encode(value));
                emitted++;
              }
            } finally {
              released.complete();
            }
          },
        ),
      );
      addTearDown(session.close);
      late StreamSubscription<Uint8List> subscription;
      subscription = session.stream(1, Uint8List(0)).listen((bytes) {
        if (bytes.single == 1) {
          subscription.pause();
          first.complete();
        } else if (bytes.single == 2) {
          subscription.pause();
          second.complete();
        }
      });
      addTearDown(subscription.cancel);
      await first.future;
      await attemptingSecond.future;
      expect(codec.decode(await session.call(2, codec.encode(42)).result), 42);
      expect(emitted, 1);
      subscription.resume();
      await second.future;
      await subscription.cancel();
      await released.future;
    },
  );
}
