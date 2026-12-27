import 'package:journoist_crypto/journoist_crypto.dart';
import 'package:test/test.dart';

void main() {
  group('RecipientKeyBundle', () {
    const bundle = RecipientKeyBundle(
      userId: 'user-1',
      deviceId: 'device-1',
      identityKey: 'public-identity-key',
      signedPreKey: 'public-signed-prekey',
      signedPreKeySignature: 'signature',
      oneTimePreKey: 'public-one-time-prekey',
      oneTimePreKeyId: 'otk-1',
      keyId: 'key-1',
    );

    test('serializes public key material only', () {
      final json = bundle.toJson();
      expect(json['user_id'], 'user-1');
      expect(json['identity_key'], 'public-identity-key');
      expect(json.containsKey('private_key'), isFalse);
      expect(json.containsKey('session_key'), isFalse);
      expect(json.containsKey('plaintext'), isFalse);
    });

    test('round trips a valid public key bundle', () {
      final decoded = RecipientKeyBundle.fromJson(bundle.toJson());
      expect(decoded.userId, bundle.userId);
      expect(decoded.deviceId, bundle.deviceId);
      expect(decoded.identityKey, bundle.identityKey);
      expect(decoded.signedPreKey, bundle.signedPreKey);
      expect(decoded.signedPreKeySignature, bundle.signedPreKeySignature);
      expect(decoded.oneTimePreKey, bundle.oneTimePreKey);
      expect(decoded.oneTimePreKeyId, bundle.oneTimePreKeyId);
      expect(decoded.keyId, bundle.keyId);
    });

    test('allows an absent optional one-time prekey', () {
      final json = bundle.toJson()
        ..remove('one_time_prekey')
        ..remove('one_time_prekey_id');
      final decoded = RecipientKeyBundle.fromJson(json);
      expect(decoded.oneTimePreKey, isNull);
      expect(decoded.oneTimePreKeyId, isNull);
    });

    test('rejects missing or malformed required public fields', () {
      expect(
        () => RecipientKeyBundle.fromJson({'user_id': 'user-1'}),
        throwsFormatException,
      );
      expect(
        () => RecipientKeyBundle.fromJson({
          ...bundle.toJson(),
          'identity_key': ' ',
        }),
        throwsFormatException,
      );
      expect(
        () => RecipientKeyBundle.fromJson({
          ...bundle.toJson(),
          'one_time_prekey': 123,
        }),
        throwsFormatException,
      );
      expect(
        () => RecipientKeyBundle.fromJson({
          ...bundle.toJson(),
          'one_time_prekey_id': null,
        }),
        throwsFormatException,
      );
    });
  });

  group('EncryptedMessageEnvelope', () {
    const envelope = EncryptedMessageEnvelope(
      protocolVersion: 1,
      ciphertext: 'ciphertext-not-plaintext',
      senderDeviceId: 'sender-device',
      recipientDeviceId: 'recipient-device',
      keyId: 'key-1',
      header: {'ratchet': 'opaque-header'},
    );

    test('serializes only opaque encrypted fields', () {
      final json = envelope.toJson();
      expect(json['ciphertext'], 'ciphertext-not-plaintext');
      expect(json.containsKey('plaintext'), isFalse);
      expect(json.containsKey('message'), isFalse);
      expect(json['protocol_version'], 1);
    });

    test('round trips a valid envelope', () {
      final decoded = EncryptedMessageEnvelope.fromJson(envelope.toJson());
      expect(decoded.protocolVersion, envelope.protocolVersion);
      expect(decoded.ciphertext, envelope.ciphertext);
      expect(decoded.senderDeviceId, envelope.senderDeviceId);
      expect(decoded.recipientDeviceId, envelope.recipientDeviceId);
      expect(decoded.keyId, envelope.keyId);
      expect(decoded.header, envelope.header);
    });

    test('rejects incomplete or malformed envelopes', () {
      expect(
        () => EncryptedMessageEnvelope.fromJson({'ciphertext': 'x'}),
        throwsFormatException,
      );
      expect(
        () => EncryptedMessageEnvelope.fromJson({
          ...envelope.toJson(),
          'protocol_version': 0,
        }),
        throwsFormatException,
      );
      expect(
        () => EncryptedMessageEnvelope.fromJson({
          ...envelope.toJson(),
          'ciphertext': '',
        }),
        throwsFormatException,
      );
      expect(
        () => EncryptedMessageEnvelope.fromJson({
          ...envelope.toJson(),
          'header': 'not-a-map',
        }),
        throwsFormatException,
      );
    });
  });
}
