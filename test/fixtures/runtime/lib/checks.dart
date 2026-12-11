import 'dart:async';
import 'dart:typed_data';

import 'runtime_fixture.dart';

void check(bool condition, String message) {
  if (!condition) throw StateError(message);
}

Future<void> expectFailure(
  Future<Object?> future, {
  bool Function(Object)? matches,
}) async {
  try {
    await future;
  } catch (error) {
    if (matches != null && !matches(error)) rethrow;
    return;
  }
  throw StateError('Expected operation to fail');
}

Future<void> runPortableChecks({bool checkNativeRetention = false}) async {
  await initializeZig();
  await runObjectChecks();
  final diagnostics = <String>[];
  final session = createSession(
    onDiagnostic: (event) => diagnostics.add(event.kind),
    // A leaked stream/callback task would leave only one backend slot and
    // deadlock the subsequent callback's reentrant call.
    options: const SessionOptions(maxPending: 2),
  );
  final baselineBuffers = session.liveBuffers;
  final api = ZigApi(session);
  Uint8List? ownedView;
  final releaseCallback = Completer<void>();
  try {
    final deep = (
      choice: <DeepChoice?>[
        const DeepChoice.nested([Mode.cold, null]),
        const DeepChoice.direct(Status.high),
      ],
      array: <List<Mode?>>[
        [Mode.warm],
        [null],
      ],
    );
    final expectedDeepBytes = [
      1,
      1,
      0x20,
      0xa1,
      7,
      0,
      1,
      1,
      0xc7,
      0,
      1,
      0xff,
      0xff,
      0xff,
      0xff,
      0xff,
      0x1f,
      1,
      0x25,
      0,
    ];
    check(
      const EchoDeepRequestCodec().encode(deep).toString() ==
          expectedDeepBytes.toString(),
      'nested nominal wire vector',
    );
    final deepReply = await api.echoDeep(deep);
    check(
      const EchoDeepResponseCodec().encode(deepReply).toString() ==
          expectedDeepBytes.toString(),
      'native/Wasm preserves nested union values',
    );
    check(
      (await api.echoSlice([1, 2, 300])).toString() == [1, 2, 300].toString() &&
          (await api.echoSlice([])).isEmpty,
      'dynamic slice round trip',
    );
    final labelValues = await api.echoLabels([
      Uint8List.fromList([9]),
      Uint8List(0),
      Uint8List.fromList([7, 8]),
    ]);
    check(
      labelValues.length == 3 &&
          labelValues[0].single == 9 &&
          labelValues[1].isEmpty &&
          labelValues[2].toString() == [7, 8].toString(),
      'nested slice round trip',
    );
    final nestedPresent = await api.echoOptionalStates((
      nested: const Optional.some(null),
      empty: const Optional.some(null),
    ));
    check(
      nestedPresent.nested == const Optional<int?>.some(null) &&
          nestedPresent.empty == const Optional<Null>.some(null),
      'nested optional distinguishes present null from absent',
    );
    final nestedAbsent = await api.echoOptionalStates((
      nested: const Optional<int?>.none(),
      empty: const Optional<Null>.none(),
    ));
    check(
      nestedAbsent.nested == const Optional<int?>.none() &&
          nestedAbsent.empty == const Optional<Null>.none(),
      'nested optional preserves absent state',
    );
    check(
      (await api.echoOpen(const OpenMode.known())).value == 1 &&
          (await api.echoOpen(OpenMode.unknown(200))).value == 200,
      'nonexhaustive enum round-trips unknown tags',
    );
    for (final probe in [
      (ZigApi.echoColorRoute, [7], 'InvalidTag'),
      (ZigApi.echoChoiceRoute, [0, 0], 'InvalidTag'),
      (ZigApi.echoChoiceRoute, [44, 1], 'Truncated'),
    ]) {
      await expectFailure(
        session.call(probe.$1, Uint8List.fromList(probe.$2)).result,
        matches: (error) =>
            error is NativeException && error.message.contains(probe.$3),
      );
    }
    check(
      await api.echoColor(Color.blue) == Color.blue,
      'sparse enum round trip',
    );
    final selected = await api.echoChoice(const Choice.color(Color.red));
    check(
      selected is ChoiceColor && selected.value == Color.red,
      'union enum payload',
    );
    final number = await api.echoChoice(const Choice.number(-42));
    check(
      number is ChoiceNumber && number.value == -42,
      'union integer payload',
    );
    final text = await api.echoChoice(const Choice.text('native and Wasm'));
    check(
      text is ChoiceText && text.value == 'native and Wasm',
      'borrowed union text',
    );
    check(
      await api.echoChoice(const Choice.empty()) is ChoiceEmpty,
      'negative-tag empty variant',
    );
    final choices = await api.echoChoices([null, const Choice.number(7)]);
    final emptyRecord = await api.echoChoice(
      const Choice.record((marker: null)),
    );
    check(
      emptyRecord is ChoiceRecord && emptyRecord.value.marker == null,
      'union with zero-byte record payload',
    );
    check(
      choices[0] == null &&
          choices[1] is ChoiceNumber &&
          (choices[1] as ChoiceNumber).value == 7,
      'optional array of unions',
    );
    check(
      const EchoColorRequestCodec().encode(Color.blue).toString() == '[5]',
      'enum wire tag is not its Dart index',
    );
    check(
      const EchoChoiceRequestCodec().encode(const Choice.empty()).toString() ==
          '[252, 255]',
      'signed union wire tag',
    );
    for (final malformed in [
      Uint8List.fromList([0, 0]),
      Uint8List.fromList([44, 1]),
    ]) {
      await expectFailure(
        Future.sync(() => const EchoChoiceRequestCodec().decode(malformed)),
        matches: (error) => error is FormatException,
      );
    }
    await expectFailure(
      Future.sync(
        () => const EchoColorRequestCodec().decode(Uint8List.fromList([7])),
      ),
      matches: (error) => error is FormatException,
    );
    final rich = await api.echoRich((
      maybe: 513,
      values: [4, 5, 6],
      empty: <int>[],
      emptyValues: [null, null],
      maybeEmpty: [null, null],
      nested: (child: 7),
      nestedEmpty: (marker: null),
      grid: [
        [null, 1],
        [2, null],
      ],
    ));
    check(
      rich.maybe == 513 &&
          rich.values.toString() == '[4, 5, 6]' &&
          rich.empty.isEmpty &&
          rich.emptyValues.toString() == '[null, null]' &&
          rich.maybeEmpty?.toString() == '[null, null]' &&
          rich.nested?.child == 7 &&
          rich.nestedEmpty != null &&
          rich.nestedEmpty!.marker == null &&
          rich.grid.toString() == '[[null, 1], [2, null]]',
      'nested optional and fixed-array round trip',
    );
    final absent = await api.echoRich((
      maybe: null,
      values: [1, 2, 3],
      empty: <int>[],
      emptyValues: [null, null],
      maybeEmpty: null,
      nested: null,
      nestedEmpty: null,
      grid: [
        [null, null],
        [null, null],
      ],
    ));
    check(
      absent.maybe == null &&
          absent.nested == null &&
          absent.maybeEmpty == null &&
          absent.nestedEmpty == null,
      'null optional and zero-length array round trip',
    );
    await expectFailure(
      Future.sync(
        () => const EchoRichRequestCodec().encode((
          maybe: null,
          values: [1, 2],
          empty: <int>[],
          emptyValues: [null, null],
          maybeEmpty: null,
          nested: null,
          nestedEmpty: null,
          grid: [
            [null, null],
            [null, null],
          ],
        )),
      ),
      matches: (error) => error is FormatException,
    );
    await api.captureSender();
    final savedEvent = api.notice.stream.first;
    await api.emitSaved(17);
    final savedPack = await savedEvent;
    try {
      check(savedPack.message == 17, 'sender outlives its originating handler');
      check(
        savedPack.attachment.copy().toString() == '[9, 8, 7]',
        'owned sender attachment encoding',
      );
    } finally {
      savedPack.dispose();
    }
    await api.captureStateSender();
    final savedState = api.current.values.first;
    await api.emitSaved(18);
    check(await savedState == 18, 'owned state sender delivery');
    check(await api.current.values.first == 18, 'owned state sender replay');
    int nextCallbackId() {
      final marker = session.registerCallback((bytes) => bytes);
      session.unregisterCallback(marker);
      return marker + 1;
    }

    Future<Uint8List> probe(int callbackId) {
      final bytes = BinaryWriter()
        ..u32(callbackId)
        ..i32(21);
      return session.call(101, bytes.finish()).result;
    }

    final liveProbeId = session.registerCallback((bytes) {
      check(BinaryReader(bytes).i32() == 21, 'probe callback input');
      return (BinaryWriter()..i32(42)).finish();
    });
    check(
      BinaryReader(await probe(liveProbeId)).i32() == 42,
      'registration probe reaches live callbacks',
    );
    session.unregisterCallback(liveProbeId);
    final generatedId = nextCallbackId();
    check(await api.add(20, 22) == 42, 'generated positional call');
    check(
      await api.transform(21, (value) async {
            check(await api.add(1, 2) == 3, 'generated callback reentry');
            return value * 2;
          }) ==
          42,
      'generated async callback without application dispatch',
    );
    await expectFailure(
      probe(generatedId),
      matches: (error) => error is NativeException,
    );
    final beforeRelease = await api.releasedStates();
    check(
      await api.transformedOffset(20, (value) => value * 2) == 42,
      'owned continuation state',
    );
    check(
      await api.releasedStates() == beforeRelease + 1,
      'continuation state released once on success',
    );
    var throwCallback = true;
    final failedId = nextCallbackId();
    await expectFailure(
      api.transformedOffset(21, (value) {
        if (throwCallback) throw StateError('expected callback error');
        return value;
      }),
      matches: (error) => error is NativeException,
    );
    throwCallback = false;
    await expectFailure(
      probe(failedId),
      matches: (error) => error is NativeException,
    );
    check(
      await api.releasedStates() == beforeRelease + 2,
      'continuation state released once on callback error',
    );
    final syncFailureId = nextCallbackId();
    try {
      api.startTransformTwice(
        21,
        (value) => value,
        (value) => value,
        timeout: Duration.zero,
      );
      throw StateError('Expected invalid timeout');
    } on ArgumentError {
      // Both registrations must be removed if starting the operation throws.
    }
    await expectFailure(
      probe(syncFailureId),
      matches: (error) => error is NativeException,
    );
    await expectFailure(
      probe(syncFailureId + 1),
      matches: (error) => error is NativeException,
    );
    final typedEntered = Completer<void>();
    final typedRelease = Completer<void>();
    final typedReturned = Completer<void>();
    final cancelledId = nextCallbackId();
    try {
      final call = api.startTransformedOffset(21, (value) async {
        typedEntered.complete();
        await typedRelease.future;
        typedReturned.complete();
        return value;
      });
      final failed = expectFailure(
        call.result,
        matches: (error) =>
            error is NativeException && error.code == 'cancelled',
      );
      await typedEntered.future;
      call.cancel();
      await failed;
      typedRelease.complete();
      await typedReturned.future;
      await expectFailure(
        probe(cancelledId),
        matches: (error) => error is NativeException,
      );
      check(
        await api.releasedStates() == beforeRelease + 3,
        'typed cancellation releases owned state once',
      );
      check(
        await api.transform(21, (value) async {
              await api.add(1, 2);
              return value * 2;
            }) ==
            42,
        'typed cancellation returns backend task credit',
      );
    } finally {
      if (!typedRelease.isCompleted) typedRelease.complete();
    }
    final closingSession = createSession();
    final closingApi = ZigApi(closingSession);
    final closeEntered = Completer<void>();
    final closeRelease = Completer<void>();
    try {
      final failed = expectFailure(
        closingApi.transformedOffset(21, (value) async {
          closeEntered.complete();
          await closeRelease.future;
          return value;
        }),
        matches: (error) => error is NativeException && error.code == 'closed',
      );
      await closeEntered.future;
      await closingSession.close();
      await failed;
      check(
        await api.releasedStates() == beforeRelease + 4,
        'close releases typed continuation state',
      );
    } finally {
      closeRelease.complete();
      await closingSession.close();
    }
    // Web cannot drain output during a dispatch invocation. Native Dart can,
    // so its deterministic Full rollback checks live in the Zig unit suite.
    if (const bool.fromEnvironment('dart.library.js_interop')) {
      final fullSession = createSession(
        options: const SessionOptions(queueCapacity: 1, maxPending: 1),
      );
      try {
        final fullApi = ZigApi(fullSession);
        var invoked = false;
        final beforeFull = await fullApi.releasedStates();
        await expectFailure(
          fullApi.saturated((value) {
            invoked = true;
            return value;
          }),
          matches: (error) => error is NativeException,
        );
        check(!invoked, 'full callback output never invokes Dart');
        check(
          await fullApi.releasedStates() == beforeFull + 1,
          'failed transfer leaves exactly one caller cleanup',
        );
      } finally {
        await fullSession.close();
      }
    }
    check(
      await api.transformTwice(
            10,
            (value) async => value * 2,
            (value) => value + 22,
          ) ==
          42,
      'typed callback chain',
    );
    var emptyCalls = 0;
    await api.invokeEmpty(() async {
      emptyCalls++;
    });
    check(emptyCalls == 1, 'void callback input and output');
    check(await api.fetchNumber(() async => 42) == 42, 'void callback input');
    String? notified;
    await api.notifyText('notice', (value) {
      notified = value;
    });
    check(notified == 'notice', 'void callback output');
    check(
      await api.transformText('hello', (value) async => '$value world') ==
          'hello world',
      'borrowed callback message boundaries',
    );
    check(
      await api.cached(
            (_) => throw StateError('cached callback should not run'),
          ) ==
          42,
      'immediate deferred result',
    );
    check(await api.startAdd(30, 12).result == 42, 'cancellable call');
    await expectFailure(
      api.add(0x7fffffff, 1),
      matches: (error) => error is NativeException,
    );
    check(
      (await api.count(2, 3).toList()).toString() == '[2, 3, 4]',
      'stream completion',
    );
    final iterator = StreamIterator(api.count(5, 100));
    check(
      await iterator.moveNext() && iterator.current == 5,
      'first stream credit',
    );
    check(await api.add(1, 2) == 3, 'call while stream is paused');
    await iterator.cancel();
    check(await api.add(1, 2) == 3, 'call after stream cancellation');

    final logged = session.logs.first;
    await api.logMessage();
    final log = await logged;
    check(
      log.scope == 'subsystem' && log.message == 'log message',
      'native/Web logging',
    );
    check(
      diagnostics.contains('started') && diagnostics.contains('completed'),
      'session diagnostics',
    );
    check(session.stats.delivered > 0, 'runtime delivery counters');

    final notice = api.notice.stream.first;
    final state = api.current.values.firstWhere((value) => value == 7);
    await api.publish(7);
    final pack = await notice;
    try {
      check(pack.message == 7, 'signal metadata');
      check(
        pack.attachment.copy().toString() == '[3, 1, 4]',
        'attachment envelope',
      );
    } finally {
      pack.dispose();
    }
    check(await state == 7, 'state delivery');
    check(await api.current.values.first == 7, 'state replay');

    final callbackId = session.registerCallback((bytes) async {
      check(await api.add(20, 22) == 42, 'callback reentry');
      return Uint8List.fromList([bytes.single * 6]);
    });
    final request = BinaryWriter()
      ..u32(callbackId)
      ..u8(7);
    check(
      (await session.call(100, request.finish()).result).single == 42,
      'native/Web deferred callback roundtrip',
    );
    session.unregisterCallback(callbackId);
    await expectFailure(
      session.call(100, request.finish()).result,
      matches: (error) => error is NativeException,
    );

    final entered = Completer<void>();
    final returned = Completer<void>();
    final blockedId = session.registerCallback((bytes) async {
      entered.complete();
      await releaseCallback.future;
      returned.complete();
      return bytes;
    });
    final blockedRequest = BinaryWriter()
      ..u32(blockedId)
      ..u8(1);
    final blocked = session.call(100, blockedRequest.finish());
    final cancelled = expectFailure(
      blocked.result,
      matches: (error) => error is NativeException && error.code == 'cancelled',
    );
    await entered.future;
    blocked.cancel();
    await cancelled;
    releaseCallback.complete();
    await returned.future;
    final afterCancelId = session.registerCallback((bytes) async {
      check(await api.add(20, 22) == 42, 'cancel returned backend task credit');
      return bytes;
    });
    final afterCancel = BinaryWriter()
      ..u32(afterCancelId)
      ..u8(9);
    check(
      (await session.call(100, afterCancel.finish()).result).single == 9,
      'deferred cancellation releases both backend slots',
    );

    final buffer = await session
        .callBuffer(
          ZigApi.addRoute,
          const AddRequestCodec().encode((arg0: 20, arg1: 22)),
        )
        .result;
    final slice = buffer.slice(0, 1);
    ownedView = slice.asOwnedView();
    buffer.dispose();
    slice.dispose();
    check(ownedView.single == 42, 'owned view survives originating buffers');
  } finally {
    if (!releaseCallback.isCompleted) releaseCallback.complete();
    await session.close();
  }
  // A new runtime must not receive events from a sender targeting the old one.
  final observer = createSession();
  try {
    final observerApi = ZigApi(observer);
    check(
      await observerApi.savedSenderClosed(),
      'old sender reports Closed after runtime destruction',
    );
    await observerApi.releaseSender();
    await observerApi.releaseSender();
  } finally {
    await observer.close();
  }
  if (checkNativeRetention) {
    check(
      session.liveBuffers == baselineBuffers + 1,
      'the live view retains exactly one native allocation after session close',
    );
  }
  check(ownedView.single == 42, 'owned view survives session destruction');
  // GC finalization timing is nondeterministic in these portable checks; the
  // native bin forces GC through the VM service to assert exactly-once
  // release for a subview-only reference (checkOwnedViewLifetime).
}

Future<void> runObjectChecks() async {
  final session = createSession(
    options: const SessionOptions(maxPending: 16, workers: 4),
  );
  final observer = createSession();
  final api = ZigApi(session);
  final observerApi = ZigApi(observer);
  try {
    check(await api.liveObjects() == 0, 'objects start empty');
    await expectFailure(api.createCounter(-1));
    check(await api.liveObjects() == 0, 'constructor failure owns no object');
    final counter = await api.createCounter(10);
    check(await counter.add(5) == 15, 'generated native method');
    await counter.set(20, 22);
    check(await counter.read() == 42, 'void/context/multiple-input method');
    await expectFailure(counter.add(0x7fffffff));
    check(await counter.read() == 42, 'method errors preserve object');
    final pair = await api.createPair(20, 22);
    check(await pair.sum() == 42, 'positional constructor');
    await pair.close();
    final marker = await api.createMarker();
    await marker.ping();
    await marker.close();
    for (var batch = 0; batch < 16; batch++) {
      final results = await Future.wait(
        List.generate(8, (_) => counter.add(1)),
      );
      results.sort();
      check(
        results.toString() ==
            List.generate(8, (i) => 43 + batch * 8 + i).toString(),
        'methods serialize per object with multiple workers',
      );
    }
    final firstClose = counter.close();
    check(identical(firstClose, counter.close()), 'close shares one future');
    await expectFailure(Future.sync(() => counter.read()));
    await firstClose;
    check(await api.liveObjects() == 0, 'close destroys exactly once');

    final deferredCounter = await api.createCounter(10);
    check(
      await deferredCounter.plusCallback(5, (value) async => value + 1) == 16,
      'deferred object method forwards the callback reply',
    );
    final releaseReply = Completer<int>();
    final pendingMethod = deferredCounter.plusCallback(
      5,
      (value) => releaseReply.future,
    );
    await deferredCounter.close();
    releaseReply.complete(100);
    await expectFailure(pendingMethod);
    check(
      await api.liveObjects() == 0,
      'closed deferred object is destroyed once',
    );

    final streamCounter = await api.createCounter(7);
    final countdownFuture = streamCounter.countDown(10000000).toList();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await streamCounter.close();
    final countdown = await countdownFuture;
    check(
      countdown.isNotEmpty &&
          countdown.first == 7 &&
          countdown.length < 10000000,
      'object stream ends when the object closes',
    );
    final drainedCounter = await api.createCounter(3);
    check(
      (await drainedCounter.countDown(3).toList()).toString() ==
          [3, 2, 1].toString(),
      'object stream drains its iterator',
    );
    await drainedCounter.close();

    final refCounter = await api.createCounter(11);
    check(
      await api.counterValue(refCounter) == 11,
      'object ref parameter leases the object',
    );
    final echoedRef = await api.echoCounterRef(refCounter);
    check(
      await api.counterValue(echoedRef) == 11,
      'returned object ref binds to the same object',
    );
    check(
      await api.holderValue((counter: refCounter)) == 11,
      'object ref inside a message struct',
    );
    final foreignSession = createSession();
    try {
      final foreignApi = ZigApi(foreignSession);
      await expectFailure(foreignApi.counterValue(refCounter));
    } finally {
      await foreignSession.close();
    }
    await refCounter.close();
    await expectFailure(api.counterValue(refCounter));

    // Discarding the creation result does not cancel it. Observe completion via
    // a chained future without retaining the wrapper, then verify the bound.
    await api.createCounter(1).then<void>((_) {});
    final retained = await api.createCounter(2);
    await api.createCounter(3).then<void>((_) {});
    await api.createCounter(4).then<void>((_) {});
    await expectFailure(api.createCounter(5));
    check(await api.liveObjects() == 4, 'bounded abandoned creations');
    await retained.close();
    final replacement = await api.createCounter(6);
    check(await replacement.read() == 6, 'released slot is reusable');
    await session.close();
    check(
      await observerApi.liveObjects() == 0,
      'shutdown drops abandoned objects',
    );
    await replacement.close();
    await expectFailure(Future.sync(() => replacement.read()));

    final busySession = createSession(
      options: const SessionOptions(maxPending: 1),
    );
    final release = Completer<void>();
    try {
      final busyApi = ZigApi(busySession);
      final object = await busyApi.createCounter(0);
      final entered = Completer<void>();
      final waiting = busyApi.transform(1, (value) async {
        entered.complete();
        await release.future;
        return value;
      });
      await entered.future;
      final closing = object.close();
      await expectFailure(
        closing,
        matches: (error) => error is NativeException && error.code == 'busy',
      );
      check(
        identical(closing, object.close()),
        'failed close stays idempotent',
      );
      release.complete();
      await waiting;
      check(
        await observerApi.liveObjects() == 1,
        'failed close retains ownership',
      );
    } finally {
      if (!release.isCompleted) release.complete();
      await busySession.close();
    }
    check(
      await observerApi.liveObjects() == 0,
      'shutdown reclaims failed close',
    );
  } finally {
    await session.close();
    await observer.close();
  }
}
