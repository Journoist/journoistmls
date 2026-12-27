import 'package:journoist_crypto/journoist_crypto.dart';
import 'package:test/test.dart';

void main() {
  group('RecipientKeyBundle', () {
    test('round-trips public key material', () {
      const bundle = RecipientKeyBundle(
        userId: 'user-1',
        deviceId: 'device-1',
        identityKey: 'identity-public',
        signedPreKey: 'signed-public',
        signedPreKeySignature: 'signature',
        oneTimePreKey: 'one-time-public',
        oneTimePreKeyId: 'otk-1',
        keyId: 'key-1',
      );

      final restored = RecipientKeyBundle.fromJson(bundle.toJson());

      expect(restored.userId, bundle.userId);
      expect(restored.deviceId, bundle.deviceId);
      expect(restored.identityKey, bundle.identityKey);
      expect(restored.signedPreKey, bundle.signedPreKey);
      expect(restored.signedPreKeySignature, bundle.signedPreKeySignature);
      expect(restored.oneTimePreKey, bundle.oneTimePreKey);
      expect(restored.oneTimePreKeyId, bundle.oneTimePreKeyId);
      expect(restored.keyId, bundle.keyId);
    });

    test('rejects an incomplete optional one-time prekey pair', () {
      expect(
        () => RecipientKeyBundle.fromJson({
          'user_id': 'user-1',
          'device_id': 'device-1',
          'identity_key': 'identity-public',
          'signed_prekey': 'signed-public',
          'signed_prekey_signature': 'signature',
          'one_time_prekey': 'one-time-public',
          'key_id': 'key-1',
        }),
        throwsFormatException,
      );
    });

    test('rejects missing public key fields', () {
      expect(
        () => RecipientKeyBundle.fromJson({
          'user_id': 'user-1',
          'device_id': 'device-1',
          'identity_key': 'identity-public',
          'signed_prekey': 'signed-public',
          'key_id': 'key-1',
        }),
        throwsFormatException,
      );
    });
  });

  group('EncryptedMessageEnvelope', () {
    test('round-trips opaque envelope without adding plaintext fields', () {
      const envelope = EncryptedMessageEnvelope(
        protocolVersion: 1,
        ciphertext: 'opaque-ciphertext',
        senderDeviceId: 'sender-device',
        recipientDeviceId: 'recipient-device',
        keyId: 'key-1',
        header: {'sequence': 7},
      );

      final json = envelope.toJson();
      final restored = EncryptedMessageEnvelope.fromJson(json);

      expect(restored.protocolVersion, envelope.protocolVersion);
      expect(restored.ciphertext, envelope.ciphertext);
      expect(restored.senderDeviceId, envelope.senderDeviceId);
      expect(restored.recipientDeviceId, envelope.recipientDeviceId);
      expect(restored.keyId, envelope.keyId);
      expect(restored.header, envelope.header);
      expect(json.containsKey('plaintext'), isFalse);
      expect(json.containsKey('body'), isFalse);
    });

    test('rejects empty ciphertext and invalid protocol versions', () {
      expect(
        () => EncryptedMessageEnvelope.fromJson({
          'protocol_version': 1,
          'ciphertext': '',
          'sender_device_id': 'sender-device',
          'recipient_device_id': 'recipient-device',
          'key_id': 'key-1',
        }),
        throwsFormatException,
      );
      expect(
        () => EncryptedMessageEnvelope.fromJson({
          'protocol_version': 0,
          'ciphertext': 'opaque-ciphertext',
          'sender_device_id': 'sender-device',
          'recipient_device_id': 'recipient-device',
          'key_id': 'key-1',
        }),
        throwsFormatException,
      );
    });

    test('rejects non-object headers', () {
      expect(
        () => EncryptedMessageEnvelope.fromJson({
          'protocol_version': 1,
          'ciphertext': 'opaque-ciphertext',
          'sender_device_id': 'sender-device',
          'recipient_device_id': 'recipient-device',
          'key_id': 'key-1',
          'header': 'not-an-object',
        }),
        throwsFormatException,
      );
    });
  });
}
