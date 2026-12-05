import 'dart:convert';
import 'dart:typed_data';

import 'package:native_requests_example/native_requests_example.dart';

Future<void> main() async {
  final bridge = createBridge();
  try {
    final id = submitExampleRequest(bridge);
    if (id == 0) throw StateError('Native submission failed');
    final request = (await bridge.nextRequest())!;
    final message = utf8.decode(request.bytes);
    if (message != 'GET /hello') {
      throw StateError('Unexpected native request: $message');
    }
    print('Native request $id: $message');
    await request.add(Uint8List.fromList(utf8.encode('Hello from Dart')));
    await request.finish();
    print('Dart sent the reply.');
  } finally {
    await bridge.close();
  }
}
