import 'dart:typed_data';

import 'package:journoist_crypto/journoist_crypto.dart';
import 'package:test/test.dart';

void main() {
  Uint8List testKey(int seed) =>
      Uint8List.fromList(List<int>.generate(32, (i) => (seed + i) & 0xff));

  test('rejects invalid storage encryption key length', () async {
    await expectLater(
      () => MlsProtocolEngine.open(
        dbPath: ':memory:',
        encryptionKey: Uint8List(16),
      ),
      throwsA(
        isA<CryptoException>().having(
          (e) => e.code,
          'code',
          CryptoErrorCode.invalidInput,
        ),
      ),
    );
  });

  test('two devices exchange encrypted envelopes via MLS group', () async {
    final aliceEngine = await MlsProtocolEngine.open(
      dbPath: ':memory:',
      encryptionKey: testKey(1),
    );
    final bobEngine = await MlsProtocolEngine.open(
      dbPath: ':memory:',
      encryptionKey: testKey(2),
    );

    try {
      final aliceId = MlsIdentity.generate(identity: 'alice:device-1');
      final bobId = MlsIdentity.generate(identity: 'bob:device-1');

      final bobKeyPackage = await bobEngine.createKeyPackage(identity: bobId);
      final groupId = await aliceEngine.createGroup(identity: aliceId);
      final addResult = await aliceEngine.addMembers(
        groupId: groupId,
        identity: aliceId,
        keyPackages: [bobKeyPackage],
      );

      final bobGroupId = await bobEngine.joinFromWelcome(
        identity: bobId,
        welcomeBytes: addResult.welcome,
      );
      expect(bobGroupId, equals(groupId));

      final aliceSecurity = await aliceEngine.groupSecurity(groupId);
      final bobSecurity = await bobEngine.groupSecurity(bobGroupId);
      expect(aliceSecurity.authenticator, bobSecurity.authenticator);
      expect(
        aliceSecurity.members.map((member) => member.credential),
        unorderedEquals(['alice:device-1', 'bob:device-1']),
      );
      for (final aliceMember in aliceSecurity.members) {
        final bobMember = bobSecurity.members.singleWhere(
          (member) => member.credential == aliceMember.credential,
        );
        expect(aliceMember.signingKey, bobMember.signingKey);
      }

      final outbound = await aliceEngine.encryptEnvelope(
        groupId: groupId,
        identity: aliceId,
        messageId: 'msg-1',
        senderDeviceId: 'alice-dev-1',
        recipientDeviceId: 'bob-dev-1',
        plaintext: 'Hello Bob via OpenMLS',
      );

      final decryptedByBob = await bobEngine.decryptEnvelope(
        groupId: bobGroupId,
        envelope: outbound,
      );
      expect(decryptedByBob, equals('Hello Bob via OpenMLS'));

      final reply = await bobEngine.encryptEnvelope(
        groupId: bobGroupId,
        identity: bobId,
        messageId: 'msg-2',
        senderDeviceId: 'bob-dev-1',
        recipientDeviceId: 'alice-dev-1',
        plaintext: 'Hello Alice',
      );

      final decryptedByAlice = await aliceEngine.decryptEnvelope(
        groupId: groupId,
        envelope: reply,
      );
      expect(decryptedByAlice, equals('Hello Alice'));
    } finally {
      await aliceEngine.close();
      await bobEngine.close();
    }
  });
}
