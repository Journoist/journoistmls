import 'dart:convert';

import 'package:journoist_crypto/journoist_crypto.dart';
import 'package:test/test.dart';

void main() {
  PublicKeyBundle makeBundle() => PublicKeyBundle(
    userId: 'user-1',
    deviceId: 'device-1',
    identityKey: base64Url.encode(<int>[1, 2]),
    signedPreKeyId: 'spk-1',
    signedPreKey: base64Url.encode(<int>[3, 4]),
    signedPreKeySignature: base64Url.encode(<int>[5, 6]),
    oneTimePreKeyId: 'opk-1',
    oneTimePreKey: base64Url.encode(<int>[7, 8]),
  );

  group('PublicKeyBundle', () {
    test('round-trips public fields including one-time prekey ID', () {
      final original = makeBundle();
      final decoded = PublicKeyBundle.fromJson(original.toJson());

      expect(decoded.toJson(), original.toJson());
      expect(decoded.oneTimePreKeyId, 'opk-1');
    });

    test('rejects one-time prekey without matching ID', () {
      expect(
        () => PublicKeyBundle(
          userId: 'user-1',
          deviceId: 'device-1',
          identityKey: base64Url.encode(<int>[1]),
          signedPreKeyId: 'spk-1',
          signedPreKey: base64Url.encode(<int>[2]),
          signedPreKeySignature: base64Url.encode(<int>[3]),
          oneTimePreKey: base64Url.encode(<int>[4]),
        ),
        throwsA(isA<CryptoException>()),
      );
    });

    test('rejects malformed public key encoding', () {
      expect(
        () => PublicKeyBundle(
          userId: 'user-1',
          deviceId: 'device-1',
          identityKey: 'bad*key',
          signedPreKeyId: 'spk-1',
          signedPreKey: base64Url.encode(<int>[2]),
          signedPreKeySignature: base64Url.encode(<int>[3]),
        ),
        throwsA(isA<CryptoException>()),
      );
    });
  });
}
