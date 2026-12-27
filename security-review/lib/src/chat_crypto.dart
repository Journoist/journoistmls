/// Cryptographic boundary for Journoist private messaging.
///
/// This is an interface only. Do not implement custom cryptography here.
/// A concrete implementation must be selected after protocol, security,
/// Android/iOS compatibility and licence review. Until then, chat must not
/// send plaintext to the relay or claim that messages are end-to-end
/// encrypted.
abstract interface class ChatCrypto {
  /// Loads or creates this installation's protocol identity securely.
  Future<void> initialize();

  /// Encrypts [plaintext] for a verified recipient key bundle.
  ///
  /// Implementations must fail closed if the recipient identity cannot be
  /// verified or if the protocol session cannot be established.
  Future<EncryptedMessageEnvelope> encrypt({
    required String conversationId,
    required String plaintext,
    required RecipientKeyBundle recipient,
  });

  /// Decrypts an envelope locally. Authentication/decryption failures must
  /// be surfaced; implementations must never return ciphertext as plaintext.
  Future<String> decrypt(EncryptedMessageEnvelope envelope);

  /// Returns a stable, user-verifiable fingerprint for the remote identity.
  Future<String> identityFingerprint(RecipientKeyBundle recipient);

  /// Releases in-memory cryptographic state when appropriate.
  Future<void> dispose();
}

/// Public key material published through the relay.
///
/// This model must contain public keys only. Private keys and ratchet/session
/// secrets must never be represented by this API model.
class RecipientKeyBundle {
  const RecipientKeyBundle({
    required this.userId,
    required this.deviceId,
    required this.identityKey,
    required this.signedPreKey,
    required this.signedPreKeySignature,
    this.oneTimePreKey,
    this.oneTimePreKeyId,
    required this.keyId,
  });

  factory RecipientKeyBundle.fromJson(Map<String, dynamic> json) {
    String requiredString(String field) {
      final value = json[field];
      if (value is! String || value.trim().isEmpty) {
        throw FormatException('Invalid recipient key bundle: $field.');
      }
      return value;
    }

    final oneTimePreKey = json['one_time_prekey'];
    if (oneTimePreKey != null &&
        (oneTimePreKey is! String || oneTimePreKey.trim().isEmpty)) {
      throw const FormatException(
        'Invalid recipient key bundle: one_time_prekey.',
      );
    }
    final oneTimePreKeyId = json['one_time_prekey_id'];
    if ((oneTimePreKey == null) != (oneTimePreKeyId == null) ||
        (oneTimePreKeyId != null &&
            (oneTimePreKeyId is! String || oneTimePreKeyId.trim().isEmpty))) {
      throw const FormatException(
        'Invalid recipient key bundle: one_time_prekey_id.',
      );
    }

    return RecipientKeyBundle(
      userId: requiredString('user_id'),
      deviceId: requiredString('device_id'),
      identityKey: requiredString('identity_key'),
      signedPreKey: requiredString('signed_prekey'),
      signedPreKeySignature: requiredString('signed_prekey_signature'),
      oneTimePreKey: oneTimePreKey as String?,
      oneTimePreKeyId: oneTimePreKeyId as String?,
      keyId: requiredString('key_id'),
    );
  }

  final String userId;
  final String deviceId;
  final String identityKey;
  final String signedPreKey;
  final String signedPreKeySignature;
  final String? oneTimePreKey;
  final String? oneTimePreKeyId;
  final String keyId;

  Map<String, dynamic> toJson() => {
    'user_id': userId,
    'device_id': deviceId,
    'identity_key': identityKey,
    'signed_prekey': signedPreKey,
    'signed_prekey_signature': signedPreKeySignature,
    if (oneTimePreKey != null) 'one_time_prekey': oneTimePreKey,
    if (oneTimePreKeyId != null) 'one_time_prekey_id': oneTimePreKeyId,
    'key_id': keyId,
  };
}

/// Opaque encrypted message envelope exchanged through the relay.
///
/// This deliberately has no plaintext field and contains no decryption key.
class EncryptedMessageEnvelope {
  const EncryptedMessageEnvelope({
    required this.protocolVersion,
    required this.ciphertext,
    required this.senderDeviceId,
    required this.recipientDeviceId,
    required this.keyId,
    this.header,
  });

  factory EncryptedMessageEnvelope.fromJson(Map<String, dynamic> json) {
    final protocolVersion = json['protocol_version'];
    final ciphertext = json['ciphertext'];
    final senderDeviceId = json['sender_device_id'];
    final recipientDeviceId = json['recipient_device_id'];
    final keyId = json['key_id'];

    if (protocolVersion is! int ||
        protocolVersion < 1 ||
        ciphertext is! String ||
        ciphertext.isEmpty ||
        senderDeviceId is! String ||
        senderDeviceId.isEmpty ||
        recipientDeviceId is! String ||
        recipientDeviceId.isEmpty ||
        keyId is! String ||
        keyId.isEmpty) {
      throw const FormatException('Invalid encrypted message envelope.');
    }

    final rawHeader = json['header'];
    if (rawHeader != null && rawHeader is! Map) {
      throw const FormatException('Invalid encrypted message header.');
    }

    return EncryptedMessageEnvelope(
      protocolVersion: protocolVersion,
      ciphertext: ciphertext,
      senderDeviceId: senderDeviceId,
      recipientDeviceId: recipientDeviceId,
      keyId: keyId,
      header: rawHeader == null
          ? null
          : Map<String, dynamic>.from(rawHeader as Map),
    );
  }

  final int protocolVersion;
  final String ciphertext;
  final String senderDeviceId;
  final String recipientDeviceId;
  final String keyId;
  final Map<String, dynamic>? header;

  Map<String, dynamic> toJson() => {
    'protocol_version': protocolVersion,
    'ciphertext': ciphertext,
    'sender_device_id': senderDeviceId,
    'recipient_device_id': recipientDeviceId,
    'key_id': keyId,
    if (header != null) 'header': header,
  };
}
