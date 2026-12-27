// Read-only reference file copied from the Flutter app's local chat settings
// (Release 059). Import paths are adjusted for this package; logic is
// unchanged. It depends on Flutter plugins and is excluded from `dart analyze`
// and the pure-Dart test suite. Review it by reading the code.
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'disappearing_messages.dart';

class LocalChatSettings {
  const LocalChatSettings({
    this.mode = DisappearMode.off,
    this.blockScreenshots = false,
    this.readReceipts = true,
  });

  final DisappearMode mode;
  final bool blockScreenshots;
  final bool readReceipts;

  static final revision = ValueNotifier(0);

  static String? _prefix([String? uidOverride]) {
    final uid = uidOverride ?? FirebaseAuth.instance.currentUser?.uid;
    return uid == null || uid.isEmpty ? null : 'journoist_chat_settings_$uid';
  }

  static Future<LocalChatSettings> load({String? uid}) async {
    final prefix = _prefix(uid);
    if (prefix == null) return const LocalChatSettings();
    final prefs = await SharedPreferences.getInstance();
    return LocalChatSettings(
      mode:
          DisappearMode.parse(prefs.getString('${prefix}_disappear')) ??
          DisappearMode.off,
      blockScreenshots: prefs.getBool('${prefix}_secure') ?? false,
      readReceipts: prefs.getBool('${prefix}_read_receipts') ?? true,
    );
  }

  static Future<void> enableTipLine(String peerId, {String? uid}) async {
    final prefix = _prefix(uid);
    if (prefix == null) throw StateError('Sign in to open this tip line.');
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool('${prefix}_tip_$peerId', true)) {
      throw StateError('Could not save the tip line settings.');
    }
  }

  static Future<bool> isTipLine(String peerId, {String? uid}) async {
    if (peerId.isEmpty) return false;
    final prefix = _prefix(uid);
    if (prefix == null) return false;
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool('${prefix}_tip_$peerId') ?? false;
  }

  static Future<void> save({
    DisappearMode? mode,
    bool? blockScreenshots,
    bool? readReceipts,
    String? uid,
  }) async {
    final prefix = _prefix(uid);
    if (prefix == null) throw StateError('Sign in to change chat settings.');
    final prefs = await SharedPreferences.getInstance();
    var saved = true;
    if (mode != null) {
      saved = await prefs.setString('${prefix}_disappear', mode.value) && saved;
    }
    if (blockScreenshots != null) {
      saved =
          await prefs.setBool('${prefix}_secure', blockScreenshots) && saved;
    }
    if (readReceipts != null) {
      saved =
          await prefs.setBool('${prefix}_read_receipts', readReceipts) && saved;
    }
    if (!saved) throw StateError('Could not save chat settings.');
    revision.value++;
  }
}

class ChatScreenProtection {
  const ChatScreenProtection._();

  static const _channel = MethodChannel('com.journoist/chat_security');

  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static bool shouldProtect({
    required bool peerBlocksScreenshots,
    required bool disappearingMessages,
    required bool routeVisible,
  }) => routeVisible && (peerBlocksScreenshots || disappearingMessages);

  static Future<void> set(String owner, bool enabled) async {
    if (!supported) return;
    await _channel.invokeMethod<void>('setSecure', {
      'owner': owner,
      'enabled': enabled,
    });
  }
}
