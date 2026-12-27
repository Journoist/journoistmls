import 'dart:convert';

import 'package:journoist_crypto/journoist_crypto.dart';
import 'package:test/test.dart';

void main() {
  EncryptedEnvelope makeEnvelope() => EncryptedEnvelope(
    protocolVersion: 1,
    messageId: 'msg-001',
    senderDeviceId: 'device-a',
    recipientDeviceId: 'device-b',
    ciphertext: base64Url.encode(<int>[1, 2, 3, 4]),
    header: const <String, Object?>{'kind': 'opaque'},
  );

  group('EncryptedEnvelope', () {
    test('round-trips JSON without changing the wire field names', () {
      final original = makeEnvelope();
      final decoded = EncryptedEnvelope.decodeJson(original.encodeJson());

      expect(decoded.toJson(), original.toJson());
      expect(decoded.toJson().containsKey('message_id'), isTrue);
      expect(decoded.toJson().containsKey('ciphertext'), isTrue);
    });

    test('rejects invalid base64url ciphertext', () {
      expect(
        () => EncryptedEnvelope(
          protocolVersion: 1,
          messageId: 'msg',
          senderDeviceId: 'device-a',
          recipientDeviceId: 'device-b',
          ciphertext: 'not valid*base64',
        ),
        throwsA(isA<CryptoException>()),
      );
    });

    test('rejects missing identifiers', () {
      expect(
        () => EncryptedEnvelope(
          protocolVersion: 1,
          messageId: '',
          senderDeviceId: 'device-a',
          recipientDeviceId: 'device-b',
          ciphertext: base64Url.encode(<int>[1]),
        ),
        throwsA(isA<CryptoException>()),
      );
    });

    test('rejects unsupported non-positive protocol versions', () {
      expect(
        () => EncryptedEnvelope(
          protocolVersion: 0,
          messageId: 'msg',
          senderDeviceId: 'device-a',
          recipientDeviceId: 'device-b',
          ciphertext: base64Url.encode(<int>[1]),
        ),
        throwsA(isA<CryptoException>()),
      );
    });

    test('rejects malformed JSON', () {
      expect(
        () => EncryptedEnvelope.decodeJson('{bad'),
        throwsA(isA<CryptoException>()),
      );
    });

    test('JSON encoding is transport serialization, not encryption', () {
      final envelope = makeEnvelope();
      expect(jsonDecode(envelope.encodeJson()), isA<Map<String, dynamic>>());
    });
  });
}
