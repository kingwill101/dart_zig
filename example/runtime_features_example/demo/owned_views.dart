/// Views own independent native references, released by GC rather than dispose.
library;

import 'dart:typed_data';

import 'package:runtime_features_example/runtime_features_example.dart';

void require(bool condition, String message) {
  if (!condition) throw StateError(message);
}

Future<void> main() async {
  await initializeZig();
  final session = createSession();
  late Uint8List owned;
  late Uint8List empty;
  try {
    final buffer = await session
        .callBuffer(8, Uint8List.fromList([10, 20, 30, 40]))
        .result;
    try {
      final slice = buffer.slice(1, 3);
      try {
        owned = slice.asOwnedView();
        owned[0] = 99;
        require(buffer.view[1] == 99, 'Owned view must alias the allocation');
      } finally {
        slice.dispose();
      }
    } finally {
      buffer.dispose();
    }
    final zero = await session.callBuffer(8, Uint8List(0)).result;
    try {
      empty = zero.asOwnedView();
    } finally {
      zero.dispose();
    }
  } finally {
    await session.close();
  }
  require(
    owned.length == 2 && owned[0] == 99 && owned[1] == 30,
    'Slice view must survive original buffer and session disposal',
  );
  require(empty.isEmpty, 'Empty owned view must survive disposal');
  final subview = Uint8List.sublistView(owned, 1);
  require(subview.single == 30, 'Dart subview must remain usable');
  print('Owned views remain valid after buffer, slice, and session disposal.');
  // Do not assert liveBuffers == 0 here. These views intentionally retain their
  // allocations until GC; finalizer timing is not a deterministic API contract.
}
