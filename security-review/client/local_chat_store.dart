// Read-only reference file copied from the Flutter app's local SQLCipher store.
// Import paths are adjusted for this package; logic is unchanged.
// It depends on Flutter plugins and is excluded from `dart analyze` and the
// pure-Dart test suite. Review it by reading the code.
import 'dart:async';

import 'package:sqflite_sqlcipher/sqflite.dart';

import 'disappearing_messages.dart';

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
      version: 2,
      onUpgrade: (db, from, _) async {
        if (from < 2) await _createHistoryTables(db);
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
            PRIMARY KEY (conversation_id, event_id)
          )
        ''');
        await db.execute(
          'CREATE INDEX chat_message_expiry ON chat_messages (expires_at)',
        );
        await _createHistoryTables(db);
      },
    );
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
  }) async {
    final count = await _db.rawUpdate(
      '''
      INSERT OR IGNORE INTO chat_messages
        (conversation_id, event_id, body, is_local, is_notice, disappear_mode, expires_at)
      SELECT ?, ?, ?, ?, ?, ?, ?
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
        id,
        eventId,
        id,
        eventId,
      ],
    );
    return count > 0;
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
