import 'dart:io';

/// Called from Zig through the embedding API. Functions reached from native
/// code need the entry-point pragma.
@pragma('vm:entry-point')
int add(int a, int b) => a + b;

void main() {
  stdout.writeln('main() running inside the Zig host');
}
