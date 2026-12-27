// Read-only reference file from the Flutter app; listed beside
// local_chat_store.dart so the wrapper sources read as one unit.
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
