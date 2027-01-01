// Read-only reference file copied from the Flutter app's MLS relay
// coordinator (Release 064.1 / snapshot review-065). Import path for
// `mls_chat_client.dart` is adjusted for this package; logic is unchanged.
// Shows `suppressPush` forwarding for non-visible control frames, decrypt
// retry caps with error-code-only logging (no plaintext), and deferred delivery
// ordering behind later Welcome messages. The HTTP transport (`chat_service.dart`)
// and all backend files remain intentionally excluded. Depends on Flutter
// plugins and is excluded from `dart analyze` and the pure-Dart test suite.
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:journoist_crypto/journoist_crypto.dart';

import 'mls_chat_client.dart';
import 'chat_service.dart';

typedef _DeviceIdentity = ({String deviceId, String deviceCredential});

typedef RelayGroup = ({int serverGroupPk, Uint8List mlsGroupId});

class MlsKeyPackageUnavailable implements Exception {
  const MlsKeyPackageUnavailable({this.peer = true});

  final bool peer;

  @override
  String toString() => peer
      ? 'Your contact needs to open Private chats on their device before you can send.'
      : 'Open Private chats on your other devices so this conversation can reconnect.';
}

/// Coordinates device registration, KeyPackage publishing, mailbox sync,
/// and encrypted message submission against the 015 opaque relay endpoints.
class MlsRelayCoordinator {
  MlsRelayCoordinator({
    required this.mlsClient,
    this.storageScope,
    FlutterSecureStorage? secureStorage,
  }) : _storage = secureStorage ?? ChatService.relayStorage;

  String _k(String base) => storageScope == null || storageScope!.isEmpty
      ? base
      : '${base}_$storageScope';

  String get _deviceIdKey => ChatService.relayDeviceIdKey(storageScope);
  String get _deviceCredKey => _k('journoist_relay_device_cred_v1');
  String get _deviceRegisteredKey => _k('journoist_relay_device_reg_v2');
  String get _keyPackagePublishedKey =>
      _k('journoist_relay_key_package_published_v1');

  final MlsChatClient mlsClient;
  final String? storageScope;
  final FlutterSecureStorage _storage;

  Future<_DeviceIdentity>? _loadingDevice;
  String? _deviceId;
  String? _deviceCredential;
  String? get deviceId => _deviceId;
  Future<void> _mailboxQueue = Future.value();
  Future<void> _cryptoQueue = Future.value();
  Future<void> _sendQueue = Future.value();
  Future<void>? _publishing;
  Future<void>? _registration;
  bool _relayReady = false;
  bool get relayReady => _relayReady;
  final Map<int, int> _mailboxCursors = {};
  final _bootstrapPackages =
      <(int, String, String), ({String bytes, DateTime expiresAt})>{};
  final Set<int> _pendingAcks = {};
  final _pendingApplication = <int, String>{};
  final Map<int, int> _decryptAttempts = {};
  static const int _maxDecryptAttempts = 2;
  bool _acknowledging = false;

  static bool isMissingLocalGroup(Object error) =>
      error is CryptoException &&
      error.message.contains('No group found in storage');

  bool _closed = false;

  Future<void> close() async {
    _closed = true;
    await _cryptoQueue;
    await mlsClient.dispose();
  }

  void _requireCurrentAccount() {
    if (_closed ||
        (storageScope != null &&
            FirebaseAuth.instance.currentUser?.uid != storageScope)) {
      throw StateError('The private chat account has changed.');
    }
  }

  Future<T> _withCrypto<T>(Future<T> Function() operation) {
    final result = _cryptoQueue.then((_) {
      _requireCurrentAccount();
      return operation();
    });
    _cryptoQueue = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  String _randomTokenHex(int bytes) {
    final rng = Random.secure();
    return List<int>.generate(
      bytes,
      (_) => rng.nextInt(256),
    ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  Future<({String deviceId, String deviceCredential})>
  ensureDeviceIdentity() async {
    if (_deviceId != null && _deviceCredential != null) {
      return (deviceId: _deviceId!, deviceCredential: _deviceCredential!);
    }
    final loading = _loadingDevice ??= _loadDeviceIdentity();
    try {
      return await loading;
    } finally {
      if (identical(_loadingDevice, loading)) _loadingDevice = null;
    }
  }

  Future<_DeviceIdentity> _loadDeviceIdentity() async {
    try {
      final id = await _storage.read(key: _deviceIdKey);
      final credential = await _storage.read(key: _deviceCredKey);
      if (id != null &&
          id.isNotEmpty &&
          id.length <= 128 &&
          credential != null &&
          base64Decode(credential).length == 32) {
        _deviceId = id;
        _deviceCredential = credential;
        return (deviceId: id, deviceCredential: credential);
      }
    } on PlatformException {
      // Android can restore these encrypted preferences without the old key.
    } on FormatException {
      // Replace a credential that can no longer be decoded.
    }
    return _createDeviceIdentity();
  }

  Future<_DeviceIdentity> _createDeviceIdentity() async {
    for (final key in [
      _deviceIdKey,
      _deviceCredKey,
      _deviceRegisteredKey,
      _keyPackagePublishedKey,
    ]) {
      await _storage.delete(key: key);
    }
    final id = 'android-${_randomTokenHex(16)}';
    final rng = Random.secure();
    final credential = base64Encode(
      List<int>.generate(32, (_) => rng.nextInt(256)),
    );
    await _storage.write(key: _deviceIdKey, value: id);
    await _storage.write(key: _deviceCredKey, value: credential);
    _deviceId = id;
    _deviceCredential = credential;
    return (deviceId: id, deviceCredential: credential);
  }

  Future<void> initializeLocal({required String userId}) async {
    _requireCurrentAccount();
    final creds = await ensureDeviceIdentity();
    await mlsClient.initialize(
      identityLabel: '$userId:${creds.deviceId}',
      renewIdentityLabel: () async {
        _requireCurrentAccount();
        final replacement = await _createDeviceIdentity();
        return '$userId:${replacement.deviceId}';
      },
    );
  }

  Future<void> ensureRegisteredAndPublished({
    required String userId,
    String deviceLabel = 'Journoist Android',
  }) async {
    await initializeLocal(userId: userId);
    final creds = await ensureDeviceIdentity();

    _requireCurrentAccount();
    final registration = _registration ??= () async {
      unawaited(mlsClient.openChatStore().catchError((Object _) => null));
      // Remove the old registration marker so a rollback re-registers as v1.
      await _storage.delete(key: _deviceRegisteredKey);
      _requireCurrentAccount();
      await ChatService.registerDevice(
        deviceId: creds.deviceId,
        deviceCredential: creds.deviceCredential,
        deviceLabel: deviceLabel,
        chatWireVersion: MlsChatClient.supportsLocalChatStore ? 2 : 1,
      );
    }();
    try {
      await registration;
    } catch (_) {
      if (identical(_registration, registration)) _registration = null;
      rethrow;
    }
    DateTime? published;
    try {
      published = DateTime.tryParse(
        await _storage.read(key: _keyPackagePublishedKey) ?? '',
      );
    } on PlatformException {
      await _storage.delete(key: _keyPackagePublishedKey);
    } on FormatException {
      await _storage.delete(key: _keyPackagePublishedKey);
    }
    if (published == null) {
      await _publishKeyPackage();
    } else if (DateTime.now().difference(published) >=
        const Duration(days: 7)) {
      _refreshKeyPackage();
    }
    _relayReady = true;
  }

  void _refreshKeyPackage() {
    unawaited(_publishKeyPackage().catchError((Object _) {}));
  }

  Future<void> _publishKeyPackage() async {
    final active = _publishing;
    if (active != null) return active;
    final publishing = _publish();
    _publishing = publishing;
    try {
      await publishing;
    } finally {
      _publishing = null;
    }
  }

  Future<void> _publish() async {
    final creds = await ensureDeviceIdentity();
    final now = DateTime.now().toUtc();
    final keyPackage = await _withCrypto(
      () => mlsClient.createKeyPackageBase64(
        lifetimeSeconds: BigInt.from(30 * 86400),
      ),
    );
    _requireCurrentAccount();
    await ChatService.publishKeyPackage(
      deviceId: creds.deviceId,
      deviceCredential: creds.deviceCredential,
      keyPackageRef: 'kp-${_randomTokenHex(12)}',
      keyPackageBytes: keyPackage,
      expiresAt: now
          .add(const Duration(days: 29))
          .toIso8601String()
          .replaceFirst(RegExp(r'\.\d+Z$'), 'Z'),
    );
    await _storage.write(
      key: _keyPackagePublishedKey,
      value: now.toIso8601String(),
    );
  }

  Future<RelayGroup> rebootstrapGroup({
    required int conversationId,
    required String peerUserId,
    required List<String> peerDeviceIds,
    ({String userId, List<String> deviceIds})? ownDevices,
  }) async {
    if (peerDeviceIds.isEmpty) throw const MlsKeyPackageUnavailable();
    final creds = await ensureDeviceIdentity();
    final recipients = <String>[];
    final packages = <String>[];
    final now = DateTime.now().toUtc();
    _bootstrapPackages.removeWhere(
      (_, package) => !package.expiresAt.isAfter(now),
    );
    final deviceIdsByUser = {
      peerUserId: peerDeviceIds,
      if (ownDevices != null) ownDevices.userId: ownDevices.deviceIds,
    };
    for (final entry in deviceIdsByUser.entries) {
      for (final deviceId in entry.value.toSet()) {
        if (deviceId == creds.deviceId && entry.key == ownDevices?.userId) {
          continue;
        }
        _requireCurrentAccount();
        final key = (conversationId, entry.key, deviceId);
        final cached = _bootstrapPackages[key];
        if (cached != null) {
          recipients.add(deviceId);
          packages.add(cached.bytes);
          continue;
        }
        try {
          final claim = await ChatService.claimKeyPackage(
            deviceId: creds.deviceId,
            deviceCredential: creds.deviceCredential,
            recipientUserId: entry.key,
            recipientDeviceId: deviceId,
            clientClaimId: 'claim-${_randomTokenHex(16)}',
          );
          final package = claim['key_package_bytes'];
          if (package is! String || package.isEmpty) {
            throw const FormatException('Invalid chat key response.');
          }
          final expiresAt = DateTime.tryParse('${claim['expires_at']}Z');
          if (expiresAt != null && expiresAt.isAfter(now)) {
            // A later claim can fail. Keep packages already claimed for this
            // conversation until a retry can assemble the complete roster.
            _bootstrapPackages[key] = (bytes: package, expiresAt: expiresAt);
          }
          recipients.add(deviceId);
          packages.add(package);
        } catch (error) {
          if (ChatService.hasRelayError(error, 'key_package_unavailable') ||
              ChatService.hasRelayError(error, 'device_not_found')) {
            if (entry.key == ownDevices?.userId) continue;
            throw const MlsKeyPackageUnavailable();
          }
          rethrow;
        }
      }
    }
    if (!recipients.any(peerDeviceIds.contains)) {
      throw const MlsKeyPackageUnavailable();
    }

    _bootstrapPackages.removeWhere((key, _) => key.$1 == conversationId);
    final (groupId, welcome) = await _withCrypto(() async {
      final groupId = await mlsClient.createGroup();
      final added = await mlsClient.addMembersBase64(
        groupId: groupId,
        keyPackagesBase64: packages,
      );
      return (groupId, added.welcomeBase64);
    });
    _requireCurrentAccount();
    final created = await ChatService.createMlsGroup(
      deviceId: creds.deviceId,
      deviceCredential: creds.deviceCredential,
      conversationId: conversationId,
      mlsGroupIdBytes: base64Encode(groupId),
      recipientDeviceIds: recipients,
      welcomeBytes: welcome,
    );
    final pk = created['group_id'];
    if (pk is! int || pk < 1) {
      throw const FormatException('Invalid chat group response.');
    }
    return (serverGroupPk: pk, mlsGroupId: groupId);
  }

  Future<bool> hasLocalGroup(Uint8List groupId) =>
      _withCrypto(() => mlsClient.hasGroup(groupId));

  Future<MlsSecurity> groupSecurity(Uint8List groupId) =>
      _withCrypto(() => mlsClient.groupSecurity(groupId));

  Future<void> waitForMailboxSync() => _mailboxQueue;

  Future<RelayGroup?> syncMailbox({
    required int serverGroupPk,
    required Uint8List mlsGroupId,
    required bool Function() isActive,
    required Future<void> Function(int eventId, String plaintext) onMessage,
    Future<void> Function(int eventId, String reason)? onDecryptError,
  }) {
    final sync = _mailboxQueue.then((_) async {
      if (!isActive()) return null;
      final creds = await ensureDeviceIdentity();
      try {
        _requireCurrentAccount();
        final page = await ChatService.fetchMailbox(
          deviceId: creds.deviceId,
          deviceCredential: creds.deviceCredential,
          groupId: serverGroupPk,
          after: _mailboxCursors[serverGroupPk],
        );
        final deliveries = page['deliveries'];
        if (deliveries is! List) {
          throw const FormatException('Invalid chat mailbox response.');
        }
        RelayGroup? latestGroup;
        final latest = page['latest_group'];
        if (latest is Map &&
            latest['group_id'] is int &&
            latest['mls_group_id_bytes'] is String) {
          latestGroup = (
            serverGroupPk: latest['group_id'] as int,
            mlsGroupId: base64Decode(latest['mls_group_id_bytes'] as String),
          );
        }
        final validItems = <Map>[];
        for (final item in deliveries.whereType<Map>()) {
          final id = (item['id'] as num?)?.toInt();
          final bytes = item['opaque_message_bytes'];
          if (id == null ||
              _pendingAcks.contains(id) ||
              item['delivery_status'] != 'fetched' ||
              item['mls_group_pk'] != serverGroupPk ||
              bytes is! String) {
            continue;
          }
          validItems.add(item);
        }

        var joinedNewWelcome = false;
        final deferred = <Map>[];
        var holdCursor = false;
        int? maxFinalizedId;

        void recordFinalized(int id) {
          if (!holdCursor && (maxFinalizedId == null || id > maxFinalizedId!)) {
            maxFinalizedId = id;
          }
        }

        Future<void> handleDelivery(
          Map item, {
          required bool allowDefer,
        }) async {
          final id = (item['id'] as num).toInt();
          final bytes = item['opaque_message_bytes'] as String;
          final kind = item['event_kind']?.toString() ?? '';
          final eventId = (item['event_id'] as num?)?.toInt() ?? 0;

          if (kind == 'welcome') {
            try {
              final joined = await _withCrypto(() async {
                if (await mlsClient.hasGroup(mlsGroupId)) return false;
                final groupId = await mlsClient.joinFromWelcomeBase64(bytes);
                if (!listEquals(groupId, mlsGroupId)) {
                  throw const FormatException('Unexpected chat group.');
                }
                return true;
              });
              if (joined) {
                joinedNewWelcome = true;
                _refreshKeyPackage();
              }
              _decryptAttempts.remove(id);
              _pendingAcks.add(id);
              recordFinalized(id);
            } catch (error) {
              final attempts = (_decryptAttempts[id] ?? 0) + 1;
              _decryptAttempts[id] = attempts;
              _logDecryptFailure(
                kind: 'welcome',
                deliveryId: id,
                eventId: eventId,
                attempt: attempts,
                error: error,
              );
              if (attempts >= _maxDecryptAttempts) {
                _decryptAttempts.remove(id);
                _pendingAcks.add(id);
                recordFinalized(id);
              } else {
                holdCursor = true;
              }
            }
            return;
          }

          String? text = _pendingApplication[id];
          try {
            text ??= await _withCrypto(
              () => mlsClient.processMessageBase64(
                groupId: mlsGroupId,
                opaqueMessageBase64: bytes,
              ),
            );
          } catch (error) {
            if (latestGroup != null && isMissingLocalGroup(error)) {
              rethrow;
            }
            if (allowDefer) {
              deferred.add(item);
              return;
            }
            final attempts = (_decryptAttempts[id] ?? 0) + 1;
            _decryptAttempts[id] = attempts;
            _logDecryptFailure(
              kind: kind,
              deliveryId: id,
              eventId: eventId,
              attempt: attempts,
              error: error,
            );
            if (latestGroup != null) {
              holdCursor = true;
              return;
            }
            if (attempts >= _maxDecryptAttempts) {
              _decryptAttempts.remove(id);
              _pendingAcks.add(id);
              if (kind == 'application' && eventId > 0) {
                await onDecryptError?.call(eventId, 'decrypt_failed');
              }
              recordFinalized(id);
            } else {
              holdCursor = true;
            }
            return;
          }
          _decryptAttempts.remove(id);
          if (text != null) {
            _pendingApplication[id] = text;
            await onMessage(eventId, text);
            _pendingApplication.remove(id);
          }
          _pendingAcks.add(id);
          recordFinalized(id);
        }

        final hasLaterWelcome = validItems.any(
          (item) => item['event_kind'] == 'welcome',
        );
        try {
          for (final item in validItems) {
            if (!isActive()) break;
            await handleDelivery(
              item,
              allowDefer: hasLaterWelcome && item['event_kind'] != 'welcome',
            );
          }
          if (deferred.isNotEmpty && isActive()) {
            for (final item in deferred) {
              if (!isActive()) break;
              await handleDelivery(item, allowDefer: false);
            }
          }
        } catch (error) {
          if (latestGroup != null && isMissingLocalGroup(error)) {
            return latestGroup;
          }
          rethrow;
        }
        if (!holdCursor && maxFinalizedId != null) {
          _mailboxCursors[serverGroupPk] = maxFinalizedId!;
        }
        if (joinedNewWelcome && page['has_more'] == true) {
          return null;
        }
        return page['has_more'] == true ? null : latestGroup;
      } finally {
        await _acknowledgePending();
      }
    });
    _mailboxQueue = sync.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return sync;
  }

  void _logDecryptFailure({
    required String kind,
    required int deliveryId,
    required int eventId,
    required int attempt,
    required Object error,
  }) {
    final code = error is CryptoException ? error.code.name : error.runtimeType;
    debugPrint(
      'Private chat envelope failed to process '
      '(kind=$kind, delivery=$deliveryId, event=$eventId, attempt=$attempt, error=$code).',
    );
  }

  Future<void> _acknowledgePending() async {
    if (_acknowledging || _pendingAcks.isEmpty) return;
    _acknowledging = true;
    final batch = _pendingAcks.take(100).toList();
    try {
      final creds = await ensureDeviceIdentity();
      _requireCurrentAccount();
      await ChatService.ackMailboxDeliveries(
        deviceId: creds.deviceId,
        deviceCredential: creds.deviceCredential,
        deliveryIds: batch,
      );
      _pendingAcks.removeAll(batch);
    } catch (_) {
      // Keep only IDs for retry, so processed messages won't be replayed.
    } finally {
      _acknowledging = false;
    }
  }

  Future<Map<String, dynamic>> sendEncryptedMessage({
    required int serverGroupPk,
    required Uint8List mlsGroupId,
    required String plaintext,
    int chatWireVersion = 1,
    bool suppressPush = false,
  }) {
    final send = _sendQueue.then((_) async {
      final creds = await ensureDeviceIdentity();
      final ciphertextB64 = await _withCrypto(
        () => mlsClient.encryptMessageBase64(
          groupId: mlsGroupId,
          plaintext: plaintext,
        ),
      );
      _requireCurrentAccount();
      return ChatService.submitRelayEvent(
        deviceId: creds.deviceId,
        deviceCredential: creds.deviceCredential,
        groupId: serverGroupPk,
        clientEventId: 'evt-${_randomTokenHex(16)}',
        eventKind: 'application',
        opaqueMessageBytes: ciphertextB64,
        chatWireVersion: chatWireVersion,
        suppressPush: suppressPush,
      );
    });
    _sendQueue = send.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return send;
  }
}
