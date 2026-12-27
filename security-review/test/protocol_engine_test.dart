import 'dart:convert';

import 'package:journoist_crypto/journoist_crypto.dart';
import 'package:test/test.dart';

void main() {
  const engine = UnavailableProtocolEngine();

  final recipient = PublicKeyBundle(
    userId: 'user-2',
    deviceId: 'device-2',
    identityKey: base64Url.encode(<int>[1]),
    signedPreKeyId: 'spk-2',
    signedPreKey: base64Url.encode(<int>[2]),
    signedPreKeySignature: base64Url.encode(<int>[3]),
  );

  test('advertises that no protocol is selected', () {
    expect(engine.protocolId, 'unselected');
  });

  test('does not silently pretend to establish a session', () async {
    await expectLater(
      engine.establishSession(recipient),
      throwsA(
        isA<CryptoException>().having(
          (error) => error.code,
          'code',
          CryptoErrorCode.notImplemented,
        ),
      ),
    );
  });

  test('does not encrypt by falling back to plaintext', () async {
    await expectLater(
      engine.encrypt(
        sessionId: 'session-1',
        messageId: 'message-1',
        senderDeviceId: 'device-1',
        recipientDeviceId: 'device-2',
        plaintext: 'secret test message',
      ),
      throwsA(isA<CryptoException>()),
    );
  });

  test('does not decrypt when no protocol is selected', () async {
    final envelope = EncryptedEnvelope(
      protocolVersion: 1,
      messageId: 'message-1',
      senderDeviceId: 'device-1',
      recipientDeviceId: 'device-2',
      ciphertext: base64Url.encode(<int>[9, 8, 7]),
    );

    await expectLater(
      engine.decrypt(sessionId: 'session-1', envelope: envelope),
      throwsA(isA<CryptoException>()),
    );
  });
}
