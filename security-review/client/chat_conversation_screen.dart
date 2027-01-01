// Read-only reference file copied from the Flutter app's encrypted chat
// conversation screen (Release 064.1 / snapshot review-065). Import paths are
// adjusted for this package; logic is unchanged. It depends on Flutter plugins
// and is excluded from `dart analyze` and the pure-Dart test suite. App-only
// imports below (journoist_loader, external_link_policy, human_error_mapper,
// chat_service, chat_session, chat_screen_gateway, chat_activity_label,
// chat_message_meta, chat_message_text, chat_route_observer) are intentionally
// not copied into this package. Review it by reading the code.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:journoist_crypto/journoist_crypto.dart'
    show
        ChatDropLink,
        ChatMessageStatus,
        ChatReceiptControlPayload,
        ChatReceiptType,
        ChatTextPayload,
        ChatTimerControlPayload,
        ChatUnknownControlPayload,
        ChatWireMessage,
        CryptoException;

import '../../../core/network/external_link_policy.dart';
import '../../../core/network/human_error_mapper.dart';
import '../../../shared/widgets/journoist_loader.dart';
import '../data/chat_screen_gateway.dart';
import '../data/chat_service.dart';
import '../data/chat_session.dart';
import 'chat_activity_label.dart';
import 'chat_message_meta.dart';
import 'chat_message_text.dart';
import 'chat_notification_helper.dart';
import 'chat_route_observer.dart';
import 'disappearing_messages.dart';
import 'local_chat_settings.dart';
import 'local_chat_store.dart';
import 'mls_chat_client.dart';
import 'mls_relay_coordinator.dart';

/// Private conversation backed by the local MLS and chat stores.
class ChatConversationScreen extends StatefulWidget {
  const ChatConversationScreen({
    super.key,
    required this.conversationId,
    required this.title,
    this.gateway,
    this.sharedMessage,
    this.preparationMessage,
    this.relayCoordinator,
    this.serverGroupPk,
    this.mlsGroupId,
    this.peerUserId = '',
    this.hiddenThroughEvent = 0,
    this.linkPolicy,
    this.onOpenDrop,
    this.launchExternal,
  });

  final String conversationId;
  final String title;
  final ChatScreenGateway? gateway;
  final String? sharedMessage;
  final String? preparationMessage;
  final MlsRelayCoordinator? relayCoordinator;
  final int? serverGroupPk;
  final Uint8List? mlsGroupId;
  final String peerUserId;
  final int hiddenThroughEvent;
  final ExternalLinkPolicy? linkPolicy;
  final Future<void> Function(BuildContext context, ChatDropLink drop)?
  onOpenDrop;
  final Future<bool> Function(Uri uri)? launchExternal;

  @override
  State<ChatConversationScreen> createState() => _ChatConversationScreenState();
}

class _MlsMessage {
  _MlsMessage(
    this.plaintext, {
    required this.isLocal,
    this.expiresAt,
    this.notice = false,
    this.mode = DisappearMode.off,
    this.status = ChatMessageStatus.sending,
    this.createdAt,
    this.deliveredAt,
    this.readAt,
    this.isRead = false,
    this.receiptDeliveredSent = false,
    this.receiptReadSent = false,
  });

  final String plaintext;
  final bool isLocal;
  final DateTime? expiresAt;
  final bool notice;
  final DisappearMode mode;
  final DateTime? createdAt;
  DateTime? deliveredAt;
  DateTime? readAt;
  ChatMessageStatus status;
  bool isRead;
  bool receiptDeliveredSent;
  bool receiptReadSent;
  int? eventId;
  bool failed = false;

  bool get sent => status != ChatMessageStatus.sending;
}

class _ChatConversationScreenState extends State<ChatConversationScreen>
    with WidgetsBindingObserver, RouteAware {
  static const int _pageSize = 30;
  final TextEditingController _composerController = TextEditingController();

  List<Map<String, dynamic>> _messages = const [];
  final List<_MlsMessage> _mlsMessages = [];
  final _seenEvents = <int>{};
  final _deliveredSentIds = <int>{};
  final _readSentIds = <int>{};
  Timer? _expiryTimer;
  final _protectionOwner = UniqueKey().toString();
  LocalChatStore? _store;
  LocalChatSettings _preferences = const LocalChatSettings();
  DisappearMode _disappearMode = DisappearMode.off;
  int? _timerEvent;
  MlsSecurity? _security;
  bool _verified = false;
  bool _keyChanged = false;
  bool _timerSaving = false;
  bool _storeReady = false;
  bool _tipLine = false;
  bool get _canSendTip =>
      !_tipLine || (_verified && _disappearMode == DisappearMode.day);
  bool _secure = false;
  PageRoute<dynamic>? _route;
  bool _routeVisible = true;
  bool _foreground = true;
  bool _peerSecure = false;
  bool _showEncryptionNotice = false;
  bool _noticeChecked = false;
  late int _hiddenThrough = widget.hiddenThroughEvent;
  int _recallCursor = 0;
  DateTime? _historyCheckedAt;
  Future<void>? _historySync;
  final _recalls = <int>{};
  bool _exit = false;
  Timer? _pollTimer;
  Timer? _presenceTimer;
  Map<String, dynamic>? _presence;
  bool _settingPresence = false;
  bool _autoShareAttempted = false;

  Future<void> _refreshPresence({bool? enabled, bool heartbeat = false}) async {
    final id = int.tryParse(widget.conversationId);
    if (id == null || widget.gateway != null) return;
    if (heartbeat && !_active) return;
    if (_settingPresence) return;
    _settingPresence = true;
    try {
      final data = await ChatService.activeStatus(
        action: enabled != null
            ? 'set'
            : heartbeat
            ? 'heartbeat'
            : 'get',
        conversationId: id,
        enabled: enabled,
      );
      if (mounted) setState(() => _presence = data);
    } catch (_) {
      if (mounted && enabled != null) {
        _chatMessage('Could not update active status.');
      }
    } finally {
      _settingPresence = false;
    }
  }

  late int? _serverGroupPk = widget.serverGroupPk;
  late Uint8List? _mlsGroupId = widget.mlsGroupId;
  Future<void>? _mailboxSync;
  Future<void> _sendQueue = Future.value();
  bool _loading = true;
  bool _loadingOlder = false;
  bool _hasOlder = false;
  String? _error;
  late String? _preparationMessage = widget.preparationMessage;
  DateTime? _nextRelayRetry;
  DateTime? _nextPreparationRetry;

  ChatScreenGateway get _gateway => widget.gateway ?? const ChatScreenGateway();

  bool get _usesMls => widget.relayCoordinator != null;

  bool get _mlsEnabled =>
      _usesMls && _serverGroupPk != null && _mlsGroupId != null;

  bool get _waitingForPeer => widget.relayCoordinator != null && !_mlsEnabled;

  String? get _accountUid => widget.relayCoordinator?.storageScope;

  bool get _active =>
      mounted &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      ModalRoute.of(context)?.isCurrent == true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _composerController.text = widget.sharedMessage ?? '';
    if (widget.gateway == null && widget.relayCoordinator != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_refreshPresence(heartbeat: true));
      });
      _presenceTimer = Timer.periodic(const Duration(seconds: 30), (_) {
        unawaited(_refreshPresence(heartbeat: true));
      });
    }

    if (_usesMls) {
      LocalChatSettings.revision.addListener(_refreshPreferences);
      ChatService.incomingPushSignal.addListener(_onIncomingPush);
      ChatNotificationHelper.activeConversationId = widget.conversationId;
      unawaited(
        ChatNotificationHelper.cancelForConversation(widget.conversationId),
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(_initializeChat());
      });
    } else {
      unawaited(
        ChatNotificationHelper.cancelForConversation(widget.conversationId),
      );
      _load();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute<dynamic> && _route != route) {
      chatRouteObserver.unsubscribe(this);
      _route = route;
      chatRouteObserver.subscribe(this, route);
    }
  }

  void _onIncomingPush() {
    if (!_active || !_storeReady || !_usesMls) return;
    final target = ChatService.incomingPushSignal.value.conversationId;
    if (target == null || target == widget.conversationId) {
      unawaited(_poll());
    }
  }

  void _visibility(bool visible) {
    _routeVisible = visible;
    if (visible) {
      ChatNotificationHelper.activeConversationId = widget.conversationId;
      unawaited(
        ChatNotificationHelper.cancelForConversation(widget.conversationId),
      );
    } else if (ChatNotificationHelper.activeConversationId ==
        widget.conversationId) {
      ChatNotificationHelper.activeConversationId = null;
    }
    unawaited(_applyProtection());
    if (visible && _storeReady) {
      unawaited(_refreshHistory(force: true));
      unawaited(_poll());
      unawaited(_flushPendingReceipts());
    }
  }

  @override
  void didPush() => _visibility(true);
  @override
  void didPushNext() => _visibility(false);
  @override
  void didPopNext() => _visibility(true);
  @override
  void didPop() => _visibility(false);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground =
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    if (state == AppLifecycleState.resumed && _routeVisible) {
      ChatNotificationHelper.activeConversationId = widget.conversationId;
      unawaited(
        ChatNotificationHelper.cancelForConversation(widget.conversationId),
      );
    } else if (state != AppLifecycleState.resumed &&
        ChatNotificationHelper.activeConversationId == widget.conversationId) {
      ChatNotificationHelper.activeConversationId = null;
    }
    unawaited(_applyProtection());
    if (_foreground && _routeVisible && _storeReady) {
      unawaited(_refreshHistory(force: true));
      if (state == AppLifecycleState.resumed) {
        unawaited(_poll());
        unawaited(_flushPendingReceipts());
      }
    }
  }

  @override
  void dispose() {
    _exit = true;
    if (ChatNotificationHelper.activeConversationId == widget.conversationId) {
      ChatNotificationHelper.activeConversationId = null;
    }
    WidgetsBinding.instance.removeObserver(this);
    chatRouteObserver.unsubscribe(this);
    _pollTimer?.cancel();
    _presenceTimer?.cancel();
    _expiryTimer?.cancel();
    LocalChatSettings.revision.removeListener(_refreshPreferences);
    ChatService.incomingPushSignal.removeListener(_onIncomingPush);
    unawaited(_setSecure(false));
    unawaited(_purgeViewed());
    _composerController.dispose();
    super.dispose();
  }

  Future<void> _initializeChat() async {
    try {
      final tipLine = await LocalChatSettings.isTipLine(
        widget.peerUserId,
        uid: _accountUid,
      );
      final preferences = await LocalChatSettings.load(uid: _accountUid);
      if (!mounted) return;
      _tipLine = tipLine;
      _preferences = preferences;
      if (preferences.blockScreenshots && widget.gateway == null) {
        unawaited(
          ChatService.screenshotPreference(
            enabled: true,
            initialize: true,
          ).then<void>((_) {}, onError: (Object _) {}),
        );
      }
    } catch (error, stack) {
      _logChatFailure('load preferences', error, stack);
      if (!mounted) return;
      _chatMessage('Could not load your chat preferences.');
    }
    try {
      final store = await widget.relayCoordinator!.mlsClient.openChatStore();
      if (!mounted) return;
      _store = store;
      await store?.applyDeletions(
        widget.conversationId,
        through: _hiddenThrough,
      );
      _peerSecure = await store?.peerSecure(widget.conversationId) ?? false;
      await _applyProtection();
      await _refreshHistory(force: true);
      await _checkEncryptionNotice();
      final timer = await store?.timer(widget.conversationId);
      final stored = await store?.messages(widget.conversationId) ?? [];
      if (!mounted) return;
      _store = store;
      _timerEvent = timer?.eventId;
      _disappearMode = timer?.mode ?? DisappearMode.off;
      for (final row in stored) {
        final eventId = row['event_id'] as int;
        _seenEvents.add(eventId);
        final expiry = row['expires_at'] as int?;
        final createdAtMs = row['created_at'] as int?;
        final deliveredAtMs = row['delivered_at'] as int?;
        final readAtMs = row['read_at'] as int?;
        final deliveredSent = row['receipt_delivered_sent'] == 1;
        final readSent = row['receipt_read_sent'] == 1;
        if (deliveredSent) _deliveredSentIds.add(eventId);
        if (readSent) _readSentIds.add(eventId);
        _mlsMessages.add(
          _MlsMessage(
            row['body'] as String,
            isLocal: row['is_local'] == 1,
            notice: row['is_notice'] == 1,
            mode:
                DisappearMode.parse(row['disappear_mode']) ?? DisappearMode.off,
            expiresAt: expiry == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(expiry),
            status:
                ChatMessageStatus.parse(row['status']) ??
                ChatMessageStatus.sent,
            createdAt: createdAtMs == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(createdAtMs, isUtc: true),
            deliveredAt: deliveredAtMs == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(
                    deliveredAtMs,
                    isUtc: true,
                  ),
            readAt: readAtMs == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(readAtMs, isUtc: true),
            isRead: row['is_read'] == 1,
            receiptDeliveredSent: deliveredSent,
            receiptReadSent: readSent,
          )..eventId = eventId,
        );
      }
      _scheduleExpiry();
    } catch (error, stack) {
      _logChatFailure('open secure history', error, stack);
      await _applyProtection();
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error =
            'Could not open encrypted chat history on this device. Tap to retry.';
      });
      return;
    }

    await _applyProtection();
    if (!mounted) return;
    setState(() {
      _storeReady = true;
      _loading = false;
    });
    _pollTimer ??= Timer.periodic(const Duration(seconds: 2), (_) {
      if (_active) {
        unawaited(_refreshHistory());
        unawaited(_poll());
      }
    });
    await _poll(reportError: true);
    if (mounted) await _flushPendingReceipts();
    if (mounted &&
        _tipLine &&
        _store != null &&
        _disappearMode != DisappearMode.day) {
      await _changeTimer(DisappearMode.day);
    } else if (mounted &&
        _error == null &&
        _timerEvent == null &&
        _store != null &&
        _preferences.mode != DisappearMode.off) {
      await _changeTimer(_preferences.mode);
    }
    if (_active &&
        _mlsEnabled &&
        widget.sharedMessage != null &&
        !_autoShareAttempted &&
        !_timerSaving &&
        _canSendTip) {
      _autoShareAttempted = true;
      await _send();
    }
  }

  void _logChatFailure(String operation, Object error, StackTrace stack) {
    debugPrint('Private chat could not $operation (${error.runtimeType}).');
    debugPrintStack(stackTrace: stack);
  }

  Future<void> _refreshPreferences() async {
    try {
      final prefs = await LocalChatSettings.load(uid: _accountUid);
      if (!mounted) return;
      _preferences = prefs;
      await _applyProtection();
    } catch (error, stack) {
      _logChatFailure('refresh preferences', error, stack);
      if (mounted) _chatMessage('Could not refresh chat protection settings.');
    }
  }

  Future<void> _protectionQueue = Future.value();

  Future<void> _setSecure(bool enabled) {
    if (!ChatScreenProtection.supported) return Future.value();
    _protectionQueue = _protectionQueue.then((_) async {
      final secure = enabled && !_exit && _routeVisible && _foreground;
      if (_secure == secure && !_exit) return;
      try {
        await ChatScreenProtection.set(_protectionOwner, secure);
        _secure = secure;
      } catch (error, stack) {
        _logChatFailure('set screenshot protection', error, stack);
        try {
          await ChatScreenProtection.set(_protectionOwner, false);
          _secure = false;
        } catch (error, stack) {
          _logChatFailure('clear screenshot protection', error, stack);
        }
        if (mounted && !_exit) {
          _chatMessage('Android screenshot protection is unavailable.');
        }
      }
    });
    return _protectionQueue;
  }

  Future<void> _applyProtection() => _setSecure(
    ChatScreenProtection.shouldProtect(
      peerBlocksScreenshots: _peerSecure,
      disappearingMessages:
          _disappearMode != DisappearMode.off ||
          _mlsMessages.any((message) => message.mode != DisappearMode.off),
      routeVisible: _routeVisible && _foreground,
    ),
  );

  Future<void> _checkEncryptionNotice() async {
    if (_noticeChecked || !_mlsEnabled || _store == null) return;
    _noticeChecked = true;
    final first = await _store!.markEncryptionNotice(widget.conversationId);
    if (mounted) setState(() => _showEncryptionNotice = first);
  }

  Future<void> _refreshHistory({bool force = false}) async {
    if (widget.gateway != null || !mounted || _exit) return;
    if (_historySync case final existing?) return existing;
    final now = DateTime.now();
    if (!force &&
        _historyCheckedAt != null &&
        now.difference(_historyCheckedAt!) < const Duration(seconds: 5)) {
      return;
    }
    _historyCheckedAt = now;
    final sync = _readHistory();
    _historySync = sync;
    try {
      await sync;
    } finally {
      _historySync = null;
    }
  }

  Future<void> _readHistory() async {
    try {
      List<dynamic> recalls;
      do {
        final data = await ChatService.history(
          widget.conversationId,
          afterRecallId: _recallCursor,
        ).timeout(const Duration(seconds: 5));
        if (!mounted || _exit) return;
        final peerSecure = data['peer_blocks_screenshots'] == true;
        if (_peerSecure != peerSecure) {
          _peerSecure = peerSecure;
          await _applyProtection();
          await _store?.setPeerSecure(widget.conversationId, peerSecure);
        }
        final through = (data['through_event_id'] as num?)?.toInt() ?? 0;
        recalls = data['recalls'] as List<dynamic>? ?? const [];
        final ids = [
          for (final row in recalls) (row['event_id'] as num).toInt(),
        ];
        if (through > _hiddenThrough || ids.isNotEmpty) {
          _recalls.addAll(ids);
          if (through > _hiddenThrough) _hiddenThrough = through;
          if (mounted) {
            setState(
              () => _mlsMessages.removeWhere(
                (message) =>
                    message.eventId != null &&
                    (message.eventId! <= _hiddenThrough ||
                        _recalls.contains(message.eventId)),
              ),
            );
          }
          await _store?.applyDeletions(
            widget.conversationId,
            through: through,
            eventIds: ids,
          );
        }
        if (recalls.isNotEmpty) {
          _recallCursor = (recalls.last['id'] as num).toInt();
        }
      } while (recalls.length == 100 && mounted && !_exit);
    } catch (error, stack) {
      _logChatFailure('refresh chat controls', error, stack);
    }
  }

  Future<void> _deleteMessage(_MlsMessage message) async {
    final id = message.eventId;
    if (id == null && !message.failed) return;
    final everyone = await showModalBottomSheet<bool>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('Delete message')),
            ListTile(
              title: const Text('Delete for me'),
              onTap: () => Navigator.pop(sheet, false),
            ),
            if (message.isLocal && id != null && message.sent && _mlsEnabled)
              ListTile(
                title: const Text('Delete for everyone'),
                onTap: () => Navigator.pop(sheet, true),
              ),
          ],
        ),
      ),
    );
    if (!mounted || everyone == null) return;
    try {
      if (id != null) {
        if (everyone) await _gateway.recallMessage(widget.conversationId, id);
        await _store?.deleteMessage(widget.conversationId, id);
        _recalls.add(id);
      }
      if (mounted) {
        setState(() => _mlsMessages.remove(message));
        await _applyProtection();
      }
    } catch (_) {
      if (mounted) _chatMessage('Could not delete the message.');
    }
  }

  DateTime? _expires(DisappearMode mode) {
    final lifetime = mode.lifetime;
    return lifetime == null ? null : DateTime.now().add(lifetime);
  }

  Future<bool> _persist(int eventId, _MlsMessage message) async {
    message.eventId = eventId;
    if (eventId <= _hiddenThrough ||
        _recalls.contains(eventId) ||
        (_exit && message.mode == DisappearMode.afterViewing)) {
      return false;
    }
    final saved = await _store?.saveMessage(
      widget.conversationId,
      eventId,
      message.plaintext,
      local: message.isLocal,
      mode: message.mode,
      expires: message.expiresAt,
      notice: message.notice,
      status: message.status,
      createdAt: message.createdAt,
      deliveredAt: message.deliveredAt,
      readAt: message.readAt,
      isRead: message.isRead,
      receiptDeliveredSent: message.receiptDeliveredSent,
      receiptReadSent: message.receiptReadSent,
    );
    // A navigation pop can occur while the database write is in flight.
    if (_exit && message.mode == DisappearMode.afterViewing) {
      await _purgeViewed();
    }
    return saved ?? true;
  }

  Future<void> _purgeViewed() async {
    try {
      await _store?.purgeViewed(widget.conversationId);
    } catch (_) {
      // The stored expiry still applies on the next database open.
    }
  }

  void _scheduleExpiry() {
    _expiryTimer?.cancel();
    final now = DateTime.now();
    DateTime? next;
    _mlsMessages.removeWhere((message) {
      final expiry = message.expiresAt;
      if (expiry == null) return false;
      if (!expiry.isAfter(now)) return true;
      if (next == null || expiry.isBefore(next!)) next = expiry;
      return false;
    });
    if (next case final expiry?) {
      _expiryTimer = Timer(expiry.difference(now), () async {
        if (!mounted) return;
        setState(_scheduleExpiry);
        await _applyProtection();
        try {
          await _store?.purgeExpired();
        } catch (_) {
          // Expiry is also enforced whenever history is reopened.
        }
      });
    }
  }

  Future<void> _receiveMessage(int eventId, String text) async {
    if (_seenEvents.contains(eventId) ||
        eventId <= _hiddenThrough ||
        _recalls.contains(eventId)) {
      return;
    }
    final payload = ChatWireMessage.decode(text);
    final String body;
    final DisappearMode mode;
    final DateTime createdAt;
    switch (payload) {
      case ChatTimerControlPayload(:final mode):
        await _applyTimer(mode, eventId);
        _seenEvents.add(eventId);
        return;
      case ChatReceiptControlPayload():
        await _applyIncomingReceipt(payload);
        _seenEvents.add(eventId);
        return;
      case ChatUnknownControlPayload():
        _seenEvents.add(eventId);
        return;
      case ChatTextPayload(body: final decodedBody, mode: final decodedMode, :final sentAt):
        body = decodedBody;
        mode = text.startsWith(ChatWireMessage.wirePrefix)
            ? decodedMode
            : _disappearMode;
        createdAt = sentAt ?? DateTime.now().toUtc();
    }
    final viewedNow = _active;
    final message = _MlsMessage(
      body,
      isLocal: false,
      mode: mode,
      expiresAt: _expires(mode),
      status: ChatMessageStatus.delivered,
      createdAt: createdAt,
      isRead: viewedNow,
    );
    if (!await _persist(eventId, message)) return;
    if (!mounted || !_seenEvents.add(eventId) || _recalls.contains(eventId)) {
      return;
    }
    _mlsMessages.add(message);
    _scheduleExpiry();
    await _applyProtection();
    if (mounted) {
      setState(() {
        _loading = false;
        _error = null;
      });
    }
    unawaited(_sendDeliveredReceipts([eventId]));
    if (viewedNow) {
      if (_preferences.readReceipts) {
        unawaited(_sendReadReceipts([eventId]));
      } else {
        unawaited(_markLocallyRead([eventId]));
      }
    }
  }

  Future<void> _applyIncomingReceipt(ChatReceiptControlPayload payload) async {
    final target = payload.receiptType.targetStatus;
    try {
      await _store?.applyReceipt(
        widget.conversationId,
        receiptType: payload.receiptType,
        messageIds: payload.messageIds,
        timestamp: payload.sentAt,
      );
    } catch (error, stack) {
      _logChatFailure('apply incoming receipt', error, stack);
    }
    final idSet = payload.messageIds.toSet();
    var changed = false;
    for (final item in _mlsMessages) {
      if (!item.isLocal || item.notice || item.eventId == null) continue;
      if (!idSet.contains(item.eventId)) continue;
      if (!item.status.canAdvanceTo(target)) continue;
      item.status = item.status.advanceTo(target);
      if (target == ChatMessageStatus.delivered) {
        item.deliveredAt ??= payload.sentAt;
      } else if (target == ChatMessageStatus.read) {
        item.deliveredAt ??= payload.sentAt;
        item.readAt ??= payload.sentAt;
      }
      changed = true;
    }
    if (changed && mounted) setState(() {});
  }

  Future<void> _flushPendingReceipts() async {
    if (!_mlsEnabled || !_storeReady || _exit) return;
    final pendingDelivered = <int>[];
    final pendingRead = <int>[];
    for (final item in _mlsMessages) {
      final id = item.eventId;
      if (item.isLocal || item.notice || id == null || id <= 0) continue;
      if (!item.receiptDeliveredSent && !_deliveredSentIds.contains(id)) {
        pendingDelivered.add(id);
      }
      if (!item.isRead && !item.receiptReadSent && !_readSentIds.contains(id)) {
        pendingRead.add(id);
      }
    }
    if (pendingDelivered.isNotEmpty) {
      unawaited(_sendDeliveredReceipts(pendingDelivered));
    }
    if (_active && pendingRead.isNotEmpty) {
      if (_preferences.readReceipts) {
        unawaited(_sendReadReceipts(pendingRead));
      } else {
        await _markLocallyRead(pendingRead);
      }
    }
  }

  Future<void> _onDecryptError(int eventId, String reason) async {
    if (_seenEvents.contains(eventId) ||
        eventId <= _hiddenThrough ||
        _recalls.contains(eventId)) {
      return;
    }
    final notice = _MlsMessage(
      'A message could not be decrypted on this device.',
      isLocal: false,
      notice: true,
      isRead: true,
      receiptDeliveredSent: true,
      receiptReadSent: true,
    );
    if (!await _persist(eventId, notice)) return;
    if (!mounted || !_seenEvents.add(eventId) || _recalls.contains(eventId)) {
      return;
    }
    setState(() {
      _mlsMessages.add(notice);
      _loading = false;
      _error = null;
    });
  }

  Future<void> _sendDeliveredReceipts(List<int> rawIds) async {
    if (!_mlsEnabled || _exit) return;
    final ids = [
      for (final id in rawIds.toSet())
        if (id > 0 && _deliveredSentIds.add(id)) id,
    ];
    if (ids.isEmpty) return;
    final wire = ChatWireMessage.encodeReceipt(
      receiptType: ChatReceiptType.delivered,
      messageIds: ids,
    );
    final send = _sendQueue.then((_) async {
      try {
        await _sendWithRecovery(wire, suppressPush: true);
        for (final item in _mlsMessages) {
          if (item.eventId != null && ids.contains(item.eventId)) {
            item.receiptDeliveredSent = true;
          }
        }
        await _store?.markDeliveredReceiptsSent(widget.conversationId, ids);
      } catch (error, stack) {
        if (!ChatService.hasRelayError(error, 'chat_wire_upgrade_required')) {
          _deliveredSentIds.removeAll(ids);
        }
        _logChatFailure('send delivered receipt', error, stack);
      }
    });
    _sendQueue = send;
    await send;
  }

  Future<void> _sendReadReceipts(List<int> rawIds) async {
    if (!_mlsEnabled || _exit || !_preferences.readReceipts) return;
    final ids = [
      for (final id in rawIds.toSet())
        if (id > 0 && _readSentIds.add(id)) id,
    ];
    if (ids.isEmpty) return;
    final wire = ChatWireMessage.encodeReceipt(
      receiptType: ChatReceiptType.read,
      messageIds: ids,
    );
    final send = _sendQueue.then((_) async {
      if (!_preferences.readReceipts) {
        _readSentIds.removeAll(ids);
        return;
      }
      try {
        await _sendWithRecovery(wire, suppressPush: true);
        for (final item in _mlsMessages) {
          if (item.eventId != null && ids.contains(item.eventId)) {
            item.receiptReadSent = true;
            item.isRead = true;
          }
        }
        await _store?.markReadReceiptsSent(widget.conversationId, ids);
      } catch (error, stack) {
        if (!ChatService.hasRelayError(error, 'chat_wire_upgrade_required')) {
          _readSentIds.removeAll(ids);
        }
        _logChatFailure('send read receipt', error, stack);
      }
    });
    _sendQueue = send;
    await send;
  }

  Future<void> _markLocallyRead(List<int> rawIds) async {
    final ids = rawIds.toSet().where((id) => id > 0).toList();
    if (ids.isEmpty) return;
    for (final item in _mlsMessages) {
      if (item.eventId != null && ids.contains(item.eventId)) {
        item.isRead = true;
      }
    }
    try {
      await _store?.markIncomingRead(widget.conversationId, ids);
    } catch (error, stack) {
      _logChatFailure('mark messages locally read', error, stack);
    }
  }

  Future<void> _applyTimer(DisappearMode mode, int eventId) async {
    final current = _timerEvent;
    if (current != null && current > eventId) return;
    await _store?.setTimer(widget.conversationId, mode, eventId);
    if ((_timerEvent ?? 0) > eventId) return;
    _timerEvent = eventId;
    _disappearMode = mode;
    final notice = _MlsMessage(
      'Disappearing messages set to ${mode.label}',
      isLocal: false,
      notice: true,
    );
    await _persist(eventId, notice);
    await _applyProtection();
    if (!mounted || !_seenEvents.add(eventId)) return;
    setState(() => _mlsMessages.add(notice));
  }

  Future<void> _changeTimer(DisappearMode mode) async {
    if (_timerSaving || _store == null || mode == _disappearMode) return;
    setState(() => _timerSaving = true);
    final send = _sendQueue.then((_) async {
      try {
        final result = await _sendWithRecovery(
          ChatWireMessage.encodeTimer(mode),
          suppressPush: true,
        );
        await _applyTimer(mode, (result['event_id'] as num).toInt());
      } catch (error, stack) {
        _logChatFailure('change the disappearance timer', error, stack);
        await _applyProtection();
        if (mounted) {
          _chatMessage(
            ChatService.hasRelayError(error, 'chat_wire_upgrade_required')
                ? 'All chat devices need the latest Journoist version to use disappearing messages.'
                : 'Could not update disappearing messages.',
          );
        }
      } finally {
        if (mounted) setState(() => _timerSaving = false);
      }
    });
    _sendQueue = send;
    await send;
  }

  void _chatMessage(String text) {
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _refreshSecurity() async {
    final groupId = _mlsGroupId;
    if (groupId == null) return;
    try {
      final security = await widget.relayCoordinator!.groupSecurity(groupId);
      if (!mounted || !identical(groupId, _mlsGroupId)) return;
      final trust = await _store?.trust(
        widget.conversationId,
        security.fingerprint,
      );
      if (!mounted || !identical(groupId, _mlsGroupId)) return;
      if (_security?.number == security.number &&
          _verified == trust?.verified &&
          _keyChanged == trust?.changed) {
        return;
      }
      setState(() {
        _security = security;
        _verified = trust?.verified == true;
        _keyChanged = trust?.changed == true;
        _preparationMessage = null;
      });
    } catch (_) {
      if (mounted && _security != null) {
        setState(() {
          _security = null;
          _verified = false;
        });
      }
    }
  }

  Future<void> _openSecurity() async {
    await _refreshSecurity();
    if (!mounted) return;
    final security = _security;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => StatefulBuilder(
        builder: (sheet, update) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 10,
              children: [
                Text(
                  'Chat Security & Verification',
                  style: Theme.of(sheet).textTheme.titleLarge,
                ),
                const Text('End-to-end encrypted'),
                const Text('MLS \u00B7 RFC 9420'),
                if (_tipLine && !_verified)
                  ListTile(
                    leading: const Icon(Icons.verified_user_outlined),
                    title: const Text(
                      'Compare the Safety Number before sending your tip',
                    ),
                    onTap: _openSecurity,
                  ),
                if (_tipLine && _disappearMode != DisappearMode.day)
                  ListTile(
                    title: const Text(
                      'Enable 24-hour disappearing messages to send a tip',
                    ),
                    onTap: _storeReady && !_timerSaving
                        ? () => _changeTimer(DisappearMode.day)
                        : null,
                  ),
                if (_keyChanged)
                  const Text(
                    'Chat keys changed. Compare the safety number again.',
                  ),
                if (security == null)
                  const Text(
                    'The safety number becomes available after this device joins the MLS group.',
                  )
                else ...[
                  const Text(
                    'Compare this safety number with your contact in person or through a trusted channel.',
                  ),
                  SelectableText(
                    security.number,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontWeight: FontWeight.bold,
                      fontSize: 19,
                    ),
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.copy),
                    label: const Text('Copy safety number'),
                    onPressed: () =>
                        Clipboard.setData(ClipboardData(text: security.number)),
                  ),
                  const Text('Active peer devices'),
                  for (final id in security.peerDeviceIds) SelectableText(id),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Mark as Verified'),
                    value: _verified,
                    onChanged: _store == null
                        ? null
                        : (verified) async {
                            try {
                              await _refreshSecurity();
                              if (!mounted || !sheet.mounted) return;
                              if (security.number != _security?.number) {
                                Navigator.pop(sheet);
                                _chatMessage(
                                  'Chat security changed. Reopen verification to compare the new number.',
                                );
                                return;
                              }
                              await _store!.setVerified(
                                widget.conversationId,
                                verified ? security.fingerprint : null,
                              );
                              await _refreshSecurity();
                              if (sheet.mounted) update(() {});
                            } catch (_) {
                              if (mounted) {
                                _chatMessage(
                                  'Could not save the verification setting.',
                                );
                              }
                            }
                          },
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _poll({bool reportError = false}) async {
    final active = _mailboxSync;
    if (active != null) return active;
    if (!_active || !_storeReady) return;
    final sync = _syncCurrentGroup(reportError: reportError);
    _mailboxSync = sync;
    try {
      await sync;
    } finally {
      _mailboxSync = null;
    }
  }

  void _useGroup(RelayGroup group) {
    if (!mounted || group.serverGroupPk == _serverGroupPk) return;
    setState(() {
      _serverGroupPk = group.serverGroupPk;
      _mlsGroupId = group.mlsGroupId;
      _security = null;
      _verified = false;
      _error = null;
    });
  }

  Future<void> _syncCurrentGroup({
    required bool reportError,
    int groupHop = 0,
  }) async {
    final coordinator = widget.relayCoordinator!;
    final now = DateTime.now();
    bool canRetry(DateTime? after) =>
        reportError || after == null || !now.isBefore(after);
    try {
      if (coordinator.storageScope case final uid?
          when !coordinator.relayReady) {
        if (!canRetry(_nextRelayRetry)) return;
        _nextRelayRetry = now.add(const Duration(seconds: 15));
        await coordinator.ensureRegisteredAndPublished(userId: uid);
        if (!_active) return;
      }

      final retryPreparation = canRetry(_nextPreparationRetry);
      if (!_mlsEnabled || (_preparationMessage != null && retryPreparation)) {
        final session = await ChatSession.lookup(
          widget.peerUserId,
          deviceId: coordinator.deviceId,
        );
        if (!_active ||
            session == null ||
            session.id != widget.conversationId) {
          return;
        }
        var group = session.group;
        if (retryPreparation &&
            session.needsBootstrap &&
            session.peerDevices.isNotEmpty) {
          _nextPreparationRetry = now.add(const Duration(seconds: 15));
          group = await session.prepareGroup(coordinator, forSend: false);
          if (!_active) return;
        }
        if (group == null) return;
        _useGroup(group);
      }
      final groupPk = _serverGroupPk!;
      final latest = await coordinator.syncMailbox(
        serverGroupPk: groupPk,
        mlsGroupId: _mlsGroupId!,
        isActive: () => _active && _serverGroupPk == groupPk,
        onMessage: _receiveMessage,
        onDecryptError: _onDecryptError,
      );
      if (!_active || _serverGroupPk != groupPk) return;
      if (latest != null && latest.serverGroupPk != groupPk) {
        _useGroup(latest);
        if (groupHop < 2 && _active) {
          await _syncCurrentGroup(
            reportError: reportError,
            groupHop: groupHop + 1,
          );
          return;
        }
      }
      await _checkEncryptionNotice();
      await _refreshSecurity();
      await _applyProtection();
      if (!mounted) return;
      if (_error != null || _loading || _preparationMessage != null) {
        setState(() {
          _loading = false;
          _error = null;
          if (_mlsEnabled) _preparationMessage = null;
        });
      }
    } catch (error, stack) {
      if (ChatSession.canOpenWithLocalHistory(error)) {
        final message = ChatSession.connectionMessage(error);
        if (mounted && _preparationMessage != message) {
          setState(() => _preparationMessage = message);
        }
        return;
      }
      _logChatFailure('sync private messages', error, stack);
      if (!mounted) return;
      final friendly = switch (error) {
        _ when MlsRelayCoordinator.isMissingLocalGroup(error) =>
          'The encryption session needs to reconnect. Tap to retry.',
        CryptoException() =>
          'This device could not decrypt a private message. Retry and check the Safety Number.',
        _ =>
          'Could not sync private messages. Check your connection and retry.',
      };
      if (_loading || (reportError && _mlsMessages.isEmpty)) {
        await _applyProtection();
        if (!mounted) return;
        setState(() {
          _loading = false;
          _error = friendly;
        });
      } else if (error is CryptoException ||
          MlsRelayCoordinator.isMissingLocalGroup(error)) {
        if (_preparationMessage != friendly) {
          setState(() => _preparationMessage = friendly);
        }
      }
    }
  }

  Future<Map<String, dynamic>> _sendWithRecovery(
    String text, {
    bool suppressPush = false,
  }) async {
    final coordinator = widget.relayCoordinator!;
    Future<Map<String, dynamic>> send([RelayGroup? group]) =>
        coordinator.sendEncryptedMessage(
          serverGroupPk: group?.serverGroupPk ?? _serverGroupPk!,
          mlsGroupId: group?.mlsGroupId ?? _mlsGroupId!,
          plaintext: text,
          chatWireVersion: text.startsWith(ChatWireMessage.wirePrefix) ? 2 : 1,
          suppressPush: suppressPush,
        );

    await _mailboxSync;
    for (var attempt = 0; attempt < 2; attempt++) {
      if (await coordinator.hasLocalGroup(_mlsGroupId!)) {
        try {
          return await send();
        } catch (error) {
          if (!ChatSession.needsRecovery(error)) rethrow;
        }
      }
      if (attempt == 0) {
        final previousGroup = _serverGroupPk;
        await _poll();
        if (_serverGroupPk != previousGroup) await _poll();
      }
    }

    if (!_active) throw StateError('The private conversation was closed.');
    final session = await ChatSession.lookup(
      widget.peerUserId,
      deviceId: coordinator.deviceId,
    );
    if (session == null || session.id != widget.conversationId) {
      throw StateError('The private conversation is no longer available.');
    }
    final latest = session.group;
    if (latest != null &&
        latest.serverGroupPk != _serverGroupPk &&
        !session.needsBootstrap) {
      _useGroup(latest);
      await _poll();
      if (await coordinator.hasLocalGroup(_mlsGroupId!)) return send();
    }
    final group = await session.bootstrap(coordinator);
    _useGroup(group);
    return send(group);
  }

  Future<void> _load() async {
    if (_usesMls) {
      if (!_storeReady) {
        setState(() => _loading = true);
        return _initializeChat();
      }
      return _poll(reportError: true);
    }
    if (_waitingForPeer || _loadingOlder) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final messages = await _gateway.fetchMessages(
        conversationId: widget.conversationId,
        limit: _pageSize,
      );
      if (!mounted) return;
      setState(() {
        _messages = messages;
        _hasOlder = messages.length == _pageSize;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _send() async {
    if (!_mlsEnabled) return;
    final text = _composerController.text.trim();
    if (text.isEmpty) return;
    if (!_storeReady || _timerSaving || !_canSendTip) return;
    final mode = _disappearMode;
    if (mode != DisappearMode.off && _store == null) return;
    final expires = _expires(mode);
    final message = _MlsMessage(
      text,
      isLocal: true,
      expiresAt: expires,
      mode: mode,
      status: ChatMessageStatus.sending,
      createdAt: DateTime.now().toUtc(),
    );
    _composerController.clear();
    setState(() {
      _mlsMessages.add(message);
      _loading = false;
      _error = null;
    });
    _scheduleExpiry();
    final send = _sendQueue.then((_) async {
      try {
        final wire = ChatWireMessage.encodeText(text, mode: mode);
        final result = await _sendWithRecovery(wire);
        if (mounted) {
          setState(() {
            message.status = message.status.advanceTo(ChatMessageStatus.sent);
          });
        } else {
          message.status = message.status.advanceTo(ChatMessageStatus.sent);
        }
        final eventId = (result['event_id'] as num).toInt();
        await _persist(eventId, message);
      } catch (error) {
        if (!mounted) return;
        if (!message.sent) setState(() => message.failed = true);
        _chatMessage(
          message.sent
              ? 'Could not save this private message on this device.'
              : ChatService.hasRelayError(error, 'chat_wire_upgrade_required')
              ? 'All chat devices need the latest Journoist version to use disappearing messages.'
              : ChatSession.connectionMessage(error) ??
                    'Could not reconnect to the encrypted conversation. Try again.',
        );
      } finally {
        if (mounted &&
            _active &&
            widget.sharedMessage != null &&
            message.sent) {
          Navigator.of(context).pop(true);
        }
      }
    });
    _sendQueue = send;
    await send;
  }

  Future<void> _loadOlder() async {
    if (_loadingOlder || !_hasOlder || _messages.isEmpty) return;
    final oldestId = _messages.first['id']?.toString();
    if (oldestId == null || oldestId.isEmpty) {
      setState(() => _hasOlder = false);
      return;
    }
    setState(() => _loadingOlder = true);
    try {
      final older = await _gateway.fetchMessages(
        conversationId: widget.conversationId,
        before: oldestId,
        limit: _pageSize,
      );
      if (!mounted) return;
      setState(() {
        final knownIds = _messages
            .map((message) => message['id']?.toString())
            .toSet();
        final uniqueOlder = older
            .where((message) => !knownIds.contains(message['id']?.toString()))
            .toList();
        _messages = [...uniqueOlder, ..._messages];
        _hasOlder = older.length == _pageSize;
        _loadingOlder = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _loadingOlder = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(HumanErrorMapper.toUserMessage(error)),
        ),
      );
    }
  }

  String _statusLabel(Map<String, dynamic> message) {
    final status = message['delivery_status']?.toString();
    return switch (status) {
      'delivered' => 'Delivered',
      'read' => 'Read',
      'stored' => 'Sent to server',
      _ => 'Encrypted message',
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title),
            DefaultTextStyle(
              style: theme.textTheme.labelSmall ?? const TextStyle(),
              child: ChatActivityLabel(
                peerActiveAt: _presence?['peer_active_at'],
                showOlderActivity: true,
              ),
            ),
          ],
        ),
        actions: [
          if (_mlsEnabled)
            IconButton(
              tooltip: 'Chat Security & Verification',
              icon: const Icon(Icons.info_outline),
              onPressed: _openSecurity,
            ),
          if (_mlsEnabled)
            PopupMenuButton<DisappearMode>(
              tooltip: 'Disappearing messages',
              enabled: _store != null && !_timerSaving,
              icon: Icon(
                _disappearMode == DisappearMode.off
                    ? Icons.timer_off_outlined
                    : Icons.timer_outlined,
              ),
              onSelected: _changeTimer,
              itemBuilder: (_) => [
                for (final mode in DisappearMode.values)
                  if (!_tipLine || mode == DisappearMode.day)
                    CheckedPopupMenuItem(
                      value: mode,
                      checked: _disappearMode == mode,
                      child: Text(mode.label),
                    ),
              ],
            ),
          if (_presence != null)
            PopupMenuButton<bool>(
              tooltip: 'Chat options',
              onSelected: (value) => _refreshPresence(enabled: value),
              itemBuilder: (_) => [
                CheckedPopupMenuItem(
                  checked: _presence?['conversation_enabled'] == true,
                  value: _presence?['conversation_enabled'] != true,
                  child: const Text('Show active status in this chat'),
                ),
              ],
            ),
          IconButton(
            tooltip: 'Reload messages',
            onPressed: _loading || _loadingOlder ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Column(
        children: [
          if (!_mlsEnabled || _showEncryptionNotice)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              color: theme.colorScheme.surfaceContainerHighest,
              child: Row(
                children: [
                  Icon(
                    _mlsEnabled
                        ? Icons.lock_rounded
                        : Icons.lock_outline_rounded,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _mlsEnabled
                          ? (_verified
                                ? 'End-to-end encrypted \u00B7 Verified'
                                : 'End-to-end encrypted')
                          : _waitingForPeer
                          ? (_preparationMessage ??
                                'Waiting for ${widget.title} to open Private chats on their device')
                          : 'Message decryption is not enabled yet. Message contents are intentionally hidden.',
                    ),
                  ),
                ],
              ),
            ),
          if (_mlsEnabled && _preparationMessage != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Text(
                _preparationMessage!,
                style: theme.textTheme.bodySmall,
              ),
            ),
          if (_keyChanged)
            const ListTile(
              leading: Icon(Icons.warning_amber_rounded),
              title: Text(
                'Chat keys changed. Compare the safety number again.',
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: JournoistLoader())
                : _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_error!, textAlign: TextAlign.center),
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            onPressed: _load,
                            icon: const Icon(Icons.refresh),
                            label: const Text('Retry'),
                          ),
                        ],
                      ),
                    ),
                  )
                : _usesMls
                ? (_mlsMessages.isEmpty
                      ? const Center(child: Text('No encrypted messages yet.'))
                      : ListView.separated(
                          padding: const EdgeInsets.all(16),
                          reverse: true,
                          itemCount: _mlsMessages.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: 10),
                          itemBuilder: (context, index) {
                            final item =
                                _mlsMessages[_mlsMessages.length - 1 - index];
                            if (item.notice) {
                              return Center(
                                child: Text(
                                  item.plaintext,
                                  style: theme.textTheme.labelMedium,
                                ),
                              );
                            }
                            return Align(
                              alignment: item.isLocal
                                  ? Alignment.centerRight
                                  : Alignment.centerLeft,
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 320,
                                ),
                                child: GestureDetector(
                                  onLongPress: () => _deleteMessage(item),
                                  child: Card(
                                    color: item.isLocal
                                        ? theme.colorScheme.primaryContainer
                                        : null,
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        12,
                                        10,
                                        12,
                                        8,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.end,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Align(
                                            alignment: Alignment.centerLeft,
                                            widthFactor: 1,
                                            child: ChatMessageText(
                                              item.plaintext,
                                              linkPolicy: widget.linkPolicy,
                                              onOpenDrop: widget.onOpenDrop,
                                              launchExternal:
                                                  widget.launchExternal,
                                            ),
                                          ),
                                          if (item.isLocal ||
                                              item.createdAt != null) ...[
                                            const SizedBox(height: 4),
                                            ChatMessageMeta(
                                              isLocal: item.isLocal,
                                              timestamp: item.createdAt,
                                              status: item.status,
                                              failed: item.failed,
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ))
                : _messages.isEmpty
                ? const Center(
                    child: Text('No messages in this conversation yet.'),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(16),
                    itemCount: _messages.length + (_hasOlder ? 1 : 0),
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      if (_hasOlder && index == 0) {
                        return Center(
                          child: TextButton.icon(
                            onPressed: _loadingOlder ? null : _loadOlder,
                            icon: _loadingOlder
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: JournoistLoader(size: 18),
                                  )
                                : const Icon(Icons.history_rounded),
                            label: Text(
                              _loadingOlder
                                  ? 'Loading older messages…'
                                  : 'Load older messages',
                            ),
                          ),
                        );
                      }
                      final message = _messages[index - (_hasOlder ? 1 : 0)];
                      final timestamp = DateTime.tryParse(
                        message['created_at']?.toString() ?? '',
                      )?.toLocal();
                      return Align(
                        alignment: Alignment.centerLeft,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 320),
                          child: Card(
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(
                                    Icons.enhanced_encryption_outlined,
                                    color: theme.colorScheme.primary,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        const Text(
                                          'Encrypted message',
                                          style: TextStyle(
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          _statusLabel(message),
                                          style: theme.textTheme.bodySmall,
                                        ),
                                        if (timestamp != null) ...[
                                          const SizedBox(height: 4),
                                          Text(
                                            timestamp.toString(),
                                            style: theme.textTheme.labelSmall,
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: theme.dividerColor)),
              ),
              child: _mlsEnabled
                  ? Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _composerController,
                            textInputAction: TextInputAction.send,
                            onSubmitted: (_) => _send(),
                            decoration: const InputDecoration(
                              hintText: 'Write an encrypted message…',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton.filled(
                          onPressed: _storeReady && !_timerSaving && _canSendTip
                              ? _send
                              : null,
                          icon: const Icon(Icons.send_rounded),
                        ),
                      ],
                    )
                  : _waitingForPeer
                  ? const SizedBox.shrink()
                  : const Text(
                      'Sending is unavailable for this conversation.',
                      textAlign: TextAlign.center,
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
