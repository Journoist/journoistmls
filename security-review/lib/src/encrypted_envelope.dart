import 'dart:convert';

import 'crypto_error.dart';

/// Opaque encrypted message payload sent between clients.
///
/// This class validates the transport shape only. It does not encrypt,
/// decrypt, authenticate, or prove that [ciphertext] is cryptographically safe.
final class EncryptedEnvelope {
  EncryptedEnvelope({
    required this.protocolVersion,
    required this.messageId,
    required this.senderDeviceId,
    required this.recipientDeviceId,
    required this.ciphertext,
    this.header = const <String, Object?>{},
  }) {
    _validate();
  }

  factory EncryptedEnvelope.fromJson(Map<String, Object?> json) {
    final protocolVersion = json['protocol_version'];
    final messageId = json['message_id'];
    final senderDeviceId = json['sender_device_id'];
    final recipientDeviceId = json['recipient_device_id'];
    final ciphertext = json['ciphertext'];
    final header = json['header'];

    if (protocolVersion is! int ||
        messageId is! String ||
        senderDeviceId is! String ||
        recipientDeviceId is! String ||
        ciphertext is! String ||
        (header != null && header is! Map<String, Object?>)) {
      throw const CryptoException(
        CryptoErrorCode.invalidEnvelope,
        message: 'Envelope JSON has missing or invalid fields.',
      );
    }

    return EncryptedEnvelope(
      protocolVersion: protocolVersion,
      messageId: messageId,
      senderDeviceId: senderDeviceId,
      recipientDeviceId: recipientDeviceId,
      ciphertext: ciphertext,
      header: header == null
          ? const <String, Object?>{}
          : Map<String, Object?>.from(header as Map<String, Object?>),
    );
  }

  /// Decodes a JSON transport object. This does not decrypt its contents.
  factory EncryptedEnvelope.decodeJson(String source) {
    try {
      final decoded = jsonDecode(source);
      if (decoded is! Map<String, Object?>) {
        throw const CryptoException(
          CryptoErrorCode.invalidEnvelope,
          message: 'Envelope JSON must be an object.',
        );
      }
      return EncryptedEnvelope.fromJson(decoded);
    } on FormatException {
      throw const CryptoException(
        CryptoErrorCode.invalidEnvelope,
        message: 'Envelope JSON is malformed.',
      );
    }
  }

  static const int currentWireVersion = 1;
  static const int maxCiphertextBytes = 1024 * 1024;
  static const int maxDeviceIdLength = 128;
  static const int maxMessageIdLength = 128;

  final int protocolVersion;
  final String messageId;
  final String senderDeviceId;
  final String recipientDeviceId;

  /// Base64url-encoded ciphertext bytes. This package does not create them.
  final String ciphertext;

  /// Public, protocol-defined envelope metadata only. Never put secrets here.
  final Map<String, Object?> header;

  void _validate() {
    if (protocolVersion < 1) {
      throw const CryptoException(
        CryptoErrorCode.unsupportedProtocolVersion,
        message: 'Protocol version must be positive.',
      );
    }
    if (messageId.isEmpty || messageId.length > maxMessageIdLength) {
      throw const CryptoException(
        CryptoErrorCode.invalidEnvelope,
        message: 'Message ID is missing or too long.',
      );
    }
    if (!_validIdentifier(senderDeviceId) ||
        !_validIdentifier(recipientDeviceId)) {
      throw const CryptoException(
        CryptoErrorCode.invalidEnvelope,
        message: 'Device identifier is missing or invalid.',
      );
    }
    if (ciphertext.isEmpty) {
      throw const CryptoException(
        CryptoErrorCode.invalidEnvelope,
        message: 'Ciphertext must not be empty.',
      );
    }

    try {
      final bytes = base64Url.decode(base64Url.normalize(ciphertext));
      if (bytes.length > maxCiphertextBytes) {
        throw const CryptoException(
          CryptoErrorCode.invalidEnvelope,
          message: 'Ciphertext exceeds the allowed size.',
        );
      }
    } on FormatException {
      throw const CryptoException(
        CryptoErrorCode.invalidEnvelope,
        message: 'Ciphertext must be valid base64url.',
      );
    }

    if (header.length > 32) {
      throw const CryptoException(
        CryptoErrorCode.invalidEnvelope,
        message: 'Envelope header has too many fields.',
      );
    }
    for (final entry in header.entries) {
      if (entry.key.isEmpty || entry.key.length > 64) {
        throw const CryptoException(
          CryptoErrorCode.invalidEnvelope,
          message: 'Envelope header contains an invalid key.',
        );
      }
      if (entry.value is String && (entry.value! as String).length > 1024) {
        throw const CryptoException(
          CryptoErrorCode.invalidEnvelope,
          message: 'Envelope header value is too long.',
        );
      }
    }
  }

  bool _validIdentifier(String value) =>
      value.isNotEmpty &&
      value.length <= maxDeviceIdLength &&
      RegExp(r'^[A-Za-z0-9._:-]+$').hasMatch(value);

  Map<String, Object?> toJson() => <String, Object?>{
    'protocol_version': protocolVersion,
    'message_id': messageId,
    'sender_device_id': senderDeviceId,
    'recipient_device_id': recipientDeviceId,
    'ciphertext': ciphertext,
    'header': header,
  };

  /// Encodes the transport object as JSON. This does not encrypt its contents.
  String encodeJson() => jsonEncode(toJson());
}
