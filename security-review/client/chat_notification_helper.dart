// Read-only reference file copied from the Flutter app's E2EE chat
// notification grouping helper (Release 064.1 / snapshot review-065). Logic is
// unchanged. Shows deterministic `dm_<conversation_id>` notification tagging,
// stable positive FNV-1a numeric IDs, and plaintext-free notification bodies
// over the `com.journoist/chat_notifications` MethodChannel. Depends on
// Flutter services and is excluded from `dart analyze` and pure-Dart tests.
import 'package:flutter/services.dart';

/// Deterministic, privacy-safe grouping and cancellation for E2EE chat notifications.
///
/// Never accepts or exposes plaintext message bodies or sender message previews.
class ChatNotificationHelper {
  ChatNotificationHelper._();

  static const MethodChannel _channel = MethodChannel(
    'com.journoist/chat_notifications',
  );

  /// Currently visible conversation thread ID, if any.
  /// Used to suppress redundant foreground notifications and trigger auto-cancel.
  static String? activeConversationId;

  /// Optional test seam for intercepting native notification calls in unit tests.
  static Future<void> Function(String method, Map<String, Object?> args)?
  testHandler;

  static void resetInMemoryState() {
    activeConversationId = null;
  }

  /// Deterministic per-conversation notification tag matching backend FCM (`dm_<id>`).
  static String tagForConversation(Object conversationId) {
    final normalized = conversationId.toString().trim();
    return 'dm_$normalized';
  }

  /// Stable positive 31-bit numeric notification ID derived from `conversation_id`.
  ///
  /// Uses FNV-1a 32-bit hashing on the canonical `dm_<id>` tag, mapped into
  /// `[1000000, 2147483647]` so it never collides with small system/update IDs.
  static int idForConversation(Object conversationId) {
    final tag = tagForConversation(conversationId);
    var hash = 0x811c9dc5;
    for (final codeUnit in tag.codeUnits) {
      hash ^= codeUnit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    final positive = hash & 0x7FFFFFFF;
    return positive < 1000000 ? positive + 1000000 : positive;
  }

  /// Privacy-safe notification body showing only the unread count.
  static String bodyForUnreadCount(int count) => count <= 1
      ? 'You have a new private message.'
      : '$count new private messages';

  /// Shows or updates a single collapsed notification for one conversation.
  static Future<void> showGroupedForConversation({
    required String conversationId,
    int unreadCount = 1,
    String title = 'Private chat',
  }) async {
    final id = conversationId.trim();
    if (id.isEmpty) return;
    final args = <String, Object?>{
      'tag': tagForConversation(id),
      'id': idForConversation(id),
      'conversationId': id,
      'title': title,
      'body': bodyForUnreadCount(unreadCount),
    };
    final handler = testHandler;
    if (handler != null) {
      await handler('showConversation', args);
      return;
    }
    try {
      await _channel.invokeMethod<void>('showConversation', args);
    } on MissingPluginException {
      // Non-Android platforms or widget tests without native bindings.
    } on PlatformException {
      // Never break messaging if the OS blocks notifications.
    }
  }

  /// Clears/cancels all notifications (local and FCM tray) for one conversation.
  static Future<void> cancelForConversation(String conversationId) async {
    final id = conversationId.trim();
    if (id.isEmpty) return;
    final args = <String, Object?>{
      'tag': tagForConversation(id),
      'id': idForConversation(id),
    };
    final handler = testHandler;
    if (handler != null) {
      await handler('cancelConversation', args);
      return;
    }
    try {
      await _channel.invokeMethod<void>('cancelConversation', args);
    } on MissingPluginException {
      // Non-Android platforms or widget tests without native bindings.
    } on PlatformException {
      // Best-effort cancellation only.
    }
  }

  /// Listens for taps on locally posted grouped chat notifications.
  static void attachTapHandler(void Function(Map<String, String> data) onTap) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onChatNotificationTapped' && call.arguments is Map) {
        final raw = call.arguments as Map;
        onTap(raw.map((k, v) => MapEntry(k.toString(), v.toString())));
      }
    });
  }

  /// Reads a cold-start tap payload if the app was launched from a local chat notification.
  static Future<Map<String, String>?> readInitialTap() async {
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>(
        'getInitialChatNotification',
      );
      if (raw == null || raw.isEmpty) return null;
      return raw.map((k, v) => MapEntry(k.toString(), v?.toString() ?? ''));
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}
