import 'package:runtime_fixture/checks.dart';

Future<void> main() async {
  await runPortableChecks();
  print('Wasm subsystem checks passed');
}
