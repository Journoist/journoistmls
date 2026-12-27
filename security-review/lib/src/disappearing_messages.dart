// Disappearing-message modes shared by the pure-Dart wire codec and tests.
// Extracted from the Flutter app (Release 059); logic is unchanged.
enum DisappearMode {
  off('off', 'Off'),
  day('24h', '24 hours'),
  afterViewing('after_viewing', 'After viewing');

  const DisappearMode(this.value, this.label);
  final String value;
  final String label;

  static DisappearMode? parse(Object? value) =>
      values.where((mode) => mode.value == value).firstOrNull;

  Duration? get lifetime => switch (this) {
    off => null,
    day => const Duration(hours: 24),
    afterViewing => const Duration(seconds: 30),
  };
}
