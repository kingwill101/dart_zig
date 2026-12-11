import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:runtime_features_example/runtime_features_example.dart';

import 'external_probe.dart' as native;

/// Opt-in bounded delivery experiment, not a production transport selector.
/// Explicit GC is confined to cleanup after the timed receiver exits.
Future<void> main(List<String> arguments) async {
  final iterations = _positive(arguments, '--iterations', 8);
  final window = _positive(arguments, '--window', 8);
  final byteCap = _positive(arguments, '--byte-cap', 8 * 1024 * 1024);
  final trials = _positive(arguments, '--trials', 5);
  final timeoutMs = _positive(arguments, '--timeout-ms', 2000);
  if (window > 4096 ||
      iterations > 100000 ||
      byteCap < 64 ||
      byteCap > 512 * 1024 * 1024) {
    throw ArgumentError(
      'Limits: window <= 4096, iterations <= 100000, byte cap <= 512 MiB',
    );
  }
  final sizes = [
    64,
    4096,
    65536,
    1048576,
  ].where((size) => size <= byteCap).toList();
  if (iterations * sizes.last > 64 * 1024 * 1024) {
    throw ArgumentError('Each trial is limited to 64 MiB of logical payloads');
  }
  final service = await developer.Service.getInfo();
  if (service.serverUri == null) {
    throw StateError(
      'Enable untimed GC cleanup with '
      'dart --enable-vm-service=0 run benchmark/external_typed_data.dart',
    );
  }
  final zig = await Process.run('zig', ['version']);
  if (zig.exitCode != 0) throw StateError('Cannot identify Zig: ${zig.stderr}');
  await initializeZig();
  // These must work before any production session initializes the native asset.
  final closedPort = await _closedPortCheck();
  if (closedPort['native_zig'] != zig.stdout.toString().trim()) {
    throw StateError(
      'Native asset was built with Zig ${closedPort['native_zig']}, '
      'but PATH selects ${zig.stdout.toString().trim()}; rebuild the native hook output',
    );
  }
  if (arguments.contains('--investigation')) {
    final investigation = await _runInvestigation(service.serverUri!);
    final report = {
      'environment': {
        'dart': Platform.version,
        'zig': zig.stdout.toString().trim(),
        'os': Platform.operatingSystem,
        'dart_vm_product': const bool.fromEnvironment('dart.vm.product'),
        'native_optimization': investigation['native_optimization'],
      },
      'investigation': investigation,
      'limitations': [
        'Investigation only; the production transport is unchanged.',
        'Latency timestamps are receiver-observed receive times from trial start.',
        'Sustained rows are single measured trials after one warm-up.',
        'Credit-mode results use in-process probes, not the production session.',
      ],
    };
    final json = const JsonEncoder.withIndent('  ').convert(report);
    final path = _option(arguments, '--output');
    if (path != null) {
      await File(path).writeAsString('$json\n');
      stdout.writeln('Wrote investigation report to $path');
    } else {
      stdout.writeln(json);
    }
    return;
  }
  final retention = await _retentionCheck(service.serverUri!);
  final rows = <Map<String, Object?>>[];
  for (final size in sizes) {
    final effectiveWindow = math.min(window, byteCap ~/ size);
    for (final mode in [
      'poll_copy',
      'poll_owned',
      'poll_owned_view',
      'external',
    ]) {
      // Discard a native/library warm-up. Fresh receiver isolates make these
      // repeated end-to-end observations, not a steady-state JIT microbenchmark.
      for (var trial = -1; trial < trials; trial++) {
        final row = await _runTrial({
          'mode': mode,
          'size': size,
          'iterations': iterations,
          'window': effectiveWindow,
          'byte_cap': byteCap,
          'timeout_ms': timeoutMs,
        }, service.serverUri!);
        row['trial'] = trial;
        if (trial >= 0) rows.add(row);
        if (row['cleanup_complete'] != true || row['status'] == 'error') {
          throw StateError('Correctness/cleanup failure: ${jsonEncode(row)}');
        }
      }
    }
  }
  final report = {
    'environment': {
      'dart': Platform.version,
      'zig': zig.stdout.toString().trim(),
      'os': Platform.operatingSystem,
      'dart_vm_product': const bool.fromEnvironment('dart.vm.product'),
      'native_build_driver': 'runtime_features_example ZigBuilder hook',
      'native_optimization':
          (rows.firstWhere(
                (row) => row['mode'] == 'external',
              )['external_after_cleanup']
              as Map)['native_optimization'],
    },
    'configuration': {
      'iterations': iterations,
      'requested_window': window,
      'byte_cap': byteCap,
      'trials': trials,
      'timeout_ms': timeoutMs,
      'timed_gc_requests': 0,
    },
    'results': rows,
    'closed_port_check': closedPort,
    'retention_shutdown_check': retention,
    'limitations': [
      'Defaults measure finite bounded bursts, not sustained throughput.',
      'Iterations beyond the window may expose GC-credit stalls.',
      'Timing includes full-payload checksums and Dart orchestration.',
      'External is push delivery; session modes also submit empty requests.',
      'Payload caps exclude source buffers, queue metadata, VM overhead and Dart copies.',
      'Session byte limits bound queues/cache, not all retained owned-view allocations.',
      'Pressure cases do not have equal resident-memory limits across transports.',
      'Session submissions use waves; external delivery uses sliding credits.',
      'Explicit VM-service GC cleanup occurs outside the measured interval.',
      'No latency percentiles, RSS comparison or production transport change.',
    ],
  };
  final json = const JsonEncoder.withIndent('  ').convert(report);
  final path = _option(arguments, '--output');
  if (path != null) {
    await File(path).writeAsString('$json\n');
    stdout.writeln('Wrote benchmark report to $path');
  } else {
    stdout.writeln(json);
  }
}

Future<Map<String, Object?>> _runTrial(
  Map<String, Object> config,
  Uri service,
) async {
  final messages = ReceivePort();
  final errors = ReceivePort();
  final exits = ReceivePort();
  final ready = Completer<Map<Object?, Object?>?>();
  final result = Completer<Map<String, Object?>>();
  final exited = Completer<void>();
  messages.listen((Object? message) {
    final data = (message as Map).cast<Object?, Object?>();
    if (data['ready'] == true) {
      ready.complete(data);
    } else if (!result.isCompleted) {
      result.complete(data.cast<String, Object?>());
    }
  });
  errors.listen((Object? error) {
    if (!ready.isCompleted) ready.complete(null);
    if (!result.isCompleted) {
      result.complete({'status': 'error', 'error': '$error'});
    }
  });
  exits.listen((_) {
    if (!exited.isCompleted) exited.complete();
  });
  Pointer<Void>? probe;
  final isolate = await Isolate.spawn(
    _receiver,
    [messages.sendPort, config],
    onError: errors.sendPort,
    onExit: exits.sendPort,
    errorsAreFatal: true,
  );
  try {
    if (config['mode'] == 'external') {
      final ports = await ready.future.timeout(const Duration(seconds: 10));
      if (ports == null) {
        throw StateError('External receiver failed to initialize');
      }
      final created = native.createProbe(
        (ports['data'] as SendPort).nativePort,
        config['size'] as int,
        config['iterations'] as int,
        config['window'] as int,
        config['byte_cap'] as int,
      );
      if (created == nullptr) {
        throw StateError('External probe creation failed');
      }
      probe = created;
      await _waitUntil(
        () => native.probeStat(created, 11) != 0,
        const Duration(seconds: 5),
      );
      (ports['control'] as SendPort).send(created.address);
    }
    final row = await result.future.timeout(
      Duration(milliseconds: (config['timeout_ms'] as int) + 15000),
    );
    await exited.future.timeout(const Duration(seconds: 5));
    if (probe != null) native.stopProbe(probe);
    final gcWatch = Stopwatch()..start();
    var rounds = 0;
    bool reclaimed() => probe != null
        ? native.probeStat(probe, 3) == 0
        : native.liveBuffers() == 0;
    while (!reclaimed() && rounds < 8) {
      await _collect(service);
      rounds++;
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    gcWatch.stop();
    row.addAll({
      ...config,
      'cleanup_complete': reclaimed(),
      'cleanup_gc_rounds': rounds,
      'cleanup_us': gcWatch.elapsedMicroseconds,
      'bounded_burst':
          (config['iterations'] as int) <= (config['window'] as int),
      'session_resident_payload_cap_enforced': false,
      'live_session_buffers_after_cleanup': native.liveBuffers(),
      'live_session_bytes_after_cleanup': native.liveBufferBytes(),
      if (probe != null) 'external_after_cleanup': native.probeStats(probe),
    });
    if (probe != null && reclaimed()) {
      final stats = native.probeStats(probe);
      if (stats['posted'] != stats['finalized'] ||
          stats['allocations'] != stats['finalized'] ||
          stats['allocation_failures'] != 0 ||
          stats['post_failures'] != 0 ||
          (stats['peak_live_bytes'] as int) > (config['byte_cap'] as int) ||
          (stats['peak_unacked'] as int) > (config['window'] as int)) {
        row['status'] = 'error';
        row['error'] = 'External ownership or credit invariant failed';
      }
      if (row['complete_trial'] == true &&
          (stats['posted'] != config['iterations'] ||
              stats['acked'] != row['consumed'])) {
        row['status'] = 'error';
        row['error'] = 'Delivery counters do not match completed trial';
      }
    }
    return row;
  } finally {
    if (!exited.isCompleted) {
      if (probe != null) native.stopProbe(probe);
      isolate.kill(priority: Isolate.immediate);
      // Do not release the borrowed native handle until receiver termination.
      await exited.future.timeout(const Duration(seconds: 5));
    }
    if (probe != null) native.destroyProbe(probe);
    messages.close();
    errors.close();
    exits.close();
  }
}

Future<void> _receiver(List<Object> args) async {
  final parent = args[0] as SendPort;
  final config = (args[1] as Map).cast<String, Object>();
  await initializeZig();
  final size = config['size'] as int;
  final count = config['iterations'] as int;
  final window = config['window'] as int;
  final mode = config['mode'] as String;
  final timeout = Duration(milliseconds: config['timeout_ms'] as int);
  final expected = _checksum(
    List<int>.generate(size, (i) => (i * 31 + 17) & 255),
  );
  final recordLatency = config['record_latency'] == true;
  final latencies = <int>[];
  var consumed = 0;
  final watch = Stopwatch();
  void consume(Uint8List bytes) {
    if (bytes.length != size || _checksum(bytes) != expected) {
      throw StateError('Payload checksum mismatch');
    }
    consumed++;
    if (recordLatency) latencies.add(watch.elapsedMicroseconds);
  }

  Map<String, Object?> report(String status, [Object? error]) => {
    'status': status,
    'consumed': consumed,
    'elapsed_us': watch.elapsedMicroseconds,
    'completed_bytes_per_second':
        consumed * size * 1000000 / math.max(1, watch.elapsedMicroseconds),
    'complete_trial': consumed == count && status == 'ok',
    if (recordLatency && latencies.isNotEmpty)
      'latency_us': _percentiles(latencies),
    if (error != null) 'error': '$error',
  };

  if (mode == 'external') {
    final data = ReceivePort();
    final control = ReceivePort();
    parent.send({
      'ready': true,
      'data': data.sendPort,
      'control': control.sendPort,
    });
    final address = await control.first as int;
    control.close();
    final probe = Pointer<Void>.fromAddress(address);
    final done = Completer<Map<String, Object?>>();
    data.listen((Object? message) {
      if (done.isCompleted) return;
      try {
        consume(message as Uint8List);
        native.acknowledgeProbe(probe);
        if (consumed == count) {
          watch.stop();
          done.complete(report('ok'));
        }
      } catch (error) {
        watch.stop();
        done.complete(report('error', error));
      }
    });
    watch.start();
    if (native.startProbe(probe) != 0) {
      throw StateError('Cannot start producer');
    }
    final row = await done.future.timeout(
      timeout,
      onTimeout: () {
        watch.stop();
        return report('timed_out');
      },
    );
    native.stopProbe(probe);
    data.close();
    row['external_before_cleanup'] = native.probeStats(probe);
    Isolate.exit(parent, row);
  }

  final session = createSession(
    options: SessionOptions(
      workers: 1,
      maxPending: window,
      queueCapacity: window,
      maxBytes: config['byte_cap'] as int,
      maxPendingBytes: config['byte_cap'] as int,
    ),
  );
  var row = <String, Object?>{};
  try {
    await session.call(250, (BinaryWriter()..u32(size)).finish()).result;
    watch.start();
    Future<void> operation() async {
      if (mode == 'poll_copy') {
        consume(await session.call(251, Uint8List(0)).result);
      } else {
        final buffer = await session.callBuffer(251, Uint8List(0)).result;
        try {
          consume(
            mode == 'poll_owned_view' ? buffer.asOwnedView() : buffer.view,
          );
        } finally {
          buffer.dispose();
        }
      }
    }

    Future<void> run() async {
      for (var base = 0; base < count; base += window) {
        await Future.wait(
          List.generate(math.min(window, count - base), (_) => operation()),
        );
      }
    }

    await run().timeout(timeout);
    watch.stop();
    row = report('ok');
  } on TimeoutException catch (error) {
    watch.stop();
    row = report('timed_out', error);
  } on NativeException catch (error) {
    watch.stop();
    row = report(
      error.message.contains('Full') || error.code == 'busy'
          ? 'backpressure'
          : 'error',
      error,
    );
  } catch (error) {
    watch.stop();
    row = report('error', error);
  } finally {
    await session.close();
  }
  row['live_buffers_before_cleanup'] = native.liveBuffers();
  row['live_bytes_before_cleanup'] = native.liveBufferBytes();
  Isolate.exit(parent, row);
}

Future<Map<String, Object?>> _closedPortCheck() async {
  final port = ReceivePort();
  final id = port.sendPort.nativePort;
  port.close();
  final probe = native.createProbe(id, 64, 1, 1, 64);
  if (probe == nullptr) throw StateError('Closed-port probe creation failed');
  try {
    await _waitUntil(
      () => native.probeStat(probe, 11) != 0,
      const Duration(seconds: 5),
    );
    if (native.startProbe(probe) != 0) throw StateError('Probe start failed');
    await _waitUntil(
      () => native.probeStat(probe, 9) != 0,
      const Duration(seconds: 5),
    );
    native.stopProbe(probe);
    final stats = native.probeStats(probe);
    if (stats['post_failures'] != 1 ||
        stats['allocations'] != 1 ||
        stats['finalized'] != 0 ||
        stats['allocation_failures'] != 0 ||
        stats['posted'] != 0 ||
        stats['live_allocations'] != 0 ||
        stats['live_bytes'] != 0) {
      throw StateError(
        'Failed-post ownership did not return to producer: $stats',
      );
    }
    return stats;
  } finally {
    native.destroyProbe(probe);
  }
}

Future<Map<String, Object?>> _retentionCheck(Uri service) async {
  if (native.liveProbeStates() != 0) {
    throw StateError('Previous probe leaked state');
  }
  // Keep the typed data in a separate async frame. Its result contains counters,
  // never the buffer, so the subsequent GC phase cannot accidentally retain it.
  final report = await _holdDataAcrossShutdown();
  var rounds = 0;
  while (native.liveProbeStates() != 0 && rounds < 8) {
    await _collect(service);
    await Future<void>.delayed(const Duration(milliseconds: 25));
    rounds++;
  }
  if (native.liveProbeStates() != 0) {
    throw StateError('Finalizers did not release the detached probe state');
  }
  return {
    ...report,
    'cleanup_gc_rounds': rounds,
    'live_states_after_cleanup': 0,
  };
}

Future<Map<String, Object?>> _holdDataAcrossShutdown() async {
  final port = ReceivePort();
  final iterator = StreamIterator<Object?>(port);
  // Byte cap is deliberately stricter than the message window.
  final probe = native.createProbe(port.sendPort.nativePort, 64, 64, 4, 64);
  if (probe == nullptr) {
    port.close();
    throw StateError('Retention probe creation failed');
  }
  var destroyed = false;
  try {
    await _waitUntil(
      () => native.probeStat(probe, 11) != 0,
      const Duration(seconds: 5),
    );
    if (native.startProbe(probe) != 0) {
      throw StateError('Retention probe start failed');
    }
    if (!await iterator.moveNext().timeout(const Duration(seconds: 5))) {
      throw StateError('Retention probe closed before delivery');
    }
    final retained = iterator.current as Uint8List;
    native.acknowledgeProbe(probe);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    native.stopProbe(probe);
    final stats = native.probeStats(probe);
    if ((stats['peak_live_bytes'] as int) > 64 ||
        (stats['peak_unacked'] as int) > 4 ||
        (stats['posted'] as int) > 5 ||
        stats['allocation_failures'] != 0) {
      throw StateError('Paused-consumer limits failed: $stats');
    }
    native.destroyProbe(probe);
    destroyed = true;
    final expected = _checksum(
      List<int>.generate(64, (i) => (i * 31 + 17) & 255),
    );
    if (retained.length != 64 || _checksum(retained) != expected) {
      throw StateError(
        'Retained data invalid after producer/state-owner shutdown',
      );
    }
    return {...stats, 'retained_data_valid_after_destroy': true};
  } finally {
    if (!destroyed) native.destroyProbe(probe);
    port.close();
    await iterator.cancel();
  }
}

Future<void> _collect(Uri server) async {
  final client = HttpClient();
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
      throw StateError('Untimed VM-service GC failed: ${body['error']}');
    }
  } finally {
    client.close(force: true);
  }
}

/// Item-6 investigation: sustained load, latency percentiles, allocation
/// failure injection, the pre-return finalizer race, and ack-credit versus
/// finalizer-credit admission. Investigation only; no transport change.
Future<Map<String, Object?>> _runInvestigation(Uri service) async {
  final allocationFailure = await _allocFailureCheck(service);
  final finalizerRace = await _finalizerRaceCheck(service);
  final creditModes = await _creditModeCheck(service);

  Future<Map<String, Object?>> measuredTrial(Map<String, Object> config) async {
    Map<String, Object?>? kept;
    for (var trial = -1; trial < 1; trial++) {
      final row = await _runTrial(config, service);
      if (row['cleanup_complete'] != true || row['status'] == 'error') {
        throw StateError('Investigation trial failed: ${jsonEncode(row)}');
      }
      kept = row;
    }
    return kept!;
  }

  final sustained = <Map<String, Object?>>[];
  for (final mode in ['external', 'poll_owned_view']) {
    for (final iterations in [80, 800]) {
      final row = await measuredTrial({
        'mode': mode,
        'size': 64,
        'iterations': iterations,
        'window': 8,
        'byte_cap': 8 * 1024 * 1024,
        'timeout_ms': 10000,
      });
      sustained.add({
        'mode': mode,
        'iterations': iterations,
        'window_multiple': iterations ~/ 8,
        'complete_trial': row['complete_trial'],
        'elapsed_us': row['elapsed_us'],
        'completed_bytes_per_second': row['completed_bytes_per_second'],
        if (row['external_after_cleanup'] case final Map stats)
          'credit_waits': stats['credit_waits'],
      });
    }
  }

  final latency = <Map<String, Object?>>[];
  for (final mode in ['external', 'poll_owned_view']) {
    final row = await measuredTrial({
      'mode': mode,
      'size': 64,
      'iterations': 200,
      'window': 8,
      'byte_cap': 8 * 1024 * 1024,
      'timeout_ms': 10000,
      'record_latency': true,
    });
    latency.add({
      'mode': mode,
      'iterations': 200,
      'elapsed_us': row['elapsed_us'],
      'latency_us': row['latency_us'],
    });
  }

  return {
    'native_optimization': allocationFailure['native_optimization'],
    'native_zig': allocationFailure['native_zig'],
    'sustained': sustained,
    'latency': latency,
    'allocation_failure': allocationFailure,
    'finalizer_race': finalizerRace,
    'credit_modes': creditModes,
    'recommendation':
        'Retain the production transport; revisit only with a matched '
        'one-way producer and sustained/latency evidence at equal bounds.',
  };
}

Future<void> _drainProbe(Uri service, Pointer<Void> probe) async {
  var rounds = 0;
  while (native.probeStat(probe, 3) != 0 && rounds < 8) {
    await _collect(service);
    rounds++;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

Future<Map<String, Object?>> _allocFailureCheck(Uri service) async {
  final port = ReceivePort();
  var received = 0;
  Pointer<Void>? probe;
  port.listen((Object? message) {
    received++;
    final current = probe;
    if (current != null) native.acknowledgeProbe(current);
  });
  try {
    final created = native.createProbe(
      port.sendPort.nativePort,
      64,
      32,
      4,
      8 * 1024 * 1024,
    );
    if (created.address == 0) throw StateError('Probe creation failed');
    probe = created;
    await _waitUntil(
      () => native.probeStat(created, 11) != 0,
      const Duration(seconds: 5),
    );
    native.failAfterProbe(created, 3);
    if (native.startProbe(created) != 0) {
      throw StateError('Cannot start producer');
    }
    await _waitUntil(
      () => native.probeStat(created, 9) != 0,
      const Duration(seconds: 5),
    );
    final before = native.probeStats(created);
    native.stopProbe(created);
    port.close();
    await _drainProbe(service, created);
    final after = native.probeStats(created);
    final result = {
      'requested_fail_after': 3,
      'posted': before['posted'],
      'allocations': before['allocations'],
      'allocation_failures': before['allocation_failures'],
      'acked': before['acked'],
      'received': received,
      'finalized_after_cleanup': after['finalized'],
      'live_allocations_after_cleanup': after['live_allocations'],
      'live_bytes_after_cleanup': after['live_bytes'],
      'cleanup_complete': after['live_allocations'] == 0,
      'native_zig': after['native_zig'],
      'native_optimization': after['native_optimization'],
    };
    if (result['allocations'] != 3 ||
        result['allocation_failures'] != 1 ||
        result['posted'] != 3 ||
        result['cleanup_complete'] != true) {
      throw StateError('Allocation-failure invariant failed: $result');
    }
    return result;
  } finally {
    if (probe != null) native.destroyProbe(probe);
    port.close();
  }
}

Future<Map<String, Object?>> _finalizerRaceCheck(Uri service) async {
  final port = ReceivePort();
  var received = 0;
  var checksumsOk = true;
  var gcForced = false;
  Pointer<Void>? probe;
  final expected = _checksum(
    List<int>.generate(64, (i) => (i * 31 + 17) & 255),
  );
  port.listen((Object? message) async {
    try {
      final bytes = message as Uint8List;
      if (bytes.length != 64 || _checksum(bytes) != expected) {
        checksumsOk = false;
      }
      received++;
      final current = probe;
      if (current != null) native.acknowledgeProbe(current);
      if (received == 32 && !gcForced) {
        gcForced = true;
        await _collect(service);
        await _collect(service);
      }
    } catch (error) {
      checksumsOk = false;
      stderr.writeln('Finalizer-race listener error: $error');
    }
  });
  try {
    final created = native.createProbe(
      port.sendPort.nativePort,
      64,
      64,
      64,
      8 * 1024 * 1024,
    );
    if (created.address == 0) throw StateError('Probe creation failed');
    probe = created;
    await _waitUntil(
      () => native.probeStat(created, 11) != 0,
      const Duration(seconds: 5),
    );
    if (native.startProbe(created) != 0) {
      throw StateError('Cannot start producer');
    }
    await _waitUntil(() => received == 64, const Duration(seconds: 10));
    final before = native.probeStats(created);
    native.stopProbe(created);
    port.close();
    await _drainProbe(service, created);
    final after = native.probeStats(created);
    final result = {
      'posted': before['posted'],
      'acked': before['acked'],
      'received': received,
      'checksums_ok': checksumsOk,
      'gc_forced_midway': gcForced,
      'live_allocations_after_cleanup': after['live_allocations'],
      'cleanup_complete': after['live_allocations'] == 0,
    };
    if (result['posted'] != 64 ||
        result['checksums_ok'] != true ||
        result['cleanup_complete'] != true) {
      throw StateError('Finalizer-race invariant failed: $result');
    }
    return result;
  } finally {
    if (probe != null) native.destroyProbe(probe);
    port.close();
  }
}

Future<Map<String, Object?>> _creditModeCheck(Uri service) async {
  Future<Map<String, Object?>> runMode(int creditMode) async {
    final port = ReceivePort();
    final retained = <Uint8List>[];
    Pointer<Void>? probe;
    port.listen((Object? message) {
      retained.add(message as Uint8List);
      final current = probe;
      if (current != null) native.acknowledgeProbe(current);
    });
    try {
      final created = native.createProbe(
        port.sendPort.nativePort,
        64,
        48,
        8,
        8 * 1024 * 1024,
      );
      if (created.address == 0) throw StateError('Probe creation failed');
      probe = created;
      await _waitUntil(
        () => native.probeStat(created, 11) != 0,
        const Duration(seconds: 5),
      );
      if (native.creditModeProbe(created, creditMode) != 0) {
        throw StateError('Invalid credit mode');
      }
      final watch = Stopwatch()..start();
      if (native.startProbe(created) != 0) {
        throw StateError('Cannot start producer');
      }
      var completed = true;
      try {
        await _waitUntil(
          () => retained.length == 48,
          const Duration(milliseconds: 1500),
        );
      } on TimeoutException {
        completed = false;
      }
      watch.stop();
      final receivedCount = retained.length;
      final during = native.probeStats(created);
      native.stopProbe(created);
      retained.clear();
      port.close();
      await _drainProbe(service, created);
      final after = native.probeStats(created);
      return {
        'completed_within_timeout': completed,
        'received': receivedCount,
        'elapsed_us': watch.elapsedMicroseconds,
        'peak_live_bytes': during['peak_live_bytes'],
        'peak_unacked': during['peak_unacked'],
        'credit_waits': during['credit_waits'],
        'live_after_cleanup': after['live_allocations'],
      };
    } finally {
      if (probe != null) native.destroyProbe(probe);
      port.close();
    }
  }

  final finalizerCredit = await runMode(0);
  final ackCredit = await runMode(1);
  if (finalizerCredit['completed_within_timeout'] != false ||
      ackCredit['completed_within_timeout'] != true ||
      (ackCredit['peak_live_bytes'] as int) <= 8 * 64) {
    throw StateError(
      'Credit-mode invariant failed: '
      'finalizer=$finalizerCredit ack=$ackCredit',
    );
  }
  return {'finalizer_credit': finalizerCredit, 'ack_credit': ackCredit};
}

Future<void> _waitUntil(bool Function() ready, Duration timeout) async {
  final watch = Stopwatch()..start();
  while (!ready()) {
    if (watch.elapsed > timeout) {
      throw TimeoutException('Probe did not become ready');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

int _positive(List<String> args, String flag, int fallback) {
  final value = int.tryParse(_option(args, flag) ?? '$fallback');
  if (value == null || value <= 0) throw ArgumentError.value(value, flag);
  return value;
}

String? _option(List<String> args, String flag) {
  final index = args.indexOf(flag);
  if (index < 0) return null;
  if (index + 1 == args.length) throw ArgumentError('Missing value for $flag');
  return args[index + 1];
}

Map<String, int> _percentiles(List<int> values) {
  final sorted = [...values]..sort();
  int at(double p) =>
      sorted[math.min(sorted.length, math.max(1, (p * sorted.length).ceil())) -
          1];
  return {
    'p50': at(0.5),
    'p95': at(0.95),
    'p99': at(0.99),
    'max': sorted.last,
    'samples': sorted.length,
  };
}

int _checksum(List<int> bytes) {
  var result = 0;
  for (final byte in bytes) {
    result = (result * 31 + byte) & 0x7fffffff;
  }
  return result;
}
