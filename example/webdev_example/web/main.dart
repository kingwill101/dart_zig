import 'package:web/web.dart' as web;
import 'package:webdev_example/src/generated/generated.dart';

Future<void> main() async {
  final output = web.document.querySelector('#result')!;
  try {
    await initializeZig();
    final session = createSession();
    try {
      output.textContent = '${await ZigApi(session).answer()}';
      web.document.body!.setAttribute('data-status', 'ready');
    } finally {
      await session.close();
    }
  } catch (error) {
    output.textContent = '$error';
    web.document.body!.setAttribute('data-status', 'error');
    rethrow;
  }
}
