import 'package:minimal_example/minimal_example.dart';

void main() {
  final result = add(20, 22);
  if (result != 42) throw StateError('Direct Zig call returned $result');
  print('20 + 22 = $result');
}
