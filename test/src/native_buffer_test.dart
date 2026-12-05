import 'dart:typed_data';

import 'package:dart_zig/src/native_buffer.dart';
import 'package:dart_zig/src/native_buffer_web.dart' as web;
import 'package:test/test.dart';

void main() {
  test('Web slice view survives both owners and aliases Dart storage', () {
    final original = web.NativeBuffer.fromBytes(Uint8List.fromList([1, 2, 3]));
    final slice = original.slice(1);
    final view = slice.asOwnedView();
    view[0] = 9;
    expect(original.view, [1, 9, 3]);
    slice.dispose();
    original.dispose();
    expect(view, [9, 3]);
    expect(original.asOwnedView, throwsStateError);
  });

  group('NativeBuffer.fromBytes owned view', () {
    test('shares Dart-owned bytes and survives buffer disposal', () {
      final input = Uint8List.fromList([1, 2, 3]);
      final buffer = NativeBuffer.fromBytes(input);
      final view = buffer.asOwnedView();

      input[0] = 9;
      expect(view, [1, 2, 3]);
      view[1] = 8;
      buffer.dispose();

      expect(view, [1, 8, 3]);
    });

    test('rejects creating a view after disposal', () {
      final buffer = NativeBuffer.fromBytes(Uint8List.fromList([1]));
      buffer.dispose();
      expect(buffer.asOwnedView, throwsStateError);
    });
  });
}
