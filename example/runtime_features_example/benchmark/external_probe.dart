import 'dart:ffi';

import 'package:ffi/ffi.dart';

const _asset = 'package:runtime_features_example/runtime_features_example.dart';

@Native<Pointer<Void> Function(Int64, IntPtr, Uint32, Uint32, IntPtr)>(
  symbol: 'dz_bench_create',
  assetId: _asset,
)
external Pointer<Void> _createProbe(
  int port,
  int size,
  int count,
  int window,
  int byteCap,
);

@Native<Bool Function(Pointer<Void>)>(symbol: 'dz_initialize', assetId: _asset)
external bool _initialize(Pointer<Void> data);

Pointer<Void> createProbe(
  int port,
  int size,
  int count,
  int window,
  int byteCap,
) {
  if (!_initialize(NativeApi.initializeApiDLData)) {
    throw StateError('The benchmark asset could not initialize Dart API DL');
  }
  return _createProbe(port, size, count, window, byteCap);
}

@Native<Uint8 Function(Pointer<Void>)>(
  symbol: 'dz_bench_start',
  assetId: _asset,
)
external int startProbe(Pointer<Void> probe);

@Native<Void Function(Pointer<Void>)>(symbol: 'dz_bench_ack', assetId: _asset)
external void acknowledgeProbe(Pointer<Void> probe);

@Native<Void Function(Pointer<Void>, Uint64)>(
  symbol: 'dz_bench_fail_after',
  assetId: _asset,
)
external void failAfterProbe(Pointer<Void> probe, int limit);

@Native<Uint8 Function(Pointer<Void>, Uint32)>(
  symbol: 'dz_bench_credit_mode',
  assetId: _asset,
)
external int creditModeProbe(Pointer<Void> probe, int mode);

@Native<Void Function(Pointer<Void>)>(symbol: 'dz_bench_stop', assetId: _asset)
external void stopProbe(Pointer<Void> probe);

@Native<Void Function(Pointer<Void>)>(
  symbol: 'dz_bench_destroy',
  assetId: _asset,
)
external void destroyProbe(Pointer<Void> probe);

@Native<Uint64 Function(Pointer<Void>, Uint32)>(
  symbol: 'dz_bench_stat',
  assetId: _asset,
)
external int probeStat(Pointer<Void> probe, int index);

@Native<IntPtr Function()>(symbol: 'dz_live_buffers', assetId: _asset)
external int liveBuffers();

@Native<IntPtr Function()>(symbol: 'dz_live_buffer_bytes', assetId: _asset)
external int liveBufferBytes();

@Native<IntPtr Function()>(symbol: 'dz_bench_live_states', assetId: _asset)
external int liveProbeStates();

@Native<Uint8 Function(Pointer<Void>, Pointer<Uint64>, IntPtr)>(
  symbol: 'dz_bench_snapshot',
  assetId: _asset,
)
external int _snapshot(Pointer<Void> probe, Pointer<Uint64> output, int length);

Map<String, Object?> probeStats(Pointer<Void> probe) {
  final values = calloc<Uint64>(19);
  try {
    if (_snapshot(probe, values, 19) != 0) {
      throw StateError('Invalid snapshot ABI');
    }
    return {
      'posted': values[0],
      'acked': values[1],
      'finalized': values[2],
      'live_allocations': values[3],
      'live_bytes': values[4],
      'peak_live_bytes': values[5],
      'peak_unacked': values[6],
      'post_failures': values[7],
      'credit_waits': values[8],
      'producer_done': values[9] != 0,
      'allocations': values[10],
      'allocation_failures': values[12],
      'fail_after': values[17] < 0 ? null : values[17],
      'credit_mode': values[18],
      'native_zig': '${values[14]}.${values[15]}.${values[16]}',
      'native_optimization': const [
        'Debug',
        'ReleaseSafe',
        'ReleaseFast',
        'ReleaseSmall',
      ][values[13]],
    };
  } finally {
    calloc.free(values);
  }
}
