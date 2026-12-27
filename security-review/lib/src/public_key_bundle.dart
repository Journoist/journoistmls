import 'dart:convert';

import 'crypto_error.dart';

/// Public key material advertised by a recipient device.
///
/// All fields are public values. Private identity keys, private prekeys, and
/// session secrets must never be represented by this type.
final class PublicKeyBundle {
  PublicKeyBundle({
    required this.userId,
    required this.deviceId,
    required this.identityKey,
    required this.signedPreKeyId,
    required this.signedPreKey,
    required this.signedPreKeySignature,
    this.oneTimePreKeyId,
    this.oneTimePreKey,
    this.protocol = 'unselected',
  }) {
    _validate();
  }

  factory PublicKeyBundle.fromJson(Map<String, Object?> json) {
    String requiredString(String key) {
      final value = json[key];
      if (value is! String) {
        throw CryptoException(
          CryptoErrorCode.invalidKeyBundle,
          message: 'Key bundle field "$key" is missing or invalid.',
        );
      }
      return value;
    }

    String? optionalString(String key) {
      final value = json[key];
      if (value == null) return null;
      if (value is! String) {
        throw CryptoException(
          CryptoErrorCode.invalidKeyBundle,
          message: 'Key bundle field "$key" is invalid.',
        );
      }
      return value;
    }

    return PublicKeyBundle(
      userId: requiredString('user_id'),
      deviceId: requiredString('device_id'),
      protocol: json['protocol'] is String
          ? json['protocol']! as String
          : 'unselected',
      identityKey: requiredString('identity_key'),
      signedPreKeyId: requiredString('signed_prekey_id'),
      signedPreKey: requiredString('signed_prekey'),
      signedPreKeySignature: requiredString('signed_prekey_signature'),
      oneTimePreKeyId: optionalString('one_time_prekey_id'),
      oneTimePreKey: optionalString('one_time_prekey'),
    );
  }

  final String userId;
  final String deviceId;
  final String identityKey;
  final String signedPreKeyId;
  final String signedPreKey;
  final String signedPreKeySignature;
  final String? oneTimePreKeyId;
  final String? oneTimePreKey;
  final String protocol;

  void _validate() {
    if (userId.isEmpty || deviceId.isEmpty || protocol.isEmpty) {
      throw const CryptoException(
        CryptoErrorCode.invalidKeyBundle,
        message: 'User, device, and protocol identifiers are required.',
      );
    }
    _validateEncoded('identity key', identityKey);
    _validateEncoded('signed prekey', signedPreKey);
    _validateEncoded('signed prekey signature', signedPreKeySignature);

    if (signedPreKeyId.isEmpty) {
      throw const CryptoException(
        CryptoErrorCode.invalidKeyBundle,
        message: 'Signed prekey ID is required.',
      );
    }

    if ((oneTimePreKeyId == null) != (oneTimePreKey == null)) {
      throw const CryptoException(
        CryptoErrorCode.invalidKeyBundle,
        message: 'One-time prekey ID and value must be supplied together.',
      );
    }
    if (oneTimePreKey != null) {
      if (oneTimePreKeyId!.isEmpty) {
        throw const CryptoException(
          CryptoErrorCode.invalidKeyBundle,
          message: 'One-time prekey ID must not be empty.',
        );
      }
      _validateEncoded('one-time prekey', oneTimePreKey!);
    }
  }

  void _validateEncoded(String label, String value) {
    if (value.isEmpty || value.length > 8192) {
      throw CryptoException(
        CryptoErrorCode.invalidKeyBundle,
        message: '$label is missing or too large.',
      );
    }
    try {
      base64Url.decode(base64Url.normalize(value));
    } on FormatException {
      throw CryptoException(
        CryptoErrorCode.invalidKeyBundle,
        message: '$label must be valid base64url.',
      );
    }
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'user_id': userId,
    'device_id': deviceId,
    'protocol': protocol,
    'identity_key': identityKey,
    'signed_prekey_id': signedPreKeyId,
    'signed_prekey': signedPreKey,
    'signed_prekey_signature': signedPreKeySignature,
    if (oneTimePreKeyId != null) 'one_time_prekey_id': oneTimePreKeyId,
    if (oneTimePreKey != null) 'one_time_prekey': oneTimePreKey,
  };
}
