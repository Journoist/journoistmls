// Pure client-side wire codec for encrypted OpenMLS chat messages.
//
// Extracted from the Flutter app (Release 059). It encodes and decodes chat
// text, disappearing-timer control messages, and delivery/read receipt
// control messages. It performs no network calls and holds no UI code.
import 'dart:convert';

import 'disappearing_messages.dart';

/// Monotonic delivery lifecycle for an encrypted chat message.
enum ChatMessageStatus {
  sending('sending', 0),
  sent('sent', 1),
  delivered('delivered', 2),
  read('read', 3);

  const ChatMessageStatus(this.value, this.rank);

  final String value;
  final int rank;

  static ChatMessageStatus? parse(Object? value) =>
      values.where((status) => status.value == value).firstOrNull;

  /// Advances status monotonically; never regresses from a higher state.
  ChatMessageStatus advanceTo(ChatMessageStatus next) =>
      next.rank > rank ? next : this;

  bool canAdvanceTo(ChatMessageStatus next) => next.rank > rank;
}

/// Supported encrypted receipt control types.
enum ChatReceiptType {
  delivered('delivered'),
  read('read');

  const ChatReceiptType(this.value);

  final String value;

  static ChatReceiptType? parse(Object? value) =>
      values.where((type) => type.value == value).firstOrNull;

  ChatMessageStatus get targetStatus => switch (this) {
    delivered => ChatMessageStatus.delivered,
    read => ChatMessageStatus.read,
  };
}

/// Decoded payload carried inside an OpenMLS application message.
sealed class ChatWirePayload {
  const ChatWirePayload();
}

/// A visible chat text message (optionally carrying disappearing metadata).
final class ChatTextPayload extends ChatWirePayload {
  const ChatTextPayload({
    required this.body,
    required this.mode,
    this.sentAt,
  });

  final String body;
  final DisappearMode mode;
  final DateTime? sentAt;
}

/// Encrypted control payload updating the conversation disappearing timer.
final class ChatTimerControlPayload extends ChatWirePayload {
  const ChatTimerControlPayload({required this.mode});

  final DisappearMode mode;
}

/// Encrypted control payload acknowledging delivery or read state.
///
/// Must never render as a visible chat bubble, bump unread counts, or
/// overwrite conversation previews.
final class ChatReceiptControlPayload extends ChatWirePayload {
  const ChatReceiptControlPayload({
    required this.receiptType,
    required this.messageIds,
    required this.sentAt,
  });

  final ChatReceiptType receiptType;
  final List<int> messageIds;
  final DateTime sentAt;
}

/// Unknown or malformed future control payload; must be safely ignored.
final class ChatUnknownControlPayload extends ChatWirePayload {
  const ChatUnknownControlPayload({this.type});

  final String? type;
}

/// Backwards-compatible wire encoding/decoding for OpenMLS chat messages.
class ChatWireMessage {
  const ChatWireMessage._();

  static const String wirePrefix = '\u0000journoist-chat-v1:';

  static String encodeText(
    String body, {
    DisappearMode mode = DisappearMode.off,
  }) {
    if (mode == DisappearMode.off && !body.startsWith(wirePrefix)) {
      return body;
    }
    return wirePrefix + jsonEncode({'body': body, 'mode': mode.value});
  }

  static String encodeTimer(DisappearMode mode) =>
      wirePrefix + jsonEncode({'timer': mode.value});

  static String encodeReceipt({
    required ChatReceiptType receiptType,
    required Iterable<int> messageIds,
    DateTime? sentAt,
  }) {
    final ids = _dedupePositiveIds(messageIds);
    return wirePrefix +
        jsonEncode({
          'type': 'receipt',
          'receipt_type': receiptType.value,
          'message_ids': ids,
          'sent_at': (sentAt ?? DateTime.now()).toUtc().toIso8601String(),
        });
  }

  static ChatWirePayload decode(String raw) {
    if (!raw.startsWith(wirePrefix)) {
      return ChatTextPayload(body: raw, mode: DisappearMode.off);
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(raw.substring(wirePrefix.length));
    } on FormatException {
      return const ChatUnknownControlPayload();
    }
    if (decoded is! Map) {
      return const ChatUnknownControlPayload();
    }

    final rawType = decoded['type'];
    if (rawType != null) {
      if (rawType == 'receipt') {
        final receiptType = ChatReceiptType.parse(decoded['receipt_type']);
        final rawIds = decoded['message_ids'];
        final ids = rawIds is List
            ? _dedupePositiveIds(
                rawIds.whereType<num>().map((id) => id.toInt()),
              )
            : const <int>[];
        if (receiptType == null || ids.isEmpty) {
          return const ChatUnknownControlPayload(type: 'receipt');
        }
        final sentAt =
            DateTime.tryParse(decoded['sent_at']?.toString() ?? '')?.toUtc() ??
            DateTime.now().toUtc();
        return ChatReceiptControlPayload(
          receiptType: receiptType,
          messageIds: ids,
          sentAt: sentAt,
        );
      }
      return ChatUnknownControlPayload(
        type: rawType is String ? rawType : null,
      );
    }

    if (DisappearMode.parse(decoded['timer']) case final timer?) {
      return ChatTimerControlPayload(mode: timer);
    }

    final body = decoded['body'];
    final mode = DisappearMode.parse(decoded['mode']);
    if (body is String && mode != null) {
      final sentAt = DateTime.tryParse(
        decoded['sent_at']?.toString() ?? '',
      )?.toUtc();
      return ChatTextPayload(body: body, mode: mode, sentAt: sentAt);
    }

    return const ChatUnknownControlPayload();
  }

  static List<int> _dedupePositiveIds(Iterable<int> rawIds) {
    final seen = <int>{};
    final result = <int>[];
    for (final id in rawIds) {
      if (id > 0 && seen.add(id)) {
        result.add(id);
      }
    }
    return result;
  }
}

/// Formats a chat message timestamp into a compact locale-style clock label
/// (for example, `12:04 PM`).
String formatChatTimestamp(DateTime timestamp) {
  final local = timestamp.toLocal();
  final hour24 = local.hour;
  final period = hour24 >= 12 ? 'PM' : 'AM';
  final hour12 = hour24 % 12 == 0 ? 12 : hour24 % 12;
  final minute = local.minute.toString().padLeft(2, '0');
  return '$hour12:$minute $period';
}
