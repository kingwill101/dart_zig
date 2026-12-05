import 'dart:async';
import 'dart:typed_data';

import 'package:dart_zig/dart_zig.dart';
import 'package:test/test.dart';

void main() {
  test('cleanup can request close again without restarting shutdown', () async {
    final session = NativeSession(
      transport: MemoryTransport(handler: (_, _) async {}),
    );
    Future<void>? nestedClose;
    var cleanups = 0;
    session.cleanup.defer(() {
      cleanups++;
      nestedClose = session.close();
    });
    final closing = session.close();
    await closing;
    expect(nestedClose, same(closing));
    expect(session.close(), same(closing));
    expect(cleanups, 1);
  });

  test('configured call and payload limits govern admission', () async {
    final release = Completer<void>();
    final session = NativeSession(
      options: const SessionOptions(maxPending: 1, maxBytes: 4),
      transport: MemoryTransport(
        handler: (context, bytes) async {
          await release.future;
          if (!context.cancellation.isCancelled) {
            await context.complete(bytes);
          }
        },
      ),
    );
    addTearDown(() async {
      if (!release.isCompleted) release.complete();
      await session.close();
    });
    expect(
      () => session.call(1, Uint8List(5)),
      throwsA(
        isA<NativeException>().having((e) => e.code, 'code', 'too_large'),
      ),
    );
    final call = session.call(1, Uint8List(4));
    expect(
      () => session.call(1, Uint8List(1)),
      throwsA(isA<NativeException>().having((e) => e.code, 'code', 'busy')),
    );
    release.complete();
    expect(await call.result, hasLength(4));
    expect(await session.call(1, Uint8List(1)).result, hasLength(1));
  });

  test('session options preserve the existing defaults', () {
    const options = SessionOptions();
    expect(options.maxPending, 256);
    expect(options.maxBytes, 8 * 1024 * 1024);
    expect(options.maxPendingBytes, options.maxBytes);
    expect(options.queueCapacity, 256);
    expect(options.workers, 1);
    expect(options.batchSize, 32);
  });

  test('session options reach NativeSession and are validated there', () async {
    const options = SessionOptions(
      maxPending: 7,
      maxBytes: 4096,
      maxPendingBytes: 2048,
      queueCapacity: 9,
      workers: 2,
      batchSize: 4,
    );
    final session = NativeSession(
      transport: MemoryTransport(handler: (_, _) async {}),
      options: options,
    );
    expect(session.options, same(options));
    expect(session.maxPending, 7);
    expect(session.maxBytes, 4096);
    expect(session.maxPendingBytes, 2048);
    expect(session.batchSize, 4);
    await session.close();

    final invalid = <SessionOptions>[
      const SessionOptions(maxPending: 0),
      const SessionOptions(maxBytes: 0),
      const SessionOptions(maxPendingBytes: 0),
      const SessionOptions(queueCapacity: 0),
      const SessionOptions(workers: 0),
      const SessionOptions(workers: 65),
      const SessionOptions(batchSize: 0),
      const SessionOptions(batchSize: 1025),
    ];
    for (final options in invalid) {
      expect(
        () => NativeSession(options: options),
        throwsArgumentError,
        reason: 'Expected invalid options to be rejected: $options',
      );
    }
  });
}
