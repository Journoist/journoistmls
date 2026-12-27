// Read-only reference file copied from the Flutter app's MLS wrapper.
// Import paths are adjusted for this package; logic is unchanged.
// It depends on Flutter plugins and is excluded from `dart analyze` and the
// pure-Dart test suite. Review it by reading the code.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:journoist_crypto/journoist_crypto.dart';

import 'package:sqflite_sqlcipher/sqflite.dart' show DatabaseException;

import 'local_chat_store.dart';

typedef MlsSecurity = ({
  String fingerprint,
  String number,
  List<String> peerDeviceIds,
});

class _UnusableMlsIdentity implements Exception {
  const _UnusableMlsIdentity({this.deviceChanged = false});
  final bool deviceChanged;
}

class _UnusableMlsKey implements Exception {
  const _UnusableMlsKey();
}

/// Manages the local OpenMLS SQLCipher engine and device key material.
class MlsChatClient {
  MlsChatClient({
    required this.dbPath,
    this.storageScope,
    FlutterSecureStorage? secureStorage,
  }) : _storage =
           secureStorage ??
           const FlutterSecureStorage(
             aOptions: AndroidOptions(encryptedSharedPreferences: true),
           );

  String _k(String base) => storageScope == null || storageScope!.isEmpty
      ? base
      : '${base}_$storageScope';

  String get _dbKeyStorageKey => _k('journoist_mls_db_key_v1');
  String get _signerStorageKey => _k('journoist_mls_signer_v1');
  String get _pubKeyStorageKey => _k('journoist_mls_pubkey_v1');
  String get _credIdStorageKey => _k('journoist_mls_cred_id_v1');

  final String dbPath;
  final String? storageScope;
  final FlutterSecureStorage _storage;

  Future<void>? _initializing;
  MlsProtocolEngine? _engine;
  MlsIdentity? _identity;
  Uint8List? _dbKey;
  Future<LocalChatStore>? _chatStore;

  bool get isInitialized => _engine != null && _identity != null;

  Future<void> initialize({
    required String identityLabel,
    Future<String> Function()? renewIdentityLabel,
  }) async {
    if (isInitialized) return;
    final initializing = _initializing ??= _initialize(
      identityLabel,
      renewIdentityLabel,
    );
    try {
      await initializing;
    } finally {
      if (identical(_initializing, initializing)) _initializing = null;
    }
  }

  Future<void> _initialize(
    String identityLabel,
    Future<String> Function()? renewIdentityLabel,
  ) async {
    await MlsProtocolEngine.ensureInitialized();
    Uint8List? key;
    late MlsIdentity identity;
    late MlsProtocolEngine engine;
    try {
      key = await _loadOrCreateDbKey();
      identity = await _loadOrCreateIdentity(identityLabel);
      engine = await MlsProtocolEngine.open(dbPath: dbPath, encryptionKey: key);
    } catch (error) {
      if (error is! _UnusableMlsKey &&
          error is! _UnusableMlsIdentity &&
          !(error is CryptoException &&
              error.code == CryptoErrorCode.storageFailure &&
              _isCorruptDatabase(error.message))) {
        rethrow;
      }

      // Keep readable message history when only the MLS engine or signer is
      // damaged. Losing the database key also makes the history unreadable.
      final replaceKey =
          key == null || !await _hasDatabaseFiles('$dbPath.chat');
      if (replaceKey) await _storage.delete(key: _dbKeyStorageKey);
      for (final storageKey in [
        _signerStorageKey,
        _pubKeyStorageKey,
        _credIdStorageKey,
      ]) {
        await _storage.delete(key: storageKey);
      }
      if (replaceKey) await _deleteDatabaseFiles('$dbPath.chat');
      await _deleteDatabaseFiles(dbPath);

      final deviceAlreadyChanged =
          error is _UnusableMlsIdentity && error.deviceChanged;
      final label = renewIdentityLabel != null && !deviceAlreadyChanged
          ? await renewIdentityLabel()
          : identityLabel;
      if (replaceKey) key = await _createDbKey();
      identity = await _createIdentity(label);
      engine = await MlsProtocolEngine.open(dbPath: dbPath, encryptionKey: key);
    }
    _dbKey = key;
    _identity = identity;
    _engine = engine;
  }

  static bool _isCorruptDatabase(String message) {
    final reason = message.toLowerCase();
    return const [
      'file is not a database',
      'file is encrypted',
      'database disk image is malformed',
      'sqlite_notadb',
      'sqlite_corrupt',
    ].any(reason.contains);
  }

  Iterable<File> _databaseFiles(String path) sync* {
    if (kIsWeb || dbPath == ':memory:') return;
    // OpenMLS owns its lock file. Leave it in place to preserve the lock inode.
    for (final suffix in ['', '-wal', '-shm', '-journal']) {
      yield File('$path$suffix');
    }
  }

  Future<bool> _hasDatabaseFiles(String path) async {
    for (final file in _databaseFiles(path)) {
      if (await file.exists()) return true;
    }
    return false;
  }

  Future<void> _deleteDatabaseFiles(String path) async {
    for (final file in _databaseFiles(path)) {
      if (await file.exists()) await file.delete();
    }
  }

  Future<Uint8List> _loadOrCreateDbKey() async {
    try {
      final existing = await _storage.read(key: _dbKeyStorageKey);
      if (existing != null) {
        final bytes = base64Decode(existing);
        if (bytes.length != 32) throw const _UnusableMlsKey();
        return bytes;
      }
    } on PlatformException {
      throw const _UnusableMlsKey();
    } on FormatException {
      throw const _UnusableMlsKey();
    }
    if (await _hasDatabaseFiles(dbPath) ||
        await _hasDatabaseFiles('$dbPath.chat')) {
      throw const _UnusableMlsKey();
    }
    return _createDbKey();
  }

  Future<Uint8List> _createDbKey() async {
    final rng = Random.secure();
    final generated = Uint8List.fromList(
      List<int>.generate(32, (_) => rng.nextInt(256)),
    );
    await _storage.write(key: _dbKeyStorageKey, value: base64Encode(generated));
    return generated;
  }

  Future<MlsIdentity> _loadOrCreateIdentity(String identityLabel) async {
    try {
      final signer = await _storage.read(key: _signerStorageKey);
      final publicKey = await _storage.read(key: _pubKeyStorageKey);
      final credential = await _storage.read(key: _credIdStorageKey);
      if (signer != null && publicKey != null && credential != null) {
        final identity = MlsIdentity(
          credentialIdentity: base64Decode(credential),
          signerBytes: base64Decode(signer),
          signerPublicKey: base64Decode(publicKey),
        );
        if (identity.signerBytes.isEmpty ||
            identity.signerPublicKey.length != 32 ||
            identity.credentialIdentity.isEmpty) {
          throw const _UnusableMlsIdentity();
        }
        if (utf8.decode(identity.credentialIdentity) != identityLabel) {
          throw const _UnusableMlsIdentity(deviceChanged: true);
        }
        return identity;
      }
      if (signer != null || publicKey != null || credential != null) {
        throw const _UnusableMlsIdentity();
      }
    } on PlatformException {
      throw const _UnusableMlsIdentity();
    } on FormatException {
      throw const _UnusableMlsIdentity();
    }
    if (await _hasDatabaseFiles(dbPath)) {
      throw const _UnusableMlsIdentity();
    }
    return _createIdentity(identityLabel);
  }

  Future<MlsIdentity> _createIdentity(String identityLabel) async {
    final fresh = MlsIdentity.generate(identity: identityLabel);
    await _storage.write(
      key: _signerStorageKey,
      value: base64Encode(fresh.signerBytes),
    );
    await _storage.write(
      key: _pubKeyStorageKey,
      value: base64Encode(fresh.signerPublicKey),
    );
    await _storage.write(
      key: _credIdStorageKey,
      value: base64Encode(fresh.credentialIdentity),
    );
    return fresh;
  }

  MlsProtocolEngine _requireEngine() {
    final engine = _engine;
    if (engine == null) {
      throw CryptoException(
        CryptoErrorCode.sessionNotFound,
        message: 'MlsChatClient is not initialized.',
      );
    }
    return engine;
  }

  MlsIdentity _requireIdentity() {
    final identity = _identity;
    if (identity == null) {
      throw CryptoException(
        CryptoErrorCode.sessionNotFound,
        message: 'MlsChatClient identity is not initialized.',
      );
    }
    return identity;
  }

  Future<String> createKeyPackageBase64({
    BigInt? lifetimeSeconds,
    bool lastResort = false,
  }) async {
    final bytes = await _requireEngine().createKeyPackage(
      identity: _requireIdentity(),
      lifetimeSeconds: lifetimeSeconds,
      lastResort: lastResort,
    );
    return base64Encode(bytes);
  }

  Future<Uint8List> createGroup({Uint8List? groupId}) {
    return _requireEngine().createGroup(
      identity: _requireIdentity(),
      groupId: groupId,
    );
  }

  Future<({String commitBase64, String welcomeBase64})> addMembersBase64({
    required Uint8List groupId,
    required List<String> keyPackagesBase64,
  }) async {
    final decoded = keyPackagesBase64
        .map((b64) => Uint8List.fromList(base64Decode(b64)))
        .toList(growable: false);
    final res = await _requireEngine().addMembers(
      groupId: groupId,
      identity: _requireIdentity(),
      keyPackages: decoded,
    );
    return (
      commitBase64: base64Encode(res.commit),
      welcomeBase64: base64Encode(res.welcome),
    );
  }

  Future<Uint8List> joinFromWelcomeBase64(String welcomeBase64) {
    return _requireEngine().joinFromWelcome(
      identity: _requireIdentity(),
      welcomeBytes: Uint8List.fromList(base64Decode(welcomeBase64)),
    );
  }

  Future<bool> hasGroup(Uint8List groupId) =>
      _requireEngine().hasGroup(groupId);

  Future<String> encryptMessageBase64({
    required Uint8List groupId,
    required String plaintext,
  }) async {
    final ciphertext = await _requireEngine().encryptMessage(
      groupId: groupId,
      identity: _requireIdentity(),
      plaintext: Uint8List.fromList(utf8.encode(plaintext)),
    );
    return base64Encode(ciphertext);
  }

  Future<String?> processMessageBase64({
    required Uint8List groupId,
    required String opaqueMessageBase64,
  }) async {
    final processed = await _requireEngine().processMessage(
      groupId: groupId,
      messageBytes: Uint8List.fromList(base64Decode(opaqueMessageBase64)),
    );
    final appBytes = processed.applicationMessage;
    return appBytes == null ? null : utf8.decode(appBytes);
  }

  static bool get supportsLocalChatStore =>
      !kIsWeb &&
      const [
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.macOS,
      ].contains(defaultTargetPlatform);

  Future<LocalChatStore?> openChatStore() async {
    if (!supportsLocalChatStore) return null;
    final key = _dbKey;
    if (key == null) throw StateError('Chat storage is not ready.');
    final password = Hmac(
      sha256,
      key,
    ).convert(utf8.encode('Journoist chat store v1')).toString();
    final opening = _chatStore ??= _openLocalHistory(password);
    try {
      return await opening;
    } catch (_) {
      if (identical(_chatStore, opening)) _chatStore = null;
      rethrow;
    }
  }

  Future<LocalChatStore> _openLocalHistory(String password) async {
    final path = '$dbPath.chat';
    try {
      return await LocalChatStore.open(path, password);
    } catch (error) {
      if ((error is! DatabaseException && error is! PlatformException) ||
          !_isCorruptDatabase(error.toString())) {
        rethrow;
      }
      await _deleteDatabaseFiles(path);
      return LocalChatStore.open(path, password);
    }
  }

  Future<MlsSecurity> groupSecurity(Uint8List groupId) async {
    final snapshot = await _requireEngine().groupSecurity(groupId);
    final ownIdentity = utf8.decode(_requireIdentity().credentialIdentity);
    final ownAccount = ownIdentity.split(':').first;
    final peerIds = <String>{};
    final identities = <String>[];
    for (final member in snapshot.members) {
      final separator = member.credential.lastIndexOf(':');
      if (separator <= 0 || separator == member.credential.length - 1) {
        throw StateError('Unsupported MLS device identity.');
      }
      final account = member.credential.substring(0, separator);
      if (account != ownAccount) {
        peerIds.add(member.credential.substring(separator + 1));
      }
      identities.add(
        jsonEncode([member.credential, base64Encode(member.signingKey)]),
      );
    }
    if (peerIds.isEmpty) {
      throw StateError('The peer has not joined this MLS group.');
    }
    identities.sort();
    final fingerprint = sha256
        .convert(
          utf8.encode(jsonEncode(['Journoist MLS members v1', identities])),
        )
        .toString();
    final digest = sha256.convert(
      utf8.encode(
        jsonEncode([
          'Journoist MLS safety number v1',
          fingerprint,
          base64Encode(snapshot.authenticator),
        ]),
      ),
    );
    final decimal =
        (BigInt.parse(digest.toString(), radix: 16) % BigInt.from(10).pow(60))
            .toString()
            .padLeft(60, '0');
    return (
      fingerprint: fingerprint,
      number: RegExp(
        r'.{5}',
      ).allMatches(decimal).map((part) => part.group(0)).join(' '),
      peerDeviceIds: peerIds.toList()..sort(),
    );
  }

  Future<void> dispose() async {
    await _initializing?.catchError((Object _) {});
    final engine = _engine;
    _engine = null;
    _identity = null;
    _dbKey = null;
    final chatStore = _chatStore;
    _chatStore = null;
    if (chatStore != null) {
      try {
        await (await chatStore).close();
      } catch (_) {
        // The MLS engine must still close if the application store failed.
      }
    }
    if (engine != null) {
      await engine.close();
    }
  }
}
