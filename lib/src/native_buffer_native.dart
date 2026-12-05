import 'dart:ffi';
import 'dart:typed_data';

import 'runtime_bindings.dart';

/// An owned reference to native bytes, independent of the session lifetime.
///
/// Dispose explicitly. A native finalizer is a fallback for unreachable buffers.
/// Views must not be accessed after disposal; use [copy] for independent Dart data.
final class NativeBuffer implements Finalizable {
  /// Adopts one existing native reference from the runtime transport.
  ///
  /// The owner, data pointer, length, and [bindings] must come from the same
  /// native asset and allocation. This constructor does not retain another
  /// reference. Prefer obtaining buffers through a session call.
  NativeBuffer.fromOwned(
    this._owner,
    this._data,
    this.length, {
    required RuntimeBindings bindings,
  }) : bindings = bindings {
    bindings.bufferFinalizer.attach(
      this,
      _owner,
      detach: this,
      externalSize: bindings.dz_buffer_capacity(_owner),
    );
  }

  /// Creates a Dart-owned copy without a native asset.
  NativeBuffer.fromBytes(Uint8List bytes)
    : bindings = null,
      _owner = nullptr,
      _data = nullptr,
      length = bytes.length,
      _managed = Uint8List.fromList(bytes);
  NativeBuffer._managed(Uint8List bytes)
    : bindings = null,
      _owner = nullptr,
      _data = nullptr,
      length = bytes.length,
      _managed = bytes;
  Uint8List? _managed;

  /// Native asset responsible for releasing this allocation, if any.
  final RuntimeBindings? bindings;
  final Pointer<Void> _owner;
  final Pointer<Uint8> _data;

  /// Number of readable payload bytes, excluding spare allocation capacity.
  final int length;
  bool _disposed = false;

  /// Borrowed view; valid only while this buffer remains undisposed and reachable.
  Uint8List get view {
    if (_disposed) throw StateError('Native buffer is disposed');
    return _managed ?? _data.asTypedList(length);
  }

  /// Returns a view with an independent native reference.
  ///
  /// It aliases writable memory and keeps the entire allocation alive after
  /// this buffer or its session is disposed. The reference is released when
  /// the view is garbage-collected, at a nondeterministic time. Use [copy] for
  /// independent Dart-owned bytes, or [retain] for an explicitly disposable lease.
  Uint8List asOwnedView() {
    if (_disposed) throw StateError('Native buffer is disposed');
    final managed = _managed;
    if (managed != null) return managed;
    final owner = _owner;
    bindings!.dz_buffer_retain(owner);
    try {
      return _data.asTypedList(
        length,
        finalizer: bindings!.bufferFinalizerFunction,
        token: owner,
      );
    } catch (_) {
      bindings!.dz_buffer_release(owner);
      rethrow;
    }
  }

  /// Retains an independent lease; disposing either lease leaves the other valid.
  NativeBuffer retain() {
    if (_disposed) throw StateError('Native buffer is disposed');
    if (_managed != null) return NativeBuffer._managed(_managed!);
    bindings!.dz_buffer_retain(_owner);
    return NativeBuffer.fromOwned(_owner, _data, length, bindings: bindings!);
  }

  /// Retains a subrange without copying. It keeps the entire allocation alive.
  NativeBuffer slice(int start, [int? end]) {
    final stop = end ?? length;
    RangeError.checkValidRange(start, stop, length);
    if (_disposed) throw StateError('Native buffer is disposed');
    if (_managed != null) {
      return NativeBuffer._managed(
        Uint8List.sublistView(_managed!, start, stop),
      );
    }
    bindings!.dz_buffer_retain(_owner);
    return NativeBuffer.fromOwned(
      _owner,
      _data + start,
      stop - start,
      bindings: bindings!,
    );
  }

  /// Copies the payload into independent Dart memory.
  ///
  /// Throws [StateError] after disposal.
  Uint8List copy() => Uint8List.fromList(view);

  /// Whether this owned reference has been released.
  bool get isDisposed => _disposed;

  /// Releases ownership and invalidates all borrowed views.
  ///
  /// Repeated calls have no effect.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_managed != null) {
      _managed = null;
      return;
    }
    bindings!.bufferFinalizer.detach(this);
    bindings!.dz_buffer_release(_owner);
  }
}
