import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:runtime_fixture/checks.dart';
import 'package:runtime_fixture/runtime_fixture.dart';
import 'package:runtime_fixture/src/ffi.g.dart' as native;
import 'package:runtime_fixture/src/ffi_app.g.dart' as extra;
import 'package:runtime_fixture/src/generated/runtime_bindings.g.dart'
    show createBridge;

Future<void> until(bool Function() predicate) async {
  final elapsed = Stopwatch()..start();
  while (!predicate()) {
    if (elapsed.elapsed > const Duration(seconds: 5)) {
      throw StateError('Native lifecycle transition timed out');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

Future<int> isolateCall() async {
  final session = createSession();
  try {
    final api = ZigApi(session);
    return await api.add(20, 22);
  } finally {
    await session.close();
  }
}

void portOwner(SendPort parent) {
  check(
    native.dz_initialize(NativeApi.initializeApiDLData),
    'isolate API initialization',
  );
  final port = ReceivePort();
  parent.send(port.sendPort.nativePort);
  port.listen((_) {});
}

Future<void> checkPortLoss(
  int port, {
  Future<void> Function()? losePort,
}) async {
  final baseline = native.dz_live_buffers();
  final runtime = native.dz_runtime_create(port, 8, 1024, 8, 1);
  check(runtime != nullptr, 'create raw runtime');
  final bytes = calloc<Uint8>(8);
  final id = calloc<Uint64>();
  final stats = calloc<native.RuntimeStats>();
  try {
    check(
      native.dz_runtime_submit(runtime, ZigApi.addRoute, 0, bytes, 8, 0, id) ==
          0,
      'submit before port loss',
    );
    if (losePort != null) {
      await until(() {
        native.dz_runtime_stats(runtime, stats);
        return stats.ref.output_messages > 0;
      });
      await losePort();
      // onExit may precede port closure. Re-arm bounded wake-producing probes
      // until the runtime itself observes a failed post.
      await until(() {
        if (native.dz_runtime_stopped(runtime)) return true;
        native.dz_runtime_acknowledge(runtime);
        final status = native.dz_runtime_send_signal(runtime, 0, bytes, 0);
        check(status == 0 || status == 1 || status == 2, 'port-loss probe');
        return native.dz_runtime_stopped(runtime);
      });
    }
    await until(() => native.dz_runtime_ready_to_destroy(runtime));
    check(native.dz_runtime_stopped(runtime), 'closed port stops native work');
  } finally {
    native.dz_runtime_stop(runtime);
    await until(() => native.dz_runtime_ready_to_destroy(runtime));
    native.dz_runtime_destroy(runtime);
    calloc.free(stats);
    calloc.free(id);
    calloc.free(bytes);
  }
  check(
    native.dz_live_buffers() == baseline,
    'port loss releases queued native buffers',
  );
}

Future<void> checkLifecycle() async {
  check(!native.dz_initialize(nullptr), 'reject null API initialization');
  check(native.dz_initialize(NativeApi.initializeApiDLData), 'initialize API');
  check(
    native.dz_initialize(NativeApi.initializeApiDLData),
    'repeat initialization',
  );
  final baseline = native.dz_live_buffers();
  final results = await Future.wait([
    Isolate.run(isolateCall),
    Isolate.run(isolateCall),
  ]);
  check(results.every((result) => result == 42), 'independent isolates');
  check(
    native.dz_live_buffers() == baseline,
    'all isolate owners released buffers',
  );
  final closed = ReceivePort();
  final port = closed.sendPort.nativePort;
  closed.close();
  await checkPortLoss(port);

  final announced = ReceivePort();
  final exited = ReceivePort();
  final errors = ReceivePort();
  final exit = exited.first;
  final child = await Isolate.spawn(
    portOwner,
    announced.sendPort,
    onExit: exited.sendPort,
    onError: errors.sendPort,
    errorsAreFatal: true,
  );
  try {
    final childPort = await Future.any<int>([
      announced.first.then((value) => value as int),
      errors.first.then(
        (error) => throw StateError('Child isolate failed: $error'),
      ),
    ]);
    await checkPortLoss(
      childPort,
      losePort: () async {
        child.kill(priority: Isolate.immediate);
        await exit;
      },
    );
  } finally {
    child.kill(priority: Isolate.immediate);
    announced.close();
    exited.close();
    errors.close();
  }
}

Future<void> checkBridge() async {
  late NativeBridge bridge;
  late Pointer<Void> handle;
  Future<void>? nestedClose;
  var stopped = 0;
  bridge = createBridge(
    maxMessages: 1,
    maxBytes: 64,
    maxRequests: 1,
    stopNative: () async {
      check(
        extra.test_bridge_closed(handle.cast()),
        'bridge closes admission before stopping producer',
      );
      stopped++;
      nestedClose = bridge.close();
    },
  );
  handle = bridge.nativeHandle;
  try {
    final id = extra.test_bridge_submit(handle.cast());
    check(id != 0, 'bridge submit');
    final request = (await bridge.nextRequest())!;
    check(
      request.id == id && utf8.decode(request.bytes) == 'request',
      'bridge request payload',
    );
    // The mailbox is now empty: rejection must come from pending-request
    // accounting, not the independent one-message queue limit.
    check(
      extra.test_bridge_submit(handle.cast()) == 0,
      'bridge pending request bound',
    );
    await request.add(Uint8List.fromList([42]));
    final blocked = request.add(Uint8List.fromList([43]));
    check(
      extra.test_bridge_take(handle.cast(), id, 42) == 2,
      'consume first chunk',
    );
    await blocked;
    check(
      extra.test_bridge_take(handle.cast(), id, 43) == 2,
      'blocked writer wakes after capacity returns',
    );
    await request.finish();
    check(extra.test_bridge_take(handle.cast(), id, 0) == 3, 'terminal reply');

    final cancelledId = extra.test_bridge_submit(handle.cast());
    check(cancelledId != 0, 'terminal consumption returns request credit');
    final cancelled = (await bridge.nextRequest())!;
    await cancelled.add(Uint8List(1));
    final failedWrite = expectFailure(
      cancelled.add(Uint8List(1)),
      matches: (error) => error is StateError,
    );
    check(
      extra.test_bridge_cancel(handle.cast(), cancelledId),
      'native cancellation',
    );
    await failedWrite;
    check(cancelled.isCancelled, 'Dart observes native cancellation');
    check(
      extra.test_bridge_take(handle.cast(), cancelledId, 0) == 0,
      'cancel discards queued replies',
    );

    final dartCancelledId = extra.test_bridge_submit(handle.cast());
    final dartCancelled = (await bridge.nextRequest())!;
    await dartCancelled.cancel();
    check(
      extra.test_bridge_take(handle.cast(), dartCancelledId, 0) == 5,
      'Dart cancellation reaches native',
    );
    final reader = bridge.nextRequest();
    final closing = bridge.close();
    await closing;
    check(await reader == null, 'close releases pending reader');
    check(
      identical(closing, nestedClose) && identical(closing, bridge.close()),
      'reentrant close identity',
    );
    check(stopped == 1, 'producer shutdown exactly once');
  } finally {
    await bridge.close();
  }
}

final _deepValue = (
  choice: <DeepChoice?>[
    const DeepChoice.nested([Mode.cold, null]),
    const DeepChoice.direct(Status.high),
  ],
  array: <List<Mode?>>[
    [Mode.warm],
    [null],
  ],
);

const _expectedDeepBytes = [
  1,
  1,
  0x20,
  0xa1,
  7,
  0,
  1,
  1,
  0xc7,
  0,
  1,
  0xff,
  0xff,
  0xff,
  0xff,
  0xff,
  0x1f,
  1,
  0x25,
  0,
];

Future<void> _collectGarbage(Uri server) async {
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  try {
    final uri = server
        .resolve('getAllocationProfile')
        .replace(
          queryParameters: {
            'isolateId': developer.Service.getIsolateId(Isolate.current)!,
            'gc': 'true',
          },
        );
    final response = await (await client.getUrl(uri)).close();
    final body = jsonDecode(await utf8.decoder.bind(response).join()) as Map;
    if (response.statusCode != 200 || body.containsKey('error')) {
      throw StateError('VM-service GC failed: ${body['error']}');
    }
  } finally {
    client.close(force: true);
  }
}

Future<void> _collectUntil(Uri server, bool Function() ready) async {
  var rounds = 0;
  while (!ready() && rounds < 8) {
    await _collectGarbage(server);
    rounds++;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  check(ready(), 'forced GC did not reach the expected native state');
}

/// Collects until [count] stops changing, flushing pending finalizers.
Future<void> _collectUntilStable(Uri server, int Function() count) async {
  var previous = count();
  for (var round = 0; round < 8; round++) {
    await _collectGarbage(server);
    await Future<void>.delayed(const Duration(milliseconds: 25));
    final current = count();
    if (current == previous) return;
    previous = current;
  }
  throw StateError('native buffer counts did not settle under forced GC');
}

/// Returns only a Dart subview of an owned view. The parent owned view, its
/// originating slice and buffer, and the session all become unreachable here,
/// so the returned subview is the sole surviving reference to the allocation.
Future<Uint8List> _ownedSubviewOnly() async {
  final session = createSession();
  try {
    final buffer = await session
        .callBuffer(
          ZigApi.echoDeepRoute,
          const EchoDeepRequestCodec().encode(_deepValue),
        )
        .result;
    try {
      check(
        buffer.view.toString() == _expectedDeepBytes.toString(),
        'echoDeep reply bytes',
      );
      final slice = buffer.slice(1, 4);
      try {
        final owned = slice.asOwnedView();
        final subview = Uint8List.sublistView(owned, 1);
        subview[0] = 99;
        check(
          owned[1] == 99 && slice.view[1] == 99 && buffer.view[2] == 99,
          'subview aliases the owned allocation',
        );
        return subview;
      } finally {
        slice.dispose();
      }
    } finally {
      buffer.dispose();
      buffer.dispose();
    }
  } finally {
    await session.close();
  }
}

/// A subview that is the only surviving reference keeps its native allocation
/// valid across disposal, session shutdown, and GC; dropping it releases the
/// allocation exactly once.
Future<void> checkOwnedViewLifetime() async {
  final service = await developer.Service.getInfo();
  final server = service.serverUri;
  if (server == null) {
    throw StateError(
      'owned-view lifetime checks require VM-service GC; '
      'run with dart --enable-vm-service=0 run bin/native.dart',
    );
  }
  // Earlier checks may leave unreachable owned views behind; settle first so
  // the baseline counts only allocations that are still referenced.
  await _collectUntilStable(server, native.dz_live_buffers);
  final baselineBuffers = native.dz_live_buffers();
  final baselineBytes = native.dz_live_buffer_bytes();

  var subview = await _ownedSubviewOnly();
  check(
    subview.toString() == [99, 0xa1].toString(),
    'subview remains valid after buffer, slice, and session disposal',
  );
  check(
    native.dz_live_buffers() == baselineBuffers + 1 &&
        native.dz_live_buffer_bytes() > baselineBytes,
    'subview alone retains exactly one native allocation',
  );

  // A GC cycle must not release the allocation while the subview is reachable.
  await _collectUntilStable(server, native.dz_live_buffers);
  check(
    native.dz_live_buffers() == baselineBuffers + 1 &&
        subview.toString() == [99, 0xa1].toString(),
    'GC leaves the subview-only allocation untouched',
  );
  subview[1] = 7;
  check(subview[1] == 7, 'subview storage stays writable after GC');

  // Dropping the last reference releases the allocation exactly once: counts
  // return to baseline and stay there across another GC cycle.
  subview = Uint8List(0);
  await _collectUntil(
    server,
    () => native.dz_live_buffers() == baselineBuffers,
  );
  check(
    native.dz_live_buffer_bytes() == baselineBytes,
    'GC release returns the allocation bytes',
  );
  await _collectUntilStable(server, native.dz_live_buffers);
  check(
    native.dz_live_buffers() == baselineBuffers &&
        native.dz_live_buffer_bytes() == baselineBytes,
    'a second GC does not release the same allocation again',
  );

  // The native allocator and pool stay healthy after the finalizer release.
  final session = createSession();
  try {
    final buffer = await session
        .callBuffer(
          ZigApi.echoDeepRoute,
          const EchoDeepRequestCodec().encode(_deepValue),
        )
        .result;
    try {
      check(
        buffer.view.toString() == _expectedDeepBytes.toString(),
        'native calls still return correct bytes after release',
      );
    } finally {
      buffer.dispose();
    }
  } finally {
    await session.close();
  }
  check(
    native.dz_live_buffers() == baselineBuffers,
    'post-release session leaves no buffers behind',
  );
}

Future<void> run() async {
  await checkLifecycle();
  await checkBridge();
  final senderSession = createSession();
  try {
    final api = ZigApi(senderSession);
    await api.captureSender();
    final event = api.notice.stream.first;
    check(
      extra.test_sender_emit_thread(42),
      'external native producer emitted',
    );
    final pack = await event;
    try {
      check(
        pack.message == 42 && pack.attachment.copy().toString() == '[9, 8, 7]',
        'external thread event delivery',
      );
    } finally {
      pack.dispose();
    }
  } finally {
    await senderSession.close();
  }
  check(
    extra.test_sender_emit(1) == 2,
    'sender detached before native runtime freed',
  );
  extra.test_sender_release();
  await runPortableChecks(checkNativeRetention: true);
  await checkOwnedViewLifetime();
  print('Native subsystem checks passed');
}

Future<void> main() => run().timeout(const Duration(seconds: 30));
