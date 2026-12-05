import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:runtime_features_example/src/ffi.g.dart' as native;

void require(bool condition, String message) {
  if (!condition) throw StateError(message);
}

Future<void> waitUntil(bool Function() predicate) async {
  final elapsed = Stopwatch()..start();
  while (!predicate()) {
    if (elapsed.elapsed > const Duration(seconds: 5)) {
      throw StateError('Native lifecycle check timed out');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

void portOwner(SendPort parent) {
  final initialized = native.dz_initialize(NativeApi.initializeApiDLData);
  final port = ReceivePort();
  parent.send((initialized, port.sendPort.nativePort));
  port.listen((_) {});
}

Future<void> checkPortLoss(
  int port, {
  Future<void> Function()? losePort,
}) async {
  final before = native.dz_live_buffers();
  final runtime = native.dz_runtime_create(port, 8, 1024, 8, 1);
  require(runtime != nullptr, 'Runtime allocation failed');
  final bytes = calloc<Uint8>(16);
  final id = calloc<Uint64>();
  final stats = calloc<native.RuntimeStats>();
  try {
    // Route 1 is this application's sum handler: two zero i64 inputs.
    require(
      native.dz_runtime_submit(runtime, 1, 0, bytes, 16, 0, id) == 0,
      'Call admission failed',
    );
    if (losePort != null) {
      await waitUntil(() {
        native.dz_runtime_stats(runtime, stats);
        return stats.ref.output_messages > 0;
      });
      // Leave output owned by the native runtime while its receiving isolate dies.
      await losePort();
      // onExit can arrive before the VM closes its ports. Re-arm notifications
      // and keep producing capacity wakes until a post actually observes closure.
      // One-way probes consume no task slots. Their UnknownSignal diagnostics
      // are best-effort and drop when full, so they cannot fill a terminal-result
      // reserve and stop the runtime for an unrelated reason.
      await waitUntil(() {
        if (native.dz_runtime_stopped(runtime)) return true;
        native.dz_runtime_acknowledge(runtime);
        final status = native.dz_runtime_send_signal(runtime, 0, bytes, 0);
        require(
          status == 0 || status == 1 || status == 2,
          'Unexpected port-loss probe status: $status',
        );
        return native.dz_runtime_stopped(runtime);
      });
    }
    await waitUntil(() => native.dz_runtime_ready_to_destroy(runtime));
    require(
      native.dz_runtime_stopped(runtime),
      'Lost port did not stop runtime',
    );
  } finally {
    native.dz_runtime_stop(runtime);
    await waitUntil(() => native.dz_runtime_ready_to_destroy(runtime));
    native.dz_runtime_destroy(runtime);
    calloc.free(stats);
    calloc.free(id);
    calloc.free(bytes);
  }
  require(
    native.dz_live_buffers() == before,
    'Lost port leaked native buffers',
  );
}

Future<void> main() async {
  require(!native.dz_initialize(nullptr), 'Null API data should be rejected');
  require(
    native.dz_initialize(NativeApi.initializeApiDLData),
    'Dart dynamic API initialization failed',
  );
  require(
    native.dz_initialize(NativeApi.initializeApiDLData),
    'Repeated initialization failed',
  );

  final closedPort = ReceivePort();
  final portId = closedPort.sendPort.nativePort;
  closedPort.close();
  await checkPortLoss(portId);

  final announced = ReceivePort();
  final exited = ReceivePort();
  final errors = ReceivePort();
  final childError = Completer<void>();
  errors.listen((error) {
    if (!childError.isCompleted) {
      childError.completeError(StateError('Port owner failed: $error'));
    }
  });
  // Install an error observer before the child can fail.
  unawaited(childError.future.then<void>((_) {}, onError: (Object _) {}));
  final child = await Isolate.spawn(
    portOwner,
    announced.sendPort,
    onExit: exited.sendPort,
    onError: errors.sendPort,
    errorsAreFatal: true,
  );
  try {
    final message = await Future.any<Object?>([
      announced.first,
      childError.future,
    ]).timeout(const Duration(seconds: 5));
    final (initialized, childPort) = message as (bool, int);
    require(initialized, 'Second isolate initialization failed');
    await checkPortLoss(
      childPort,
      losePort: () async {
        final exit = exited.first;
        child.kill(priority: Isolate.immediate);
        await exit.timeout(const Duration(seconds: 5));
      },
    );
  } finally {
    child.kill(priority: Isolate.immediate);
    announced.close();
    exited.close();
    errors.close();
  }
  print(
    'Dart API initialization, closed ports, and isolate-exit cleanup passed.',
  );
}
