// Read-only reference file copied from the Flutter app's local SQLCipher store
// (Release 059). Import paths are adjusted for this package; logic is
// unchanged. It depends on Flutter plugins and is excluded from `dart analyze`
// and the pure-Dart test suite. Review it by reading the code.
import 'dart:async';

import 'package:journoist_crypto/journoist_crypto.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';

typedef ChatTimerState = ({DisappearMode mode, int? eventId});
typedef ChatTrustState = ({bool verified, bool changed});

/// Application data lives in its own per-account SQLCipher database so the
/// OpenMLS storage schema remains owned by the protocol engine.
class LocalChatStore {
  LocalChatStore._(this._db);

  final Database _db;
  Timer? _purgeTimer;

  static Future<LocalChatStore> open(String path, String key) async {
    final db = await openDatabase(
      path,
      password: key,
      version: 3,
      onUpgrade: (db, from, _) async {
        if (from < 2) await _createHistoryTables(db);
        if (from < 3) await _ensureMessageColumns(db);
      },
      onConfigure: (db) async {
        await db.rawQuery('PRAGMA secure_delete = ON');
      },
      onCreate: (db, _) async {
        await db.execute('''
          CREATE TABLE chat_settings (
            conversation_id TEXT PRIMARY KEY,
            disappear_mode TEXT NOT NULL DEFAULT 'off',
            timer_event_id INTEGER,
            verified_fingerprint TEXT,
            key_changed INTEGER NOT NULL DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE chat_messages (
            conversation_id TEXT NOT NULL,
            event_id INTEGER NOT NULL,
            body TEXT NOT NULL,
            is_local INTEGER NOT NULL,
            is_notice INTEGER NOT NULL,
            disappear_mode TEXT NOT NULL,
            expires_at INTEGER,
            status TEXT NOT NULL DEFAULT 'sent',
            created_at INTEGER,
            delivered_at INTEGER,
            read_at INTEGER,
            receipt_delivered_sent INTEGER NOT NULL DEFAULT 0,
            receipt_read_sent INTEGER NOT NULL DEFAULT 0,
            is_read INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (conversation_id, event_id)
          )
        ''');
        await db.execute(
          'CREATE INDEX chat_message_expiry ON chat_messages (expires_at)',
        );
        await _createHistoryTables(db);
      },
    );
    await _ensureMessageColumns(db);
    final store = LocalChatStore._(db);
    try {
      await store.purgeExpired();
    } catch (_) {
      await db.close();
      rethrow;
    }
    store._purgeTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      unawaited(store.purgeExpired().catchError((Object _) {}));
    });
    return store;
  }

  static Future<void> _ensureMessageColumns(Database db) async {
    final rows = await db.rawQuery('PRAGMA table_info(chat_messages)');
    final existing = <String>{
      for (final row in rows)
        if (row['name'] is String) row['name'] as String,
    };
    const additions = <(String, String)>[
      ('status', "TEXT NOT NULL DEFAULT 'sent'"),
      ('created_at', 'INTEGER'),
      ('delivered_at', 'INTEGER'),
      ('read_at', 'INTEGER'),
      ('receipt_delivered_sent', 'INTEGER NOT NULL DEFAULT 0'),
      ('receipt_read_sent', 'INTEGER NOT NULL DEFAULT 0'),
      ('is_read', 'INTEGER NOT NULL DEFAULT 0'),
    ];
    for (final (name, definition) in additions) {
      if (!existing.contains(name)) {
        await db.execute(
          'ALTER TABLE chat_messages ADD COLUMN $name $definition',
        );
      }
    }
  }

  static Future<void> _createHistoryTables(Database db) async {
    await db.execute('''
      CREATE TABLE chat_history_state (
        conversation_id TEXT PRIMARY KEY,
        through_event_id INTEGER NOT NULL DEFAULT 0,
        peer_secure INTEGER,
        notice_seen INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE chat_removed_messages (
        conversation_id TEXT NOT NULL,
        event_id INTEGER NOT NULL,
        PRIMARY KEY (conversation_id, event_id)
      )
    ''');
  }

  Future<bool> markEncryptionNotice(String id) async {
    final count = await _db.rawUpdate(
      '''
      INSERT INTO chat_history_state (conversation_id, notice_seen) VALUES (?, 1)
      ON CONFLICT(conversation_id) DO UPDATE SET notice_seen = 1 WHERE notice_seen = 0
    ''',
      [id],
    );
    return count > 0;
  }

  Future<bool> peerSecure(String id) async {
    final rows = await _db.query(
      'chat_history_state',
      columns: ['peer_secure'],
      where: 'conversation_id = ?',
      whereArgs: [id],
    );
    return rows.firstOrNull?['peer_secure'] == 1;
  }

  Future<void> setPeerSecure(String id, bool enabled) => _db.rawInsert(
    '''
      INSERT INTO chat_history_state (conversation_id, peer_secure) VALUES (?, ?)
      ON CONFLICT(conversation_id) DO UPDATE SET peer_secure = excluded.peer_secure
    ''',
    [id, enabled ? 1 : 0],
  );

  Future<void> deleteMessage(String id, int eventId) =>
      applyDeletions(id, eventIds: [eventId]);

  Future<void> applyDeletions(
    String id, {
    int through = 0,
    List<int> eventIds = const [],
    bool entireHistory = false,
  }) => _db.transaction((txn) async {
    var cutoff = through;
    if (entireHistory) {
      final result = await txn.rawQuery(
        'SELECT MAX(event_id) AS latest FROM chat_messages WHERE conversation_id = ?',
        [id],
      );
      final localLatest = result.first['latest'] as int? ?? 0;
      if (localLatest > cutoff) cutoff = localLatest;
    }
    if (cutoff > 0) {
      await txn.rawInsert(
        '''
            INSERT INTO chat_history_state (conversation_id, through_event_id) VALUES (?, ?)
            ON CONFLICT(conversation_id) DO UPDATE SET through_event_id = MAX(through_event_id, excluded.through_event_id)
          ''',
        [id, cutoff],
      );
      await txn.delete(
        'chat_messages',
        where: 'conversation_id = ? AND event_id <= ?',
        whereArgs: [id, cutoff],
      );
      await txn.delete(
        'chat_removed_messages',
        where: 'conversation_id = ? AND event_id <= ?',
        whereArgs: [id, cutoff],
      );
    }
    final batch = txn.batch();
    for (final eventId in eventIds) {
      if (eventId <= cutoff) continue;
      batch.insert('chat_removed_messages', {
        'conversation_id': id,
        'event_id': eventId,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      batch.delete(
        'chat_messages',
        where: 'conversation_id = ? AND event_id = ?',
        whereArgs: [id, eventId],
      );
    }
    await batch.commit(noResult: true);
  });

  Future<ChatTimerState> timer(String id) async {
    final rows = await _db.query(
      'chat_settings',
      where: 'conversation_id = ?',
      whereArgs: [id],
    );
    final row = rows.firstOrNull;
    return (
      mode: DisappearMode.parse(row?['disappear_mode']) ?? DisappearMode.off,
      eventId: row?['timer_event_id'] as int?,
    );
  }

  Future<bool> setTimer(String id, DisappearMode mode, int eventId) async {
    final affected = await _db.rawUpdate(
      '''
      INSERT INTO chat_settings (conversation_id, disappear_mode, timer_event_id)
      VALUES (?, ?, ?)
      ON CONFLICT(conversation_id) DO UPDATE SET
        disappear_mode = excluded.disappear_mode,
        timer_event_id = excluded.timer_event_id
      WHERE timer_event_id IS NULL OR timer_event_id < excluded.timer_event_id
    ''',
      [id, mode.value, eventId],
    );
    return affected != 0;
  }

  Future<ChatTrustState> trust(String id, String fingerprint) =>
      _db.transaction((txn) async {
        final rows = await txn.query(
          'chat_settings',
          where: 'conversation_id = ?',
          whereArgs: [id],
        );
        final row = rows.firstOrNull;
        final saved = row?['verified_fingerprint'];
        if (saved != null && saved != fingerprint) {
          await txn.update(
            'chat_settings',
            {'verified_fingerprint': null, 'key_changed': 1},
            where: 'conversation_id = ?',
            whereArgs: [id],
          );
          return (verified: false, changed: true);
        }
        return (
          verified: saved == fingerprint,
          changed: row?['key_changed'] == 1,
        );
      });

  Future<void> setVerified(String id, String? fingerprint) async {
    await _db.rawInsert(
      '''
      INSERT INTO chat_settings (conversation_id, verified_fingerprint)
      VALUES (?, ?)
      ON CONFLICT(conversation_id) DO UPDATE SET verified_fingerprint = excluded.verified_fingerprint,
        key_changed = CASE WHEN excluded.verified_fingerprint IS NULL THEN key_changed ELSE 0 END
    ''',
      [id, fingerprint],
    );
  }

  Future<List<Map<String, Object?>>> messages(String id) async {
    await purgeExpired();
    final rows = await _db.query(
      'chat_messages',
      where: 'conversation_id = ?',
      whereArgs: [id],
      orderBy: 'event_id DESC',
      limit: 200,
    );
    return rows.reversed.toList();
  }

  Future<bool> saveMessage(
    String id,
    int eventId,
    String body, {
    required bool local,
    required DisappearMode mode,
    required DateTime? expires,
    bool notice = false,
    ChatMessageStatus status = ChatMessageStatus.sent,
    DateTime? createdAt,
    DateTime? deliveredAt,
    DateTime? readAt,
    bool isRead = false,
    bool receiptDeliveredSent = false,
    bool receiptReadSent = false,
  }) async {
    final count = await _db.rawUpdate(
      '''
      INSERT OR IGNORE INTO chat_messages
        (conversation_id, event_id, body, is_local, is_notice, disappear_mode, expires_at,
         status, created_at, delivered_at, read_at, receipt_delivered_sent, receipt_read_sent, is_read)
      SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?
      WHERE NOT EXISTS (SELECT 1 FROM chat_removed_messages WHERE conversation_id = ? AND event_id = ?)
        AND NOT EXISTS (SELECT 1 FROM chat_history_state WHERE conversation_id = ? AND through_event_id >= ?)
    ''',
      [
        id,
        eventId,
        body,
        local ? 1 : 0,
        notice ? 1 : 0,
        mode.value,
        expires?.millisecondsSinceEpoch,
        status.value,
        createdAt?.toUtc().millisecondsSinceEpoch,
        deliveredAt?.toUtc().millisecondsSinceEpoch,
        readAt?.toUtc().millisecondsSinceEpoch,
        receiptDeliveredSent ? 1 : 0,
        receiptReadSent ? 1 : 0,
        isRead ? 1 : 0,
        id,
        eventId,
        id,
        eventId,
      ],
    );
    return count > 0;
  }

  /// Advances local outgoing messages monotonically for an incoming receipt.
  /// Returns the event IDs whose status actually moved forward.
  Future<List<int>> applyReceipt(
    String id, {
    required ChatReceiptType receiptType,
    required List<int> messageIds,
    DateTime? timestamp,
  }) => _db.transaction((txn) async {
    final target = receiptType.targetStatus;
    final atMs = (timestamp ?? DateTime.now()).toUtc().millisecondsSinceEpoch;
    final updated = <int>[];
    for (final eventId in messageIds.toSet()) {
      if (eventId <= 0) continue;
      final rows = await txn.query(
        'chat_messages',
        columns: ['status', 'delivered_at', 'read_at'],
        where:
            'conversation_id = ? AND event_id = ? AND is_local = 1 AND is_notice = 0',
        whereArgs: [id, eventId],
      );
      final row = rows.firstOrNull;
      if (row == null) continue;
      final current =
          ChatMessageStatus.parse(row['status']) ?? ChatMessageStatus.sent;
      if (!current.canAdvanceTo(target)) continue;
      final patch = <String, Object?>{'status': target.value};
      if (target == ChatMessageStatus.delivered) {
        patch['delivered_at'] = row['delivered_at'] ?? atMs;
      } else if (target == ChatMessageStatus.read) {
        patch['delivered_at'] = row['delivered_at'] ?? atMs;
        patch['read_at'] = row['read_at'] ?? atMs;
      }
      await txn.update(
        'chat_messages',
        patch,
        where: 'conversation_id = ? AND event_id = ?',
        whereArgs: [id, eventId],
      );
      updated.add(eventId);
    }
    return updated;
  });

  /// Monotonically updates a single message status.
  Future<bool> markMessageStatus(
    String id,
    int eventId,
    ChatMessageStatus status, {
    DateTime? timestamp,
  }) => _db.transaction((txn) async {
    final rows = await txn.query(
      'chat_messages',
      columns: ['status', 'delivered_at', 'read_at'],
      where: 'conversation_id = ? AND event_id = ? AND is_notice = 0',
      whereArgs: [id, eventId],
    );
    final row = rows.firstOrNull;
    if (row == null) return false;
    final current =
        ChatMessageStatus.parse(row['status']) ?? ChatMessageStatus.sent;
    if (!current.canAdvanceTo(status)) return false;
    final atMs = (timestamp ?? DateTime.now()).toUtc().millisecondsSinceEpoch;
    final patch = <String, Object?>{'status': status.value};
    if (status == ChatMessageStatus.delivered) {
      patch['delivered_at'] = row['delivered_at'] ?? atMs;
    } else if (status == ChatMessageStatus.read) {
      patch['delivered_at'] = row['delivered_at'] ?? atMs;
      patch['read_at'] = row['read_at'] ?? atMs;
    }
    await txn.update(
      'chat_messages',
      patch,
      where: 'conversation_id = ? AND event_id = ?',
      whereArgs: [id, eventId],
    );
    return true;
  });

  Future<void> markDeliveredReceiptsSent(
    String id,
    List<int> eventIds,
  ) => _updateIncomingFlags(id, eventIds, {'receipt_delivered_sent': 1});

  Future<void> markReadReceiptsSent(
    String id,
    List<int> eventIds,
  ) => _updateIncomingFlags(id, eventIds, {
    'receipt_read_sent': 1,
    'is_read': 1,
  });

  Future<void> markIncomingRead(
    String id,
    List<int> eventIds,
  ) => _updateIncomingFlags(id, eventIds, {'is_read': 1});

  Future<void> _updateIncomingFlags(
    String id,
    List<int> eventIds,
    Map<String, Object?> values,
  ) async {
    if (eventIds.isEmpty) return;
    final batch = _db.batch();
    for (final eventId in eventIds.toSet()) {
      batch.update(
        'chat_messages',
        values,
        where:
            'conversation_id = ? AND event_id = ? AND is_local = 0 AND is_notice = 0',
        whereArgs: [id, eventId],
      );
    }
    await batch.commit(noResult: true);
  }

  Future<int> unreadCount(String id) async {
    final rows = await _db.rawQuery(
      '''
      SELECT COUNT(*) AS count
      FROM chat_messages
      WHERE conversation_id = ? AND is_local = 0 AND is_notice = 0 AND is_read = 0
      ''',
      [id],
    );
    return (rows.first['count'] as num?)?.toInt() ?? 0;
  }

  Future<String?> lastMessagePreview(String id) async {
    final rows = await _db.query(
      'chat_messages',
      columns: ['body'],
      where: 'conversation_id = ? AND is_notice = 0',
      whereArgs: [id],
      orderBy: 'event_id DESC',
      limit: 1,
    );
    return rows.firstOrNull?['body'] as String?;
  }

  Future<void> purgeExpired() async {
    await _db.delete(
      'chat_messages',
      where: 'expires_at IS NOT NULL AND expires_at <= ?',
      whereArgs: [DateTime.now().millisecondsSinceEpoch],
    );
  }

  Future<void> purgeViewed(String id) async {
    await _db.delete(
      'chat_messages',
      where: 'conversation_id = ? AND disappear_mode = ?',
      whereArgs: [id, DisappearMode.afterViewing.value],
    );
  }

  Future<void> close() async {
    _purgeTimer?.cancel();
    await _db.close();
  }
}
