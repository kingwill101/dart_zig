import 'dart:async';
import 'dart:typed_data';

import 'package:dart_zig/dart_zig.dart';
import 'package:test/test.dart';

final class _BorrowingCodec implements BinaryCodec<Uint8List> {
  const _BorrowingCodec();

  @override
  Uint8List encode(Uint8List value) => Uint8List.fromList(value);

  @override
  Uint8List decode(Uint8List bytes) => bytes;
}

final class _TextCodec implements BinaryCodec<String> {
  const _TextCodec();

  @override
  Uint8List encode(String value) {
    final writer = BinaryWriter();
    writer.string(value);
    return writer.finish();
  }

  @override
  String decode(Uint8List bytes) {
    final reader = BinaryReader(bytes);
    final value = reader.string();
    reader.finish();
    return value;
  }
}

void main() {
  group('SignalEndpoint', () {
    test('values preserves pause overflow errors and cancellation', () async {
      final session = NativeSession(
        transport: MemoryTransport(
          handler: (context, bytes) => context.signal(context.route, bytes),
        ),
      );
      addTearDown(session.close);
      final endpoint = SignalEndpoint<String>(
        session,
        7,
        const _TextCodec(),
        maxMessages: 1,
      );
      final errors = <Object>[];
      final done = Completer<void>();
      final subscription = endpoint.values.listen(
        (_) => fail('Paused overflowing values should not be delivered'),
        onError: errors.add,
        onDone: done.complete,
      )..pause();
      Future<void> deliver(String message) async {
        final received = session.ownedSignals.first;
        await endpoint.send(message);
        (await received).dispose();
      }

      await deliver('one');
      await deliver('two');
      subscription.resume();
      await done.future;
      expect(errors, [
        isA<NativeException>().having((e) => e.code, 'code', 'signal_overflow'),
      ]);
      final values = <String>[];
      final cancelled = endpoint.values.listen(values.add);
      await cancelled.cancel();
      await deliver('three');
      expect(values, isEmpty);
    });

    test('values decodes signal metadata and replays state values', () async {
      final transport = MemoryTransport(
        handler: (context, bytes) => context.signal(context.route, bytes),
      );
      final session = NativeSession(transport: transport);
      final signal = SignalEndpoint<String>(session, 7, const _TextCodec());
      final state = SignalEndpoint<String>(
        session,
        8,
        const _TextCodec(),
        state: true,
      );
      try {
        final signalValue = signal.values.first;
        await signal.send('hello');
        expect(await signalValue, 'hello');

        final stateValue = state.values.first;
        await state.send('ready');
        expect(await stateValue, 'ready');
        expect(await state.values.first, 'ready');
      } finally {
        await session.close();
      }
    });

    test(
      'borrowed metadata remains independent of a released source frame',
      () async {
        final transport = MemoryTransport(
          handler: (context, bytes) => context.signal(context.route, bytes),
        );
        final session = NativeSession(transport: transport);
        Uint8List? sourceFrame;
        final sourceSubscription = session.ownedSignals.listen((event) {
          sourceFrame = event.buffer.view;
          event.dispose();
        });
        final endpoint = SignalEndpoint<Uint8List>(
          session,
          7,
          const _BorrowingCodec(),
        );
        try {
          final received = endpoint.stream.first;
          await endpoint.send(Uint8List.fromList([10, 20, 30]));
          final pack = await received;
          try {
            expect(sourceFrame, isNotNull);
            expect(pack.message, orderedEquals([10, 20, 30]));
            // The metadata begins after its four-byte length prefix. A decoder
            // borrowing the native frame would observe this later mutation.
            sourceFrame![4] = 99;
            expect(pack.message, orderedEquals([10, 20, 30]));
          } finally {
            pack.dispose();
          }
        } finally {
          await sourceSubscription.cancel();
          await session.close();
        }
      },
    );
  });
}
