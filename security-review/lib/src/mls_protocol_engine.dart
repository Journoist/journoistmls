import 'dart:convert';
import 'dart:typed_data';

import 'package:openmls/openmls.dart';

import 'crypto_error.dart';
import 'encrypted_envelope.dart';

/// Holds serialized MLS signing credentials for a single Journoist device.
final class MlsIdentity {
  MlsIdentity({
    required this.credentialIdentity,
    required this.signerBytes,
    required this.signerPublicKey,
  });

  final Uint8List credentialIdentity;
  final Uint8List signerBytes;
  final Uint8List signerPublicKey;

  static MlsIdentity generate({
    required String identity,
    MlsCiphersuite ciphersuite =
        MlsCiphersuite.mls128DhkemX25519Aes128GcmSha256Ed25519,
  }) {
    if (identity.trim().isEmpty) {
      throw CryptoException(
        CryptoErrorCode.invalidInput,
        message: 'MLS credential identity cannot be empty.',
      );
    }
    final keyPair = MlsSignatureKeyPair.generate(ciphersuite: ciphersuite);
    final publicKey = Uint8List.fromList(keyPair.publicKey());
    final signer = Uint8List.fromList(
      serializeSigner(
        ciphersuite: ciphersuite,
        privateKey: keyPair.privateKey(),
        publicKey: publicKey,
      ),
    );
    return MlsIdentity(
      credentialIdentity: Uint8List.fromList(utf8.encode(identity)),
      signerBytes: signer,
      signerPublicKey: publicKey,
    );
  }
}

/// RFC 9420 MLS protocol engine backed by OpenMLS and SQLCipher storage.
final class MlsProtocolEngine {
  MlsProtocolEngine._(this._engine, this.ciphersuite);

  static const String mlsProtocolId = 'mls-rfc9420-v1';
  static bool _initialized = false;

  static Future<void> ensureInitialized() async {
    if (_initialized) return;
    await Openmls.init();
    _initialized = true;
  }

  static const int classicalCiphersuiteId = 0x0001;

  final MlsEngine _engine;
  final MlsCiphersuite ciphersuite;

  static MlsCapabilities classicalCapabilities() {
    return MlsCapabilities(
      versions: Uint16List.fromList([1]),
      ciphersuites: Uint16List.fromList([classicalCiphersuiteId]),
      extensions: Uint16List(0),
      proposals: Uint16List(0),
      credentials: Uint16List.fromList([1]),
    );
  }

  static Future<MlsProtocolEngine> open({
    required String dbPath,
    required Uint8List encryptionKey,
    MlsCiphersuite ciphersuite =
        MlsCiphersuite.mls128DhkemX25519Aes128GcmSha256Ed25519,
  }) async {
    if (dbPath.trim().isEmpty) {
      throw CryptoException(
        CryptoErrorCode.invalidInput,
        message: 'Database path cannot be empty.',
      );
    }
    if (encryptionKey.length != 32) {
      throw CryptoException(
        CryptoErrorCode.invalidInput,
        message: 'MLS storage encryption key must be 32 bytes.',
      );
    }
    try {
      await ensureInitialized();
      final engine = await MlsEngine.create(
        dbPath: dbPath,
        encryptionKey: encryptionKey,
      );
      return MlsProtocolEngine._(engine, ciphersuite);
    } catch (error) {
      throw CryptoException(
        CryptoErrorCode.storageFailure,
        message: 'Failed to initialize MLS engine: $error',
      );
    }
  }

  MlsGroupConfig _defaultGroupConfig() {
    return MlsGroupConfig.defaultConfig(ciphersuite: ciphersuite);
  }

  Future<Uint8List> createKeyPackage({
    required MlsIdentity identity,
    BigInt? lifetimeSeconds,
    bool lastResort = false,
  }) async {
    try {
      final result = await _engine.createKeyPackageWithOptions(
        ciphersuite: ciphersuite,
        signerBytes: identity.signerBytes,
        credentialIdentity: identity.credentialIdentity,
        signerPublicKey: identity.signerPublicKey,
        options: KeyPackageOptions(
          lifetimeSeconds: lifetimeSeconds,
          lastResort: lastResort,
          capabilities: classicalCapabilities(),
        ),
      );
      return result.keyPackageBytes;
    } catch (error) {
      throw CryptoException(
        CryptoErrorCode.protocolFailure,
        message: 'Failed to create MLS KeyPackage: $error',
      );
    }
  }

  Future<Uint8List> createGroup({
    required MlsIdentity identity,
    Uint8List? groupId,
  }) async {
    try {
      final result = await _engine.createGroupWithBuilder(
        config: _defaultGroupConfig(),
        signerBytes: identity.signerBytes,
        credentialIdentity: identity.credentialIdentity,
        signerPublicKey: identity.signerPublicKey,
        groupId: groupId,
        capabilities: classicalCapabilities(),
      );
      return result.groupId;
    } catch (error) {
      throw CryptoException(
        CryptoErrorCode.protocolFailure,
        message: 'Failed to create MLS group: $error',
      );
    }
  }

  Future<AddMembersResult> addMembers({
    required Uint8List groupId,
    required MlsIdentity identity,
    required List<Uint8List> keyPackages,
  }) async {
    if (keyPackages.isEmpty) {
      throw CryptoException(
        CryptoErrorCode.invalidInput,
        message: 'At least one KeyPackage is required to add members.',
      );
    }
    try {
      return await _engine.addMembers(
        groupIdBytes: groupId,
        signerBytes: identity.signerBytes,
        keyPackagesBytes: keyPackages,
      );
    } catch (error) {
      throw CryptoException(
        CryptoErrorCode.protocolFailure,
        message: 'Failed to add MLS members: $error',
      );
    }
  }

  Future<Uint8List> joinFromWelcome({
    required MlsIdentity identity,
    required Uint8List welcomeBytes,
    Uint8List? ratchetTreeBytes,
  }) async {
    try {
      final result = await _engine.joinGroupFromWelcome(
        config: _defaultGroupConfig(),
        welcomeBytes: welcomeBytes,
        ratchetTreeBytes: ratchetTreeBytes,
        signerBytes: identity.signerBytes,
      );
      return result.groupId;
    } catch (error) {
      throw CryptoException(
        CryptoErrorCode.protocolFailure,
        message: 'Failed to join MLS group from Welcome: $error',
      );
    }
  }

  Future<bool> hasGroup(Uint8List groupId) async {
    try {
      await _engine.groupEpoch(groupIdBytes: groupId);
      return true;
    } catch (error) {
      if (error.toString().contains('No group found in storage')) return false;
      rethrow;
    }
  }

  Future<CommitResult> removeMembers({
    required Uint8List groupId,
    required MlsIdentity identity,
    required List<int> memberIndices,
  }) async {
    try {
      return await _engine.removeMembers(
        groupIdBytes: groupId,
        signerBytes: identity.signerBytes,
        memberIndices: memberIndices,
      );
    } catch (error) {
      throw CryptoException(
        CryptoErrorCode.protocolFailure,
        message: 'Failed to remove MLS members: $error',
      );
    }
  }

  Future<CommitResult> selfUpdate({
    required Uint8List groupId,
    required MlsIdentity identity,
  }) async {
    try {
      return await _engine.selfUpdate(
        groupIdBytes: groupId,
        signerBytes: identity.signerBytes,
      );
    } catch (error) {
      throw CryptoException(
        CryptoErrorCode.protocolFailure,
        message: 'Failed to self-update MLS leaf: $error',
      );
    }
  }

  Future<Uint8List> encryptMessage({
    required Uint8List groupId,
    required MlsIdentity identity,
    required Uint8List plaintext,
    Uint8List? aad,
  }) async {
    try {
      final result = await _engine.createMessage(
        groupIdBytes: groupId,
        signerBytes: identity.signerBytes,
        message: plaintext,
        aad: aad,
      );
      return result.ciphertext;
    } catch (error) {
      throw CryptoException(
        CryptoErrorCode.protocolFailure,
        message: 'Failed to encrypt MLS message: $error',
      );
    }
  }

  Future<EncryptedEnvelope> encryptEnvelope({
    required Uint8List groupId,
    required MlsIdentity identity,
    required String messageId,
    required String senderDeviceId,
    required String recipientDeviceId,
    required String plaintext,
    Uint8List? aad,
  }) async {
    final ciphertextBytes = await encryptMessage(
      groupId: groupId,
      identity: identity,
      plaintext: Uint8List.fromList(utf8.encode(plaintext)),
      aad: aad,
    );
    final epoch = await groupEpoch(groupId);
    return EncryptedEnvelope(
      protocolVersion: EncryptedEnvelope.currentWireVersion,
      messageId: messageId,
      senderDeviceId: senderDeviceId,
      recipientDeviceId: recipientDeviceId,
      ciphertext: base64Encode(ciphertextBytes),
      header: <String, Object?>{
        'protocol': mlsProtocolId,
        'groupId': base64Encode(groupId),
        'epoch': epoch.toString(),
      },
    );
  }

  Future<ProcessedMessageResult> processMessage({
    required Uint8List groupId,
    required Uint8List messageBytes,
  }) async {
    try {
      return await _engine.processMessage(
        groupIdBytes: groupId,
        messageBytes: messageBytes,
      );
    } catch (error) {
      throw CryptoException(
        CryptoErrorCode.authenticationFailed,
        message: 'Failed to process MLS message: $error',
      );
    }
  }

  Future<String> decryptEnvelope({
    required Uint8List groupId,
    required EncryptedEnvelope envelope,
  }) async {
    if (envelope.protocolVersion != EncryptedEnvelope.currentWireVersion) {
      throw CryptoException(
        CryptoErrorCode.unsupportedProtocolVersion,
        message:
            'Unsupported envelope protocol version: ${envelope.protocolVersion}',
      );
    }
    final Uint8List rawBytes;
    try {
      rawBytes = base64Decode(envelope.ciphertext);
    } catch (_) {
      throw CryptoException(
        CryptoErrorCode.invalidEnvelope,
        message: 'Envelope ciphertext is not valid base64.',
      );
    }
    final processed = await processMessage(
      groupId: groupId,
      messageBytes: rawBytes,
    );
    final appBytes = processed.applicationMessage;
    if (appBytes == null) {
      throw CryptoException(
        CryptoErrorCode.invalidEnvelope,
        message: 'MLS message did not contain application plaintext.',
      );
    }
    return utf8.decode(appBytes);
  }

  Future<
    ({
      List<({String credential, Uint8List signingKey})> members,
      Uint8List authenticator,
    })
  >
  groupSecurity(Uint8List groupId) async {
    if (!await groupIsActive(groupId)) {
      throw CryptoException(
        CryptoErrorCode.sessionNotFound,
        message: 'The MLS group is inactive.',
      );
    }
    final members = await _engine.groupMembers(groupIdBytes: groupId);
    final authenticator = await _engine.groupEpochAuthenticator(
      groupIdBytes: groupId,
    );
    return (
      members: [
        for (final member in members)
          (
            credential: utf8.decode(
              MlsCredential.deserialize(bytes: member.credential).identity(),
            ),
            signingKey: member.signatureKey,
          ),
      ],
      authenticator: authenticator,
    );
  }

  Future<BigInt> groupEpoch(Uint8List groupId) {
    return _engine.groupEpoch(groupIdBytes: groupId);
  }

  Future<bool> groupIsActive(Uint8List groupId) {
    return _engine.groupIsActive(groupIdBytes: groupId);
  }

  Future<void> close() {
    return _engine.close();
  }
}
