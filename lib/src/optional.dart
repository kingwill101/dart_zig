/// A present-or-absent value for generated message fields where Dart's
/// `T?` cannot represent the state faithfully.
///
/// Generated code uses plain `T?` for ordinary optionals. It uses
/// [Optional] only when the inner value is itself optional or empty, where
/// `null` would ambiguously mean both "absent" and "present null".
sealed class Optional<T> {
  const Optional._();

  /// The absent value.
  const factory Optional.none() = None<T>;

  /// A present [value], which may itself be null or empty.
  const factory Optional.some(T value) = Some<T>;
}

/// The absent case of [Optional].
final class None<T> extends Optional<T> {
  const None() : super._();

  @override
  bool operator ==(Object other) => other is None<T>;

  @override
  int get hashCode => (None<T>).hashCode;

  @override
  String toString() => 'None<$T>()';
}

/// The present case of [Optional], carrying the decoded inner value.
final class Some<T> extends Optional<T> {
  const Some(this.value) : super._();

  /// The present inner value.
  final T value;

  @override
  bool operator ==(Object other) => other is Some<T> && other.value == value;

  @override
  int get hashCode => Object.hash(Some<T>, value);

  @override
  String toString() => 'Some<$T>($value)';
}
