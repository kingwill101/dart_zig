// Record fields mirror the Zig declaration names verbatim.
// ignore_for_file: non_constant_identifier_names
import 'dart:typed_data';

import 'package:message_types_example/message_types_example.dart';

void check(bool condition, String label) {
  if (!condition) throw StateError('Check failed: $label');
  print('ok: $label');
}

Future<void> main() async {
  await initializeZig();
  final session = createSession();
  try {
    final api = ZigApi(session);

    const scalars = (
      flag: true,
      i8v: -5,
      i16v: -300,
      i32v: 70000,
      i64v: -5000000000,
      u8v: 250,
      u16v: 60000,
      u32v: 4000000000,
      u64v: 4000000000,
      f32v: 1.5,
      f64v: -2.25,
    );
    final echoedScalars = await api.echoScalars(scalars);
    check(
      echoedScalars.i64v == -5000000000 &&
          echoedScalars.u64v == 4000000000 &&
          echoedScalars.f32v == 1.5 &&
          echoedScalars.f64v == -2.25,
      'every scalar wire type',
    );

    final sink = (
      scalars: scalars,
      text: 'hello',
      bytes: Uint8List.fromList([1, 2, 3]),
      words: [7, 8, 9],
      labels: [
        Uint8List.fromList([65]),
        Uint8List(0),
      ],
      fixed: [-1, 0, 1],
      nested_fixed: [
        [1, 2],
        [3, 4],
      ],
      maybe_count: 42,
      maybe_text: null,
      nested_maybe: const Optional<int?>.some(null),
      empty_maybe: const Optional<Null>.none(),
      maybe_slice: [5, 6],
      mode: Mode.auto,
      signed: Signed.negative,
      open: Open.unknown(200),
      choice: const Choice.inner((x: 9, y: 'nine')),
      maybe_choice: const Choice.count(3),
      inner: (x: 1, y: null),
      maybe_inner: null,
      empty: null,
      choices: [const Choice.none(), null],
      inners: [(x: 1, y: 'a'), (x: 2, y: null)],
    );
    final echoed = await api.echoKitchenSink(sink);
    check(
      echoed.text == 'hello' && echoed.bytes.toString() == [1, 2, 3].toString(),
      'text and bytes',
    );
    check(echoed.words.toString() == [7, 8, 9].toString(), 'dynamic slice');
    check(
      echoed.labels.length == 2 &&
          echoed.labels[0].single == 65 &&
          echoed.labels[1].isEmpty,
      'nested slices',
    );
    check(
      echoed.fixed.toString() == [-1, 0, 1].toString() &&
          echoed.nested_fixed[1].toString() == [3, 4].toString(),
      'fixed and nested arrays',
    );
    check(
      echoed.maybe_count == 42 && echoed.maybe_text == null,
      'plain optionals',
    );
    check(
      echoed.nested_maybe == const Optional<int?>.some(null) &&
          echoed.empty_maybe == const Optional<Null>.none(),
      'nested and empty optionals keep distinct states',
    );
    check(
      echoed.maybe_slice.toString() == [5, 6].toString() &&
          echoed.mode == Mode.auto &&
          echoed.signed == Signed.negative &&
          echoed.open.value == 200,
      'optional slice, enums, and unknown open tag',
    );
    check(
      echoed.choice is ChoiceInner &&
          (echoed.choice as ChoiceInner).value.x == 9 &&
          echoed.maybe_choice is ChoiceCount &&
          (echoed.maybe_choice as ChoiceCount).value == 3,
      'tagged union payloads',
    );
    check(
      echoed.choices[0] is ChoiceNone &&
          echoed.choices[1] == null &&
          echoed.inners.length == 2 &&
          echoed.inners[1].y == null &&
          echoed.maybe_inner == null,
      'optional unions, struct slices, and empty fields',
    );

    check(await api.echoMode(Mode.on) == Mode.on, 'sparse exhaustive enum');
    check(
      await api.echoSigned(Signed.positive) == Signed.positive,
      'signed exhaustive enum',
    );
    check(
      (await api.echoOpen(const Open.known())).value == 1 &&
          (await api.echoOpen(Open.unknown(77))).value == 77,
      'nonexhaustive enum round-trips unknown tags',
    );
    check(
      await api.echoChoice(const Choice.name('dart_zig')) is ChoiceName,
      'union text payload',
    );
    check(
      await api.echoChoice(const Choice.mode(Mode.on)) is ChoiceMode,
      'union enum payload',
    );
    check(
      await api.echoChoice(const Choice.signed(Signed.zero)) is ChoiceSigned,
      'union signed enum payload',
    );

    await api.ping();
    var emptyOk = false;
    await api.echoEmpty(null);
    emptyOk = true;
    check(emptyOk, 'empty request and result');

    check(
      await api.transform(5, (value) async => value + 100) == 110,
      'callback parameter with deferred continuation state',
    );
    check(
      (await api.count(3).toList()).toString() == [3, 2, 1].toString(),
      'top-level streaming handler',
    );

    final reading = api.readings.values.first;
    await api.publish(scalars);
    check((await reading).u32v == 4000000000, 'signal with struct payload');

    final counter = await api.createCounter(40);
    check(await counter.read() == 40, 'native object method');
    check(
      await counter.plusCallback(2, (value) async => value + 1) == 43,
      'deferred object method',
    );
    check(
      (await counter.countDown(3).toList()).toString() ==
          [40, 39, 38].toString(),
      'streaming object method',
    );
    check(await api.counterValue(counter) == 40, 'object ref parameter');
    final echoedRef = await api.echoCounterRef(counter);
    check(await api.counterValue(echoedRef) == 40, 'object ref result');
    await counter.close();

    print('All message types exercised');
  } finally {
    await session.close();
  }
}
