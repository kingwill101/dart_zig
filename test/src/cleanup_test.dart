import 'dart:async';

import 'package:dart_zig/dart_zig.dart';
import 'package:test/test.dart';

void main() {
  test(
    'parent cancellation propagates once and listeners can detach',
    () async {
      final parent = CancellationScope();
      final child = CancellationScope(parent: parent);
      var notifications = 0;
      child.listen((reason) {
        expect(reason, 'shutdown');
        notifications++;
      });
      final detach = child.listen((_) => fail('Detached listener invoked'));
      detach();
      parent.cancel('shutdown');
      parent.cancel('ignored');
      expect(await child.cancelled, 'shutdown');
      expect(notifications, 1);
      expect(child.check, throwsA(isA<CancelledException>()));
      expect(CancellationScope(parent: parent).reason, 'shutdown');
    },
  );

  test('cleanup is LIFO, idempotent, and continues after failures', () async {
    final scope = CleanupScope();
    final order = <int>[];
    scope.defer(() => order.add(1));
    final detach = scope.defer(() => order.add(2));
    scope.defer(() {
      order.add(3);
      throw StateError('cleanup failure');
    });
    detach();
    final closing = scope.close();
    expect(scope.close(), same(closing));
    await expectLater(
      closing,
      throwsA(
        isA<CleanupException>().having((e) => e.failures.length, 'failures', 1),
      ),
    );
    expect(order, [3, 1]);
    expect(scope.cancellation.isCancelled, isTrue);
    expect(() => scope.defer(() {}), throwsStateError);
  });

  test(
    'restart waits for disposal and serializes concurrent replacements',
    () async {
      final disposingFirst = Completer<void>();
      final releaseFirst = Completer<void>();
      var created = 0;
      final disposed = <int>[];
      final owner = RestartableResource<int>(() async => ++created, (
        value,
      ) async {
        if (value == 1) {
          disposingFirst.complete();
          await releaseFirst.future;
        }
        disposed.add(value);
      });
      addTearDown(() async {
        if (!releaseFirst.isCompleted) releaseFirst.complete();
        await owner.close();
      });
      expect(await owner.restart(), 1);
      final second = owner.restart();
      final third = owner.restart();
      await disposingFirst.future;
      expect(created, 1);
      releaseFirst.complete();
      expect(await second, 2);
      expect(await third, 3);
      expect(disposed, [1, 2]);
      expect(owner.generation, 3);
      final closing = owner.close();
      expect(owner.close(), same(closing));
      await closing;
      expect(disposed, [1, 2, 3]);
      expect(owner.current, isNull);
      await expectLater(owner.restart(), throwsStateError);
    },
  );
}
