import 'dart:convert';

import 'package:sqflite_common/sqlite_api.dart';

import 'models.dart';

/// Everything Synq keeps on the device, in three tables:
///
/// * `synq_records` - every synced record as JSON, with the last server
///   version this device knows about.
/// * `synq_outbox`  - local changes not yet accepted by the server. Several
///   edits to one record before a sync are merged into one change.
/// * `synq_meta`    - the pull cursor and the server clock offset.
class LocalStore {
  LocalStore(this.db);

  final Database db;

  static Future<void> createSchema(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS synq_records (
        tbl TEXT NOT NULL,
        id TEXT NOT NULL,
        data TEXT,
        version INTEGER NOT NULL DEFAULT 0,
        deleted INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (tbl, id)
      )''');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS synq_records_tbl ON synq_records (tbl, deleted, updated_at)');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS synq_outbox (
        seq INTEGER PRIMARY KEY AUTOINCREMENT,
        change_id TEXT NOT NULL UNIQUE,
        tbl TEXT NOT NULL,
        record_id TEXT NOT NULL,
        op TEXT NOT NULL,
        data TEXT,
        changed_fields TEXT NOT NULL DEFAULT '[]',
        base_version INTEGER,
        changed_at INTEGER NOT NULL,
        inflight INTEGER NOT NULL DEFAULT 0,
        attempts INTEGER NOT NULL DEFAULT 0
      )''');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS synq_outbox_record ON synq_outbox (tbl, record_id)');
    await db.execute(
        'CREATE TABLE IF NOT EXISTS synq_meta (key TEXT PRIMARY KEY, value TEXT)');
  }

  /// A push that was cut off by an app restart is sent again. The server
  /// remembers change IDs, so it is not applied twice.
  Future<void> resetInflight() =>
      db.update('synq_outbox', {'inflight': 0}, where: 'inflight = 1');

  // ---------------------------------------------------------------- reads

  Future<Map<String, Object?>?> get(String table, String id) async {
    final rows = await db.query('synq_records',
        where: 'tbl = ? AND id = ? AND deleted = 0', whereArgs: [table, id]);
    return rows.isEmpty ? null : _toRecord(rows.first);
  }

  Future<List<Map<String, Object?>>> getAll(
    String table, {
    String? where,
    List<Object?>? whereArgs,
    String? orderBy,
    int? limit,
    int? offset,
  }) async {
    final rows = await db.query(
      'synq_records',
      where: 'tbl = ? AND deleted = 0${where == null ? '' : ' AND ($where)'}',
      whereArgs: [table, ...?whereArgs],
      orderBy: orderBy ?? 'updated_at DESC',
      limit: limit,
      offset: offset,
    );
    return rows.map(_toRecord).toList();
  }

  Future<int> pendingCount() async {
    final rows = await db.rawQuery('SELECT COUNT(*) AS n FROM synq_outbox');
    return (rows.first['n'] as int?) ?? 0;
  }

  // --------------------------------------------------------- local writes

  /// Writes a record locally and queues it for the server. [replace] means
  /// [data] is the whole record; otherwise it is a patch.
  /// Returns null when [replace] is false and the record does not exist.
  Future<Map<String, Object?>?> write(
    String table,
    String id,
    Map<String, Object?> data, {
    required bool replace,
    required int changedAt,
    required String changeId,
  }) {
    return db.transaction((txn) async {
      final existing = await _row(txn, table, id);
      final alive = existing != null && existing['deleted'] == 0;

      if (!replace && !alive) return null;

      final before = alive ? _decode(existing['data']) : <String, Object?>{};
      final incoming = Map<String, Object?>.of(data)..remove('id');
      final after = replace ? incoming : {...before, ...incoming};

      final changed = <String>[
        for (final key in incoming.keys)
          if (!alive || !_same(before[key], incoming[key])) key,
      ];

      if (alive && changed.isEmpty) return _withId(id, after);

      final version = (existing?['version'] as int?) ?? 0;

      await txn.insert(
        'synq_records',
        {
          'tbl': table,
          'id': id,
          'data': jsonEncode(after),
          'version': version,
          'deleted': 0,
          'updated_at': changedAt,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

      final pending = await _pendingRow(txn, table, id);

      if (pending != null) {
        final fields = pending['op'] == 'delete'
            ? after.keys.toList()
            : {..._decodeList(pending['changed_fields']), ...changed}.toList();

        await txn.update(
          'synq_outbox',
          {
            'op': 'upsert',
            'data': jsonEncode(after),
            'changed_fields': jsonEncode(fields),
            'changed_at': changedAt,
          },
          where: 'seq = ?',
          whereArgs: [pending['seq']],
        );
      } else {
        await txn.insert('synq_outbox', {
          'change_id': changeId,
          'tbl': table,
          'record_id': id,
          'op': 'upsert',
          'data': jsonEncode(after),
          'changed_fields': jsonEncode(changed),
          'base_version': version == 0 ? null : version,
          'changed_at': changedAt,
        });
      }

      return _withId(id, after);
    });
  }

  /// Returns false when there was nothing to delete.
  Future<bool> delete(
    String table,
    String id, {
    required int changedAt,
    required String changeId,
  }) {
    return db.transaction((txn) async {
      final existing = await _row(txn, table, id);
      if (existing == null || existing['deleted'] == 1) return false;

      final version = existing['version'] as int;
      final inflight = _firstInt(await txn.rawQuery(
              'SELECT COUNT(*) FROM synq_outbox WHERE tbl = ? AND record_id = ? AND inflight = 1',
              [table, id])) ??
          0;

      // Never reached the server: forget it entirely.
      if (version == 0 && inflight == 0) {
        await txn.delete('synq_outbox',
            where: 'tbl = ? AND record_id = ?', whereArgs: [table, id]);
        await txn.delete('synq_records',
            where: 'tbl = ? AND id = ?', whereArgs: [table, id]);
        return true;
      }

      await txn.update(
        'synq_records',
        {'deleted': 1, 'data': null, 'updated_at': changedAt},
        where: 'tbl = ? AND id = ?',
        whereArgs: [table, id],
      );

      final pending = await _pendingRow(txn, table, id);

      if (pending != null) {
        await txn.update(
          'synq_outbox',
          {'op': 'delete', 'data': null, 'changed_fields': '[]', 'changed_at': changedAt},
          where: 'seq = ?',
          whereArgs: [pending['seq']],
        );
      } else {
        await txn.insert('synq_outbox', {
          'change_id': changeId,
          'tbl': table,
          'record_id': id,
          'op': 'delete',
          'base_version': version == 0 ? null : version,
          'changed_at': changedAt,
        });
      }

      return true;
    });
  }

  // ----------------------------------------------------------------- push

  /// Marks the oldest waiting changes as in flight and returns them.
  Future<List<OutgoingChange>> claimBatch(int limit) {
    return db.transaction((txn) async {
      await txn.rawUpdate('''
        UPDATE synq_outbox SET inflight = 1
        WHERE seq IN (SELECT seq FROM synq_outbox WHERE inflight = 0 ORDER BY seq LIMIT ?)''',
          [limit]);

      final rows = await txn.query('synq_outbox', where: 'inflight = 1', orderBy: 'seq');

      return rows
          .map((r) => OutgoingChange(
                changeId: r['change_id'] as String,
                table: r['tbl'] as String,
                id: r['record_id'] as String,
                op: r['op'] as String,
                data: r['data'] == null ? null : _decode(r['data']),
                changedFields: _decodeList(r['changed_fields']),
                baseVersion: r['base_version'] as int?,
                changedAt: r['changed_at'] as int,
              ))
          .toList();
    });
  }

  /// Puts in-flight changes back in the queue after a failed request.
  Future<void> releaseInflight() => db.rawUpdate(
      'UPDATE synq_outbox SET inflight = 0, attempts = attempts + 1 WHERE inflight = 1');

  /// Applies the server's answers. Returns the tables that changed, the
  /// rejected changes, and how many changes left the outbox.
  Future<({Set<String> tables, List<RejectedChange> rejected, int completed})> applyPushResults(
    List<OutgoingChange> sent,
    List<PushResult> results,
  ) {
    return db.transaction((txn) async {
      final byId = {for (final r in results) r.changeId: r};
      final tables = <String>{};
      final rejected = <RejectedChange>[];
      var completed = 0;

      for (final change in sent) {
        final result = byId[change.changeId];

        // No answer, or the server failed on this one: try again later.
        if (result == null ||
            (result.status == PushStatus.rejected && result.reason == 'error')) {
          await txn.rawUpdate(
              'UPDATE synq_outbox SET inflight = 0, attempts = attempts + 1 WHERE change_id = ?',
              [change.changeId]);
          continue;
        }

        await txn.delete('synq_outbox',
            where: 'change_id = ?', whereArgs: [change.changeId]);
        completed++;
        tables.add(change.table);

        if (result.status == PushStatus.rejected) {
          rejected.add(RejectedChange(change.table, change.id, result.reason ?? 'rejected'));
          final row = await _row(txn, change.table, change.id);
          final stillPending = await _hasPending(txn, change.table, change.id);
          if (row != null && row['version'] == 0 && !stillPending) {
            await txn.delete('synq_records',
                where: 'tbl = ? AND id = ?', whereArgs: [change.table, change.id]);
          }
          continue;
        }

        final record = result.record;
        if (record != null) {
          await _applyRemote(txn, record, rebase: true);
        } else if (!await _hasPending(txn, change.table, change.id)) {
          // Created and deleted offline; the server never had it.
          await txn.delete('synq_records',
              where: 'tbl = ? AND id = ? AND deleted = 1',
              whereArgs: [change.table, change.id]);
        }
      }

      return (tables: tables, rejected: rejected, completed: completed);
    });
  }

  // ----------------------------------------------------------------- pull

  Future<Set<String>> applyPull(PullPage page) {
    return db.transaction((txn) async {
      final tables = <String>{};
      for (final record in page.changes) {
        if (await _applyRemote(txn, record, rebase: false)) tables.add(record.table);
      }
      await _setMeta(txn, 'cursor', '${page.cursor}');
      return tables;
    });
  }

  /// Stores a server record. Local changes still waiting in the outbox are
  /// laid over it, so the user keeps seeing their own edits.
  ///
  /// [rebase] is true for push results: the record now contains this
  /// device's change, so later local edits are based on its version. For
  /// pulls it stays false, so the server still sees those edits as made on
  /// the older version and resolves the conflict.
  Future<bool> _applyRemote(Transaction txn, RemoteRecord record, {required bool rebase}) async {
    final existing = await _row(txn, record.table, record.id);
    if (existing != null && (existing['version'] as int) > record.version) return false;

    final pending = await txn.query('synq_outbox',
        where: 'tbl = ? AND record_id = ?',
        whereArgs: [record.table, record.id],
        orderBy: 'seq');

    final serverData = Map<String, Object?>.of(record.data ?? const {})..remove('id');

    if (rebase) {
      for (final p in pending) {
        final values = <String, Object?>{'base_version': record.version};
        if (p['op'] == 'upsert') {
          values['data'] = jsonEncode({
            ...serverData,
            ..._pick(_decode(p['data']), _decodeList(p['changed_fields'])),
          });
        }
        await txn.update('synq_outbox', values, where: 'seq = ?', whereArgs: [p['seq']]);
      }
    }

    if (pending.isEmpty && record.deleted) {
      await txn.delete('synq_records',
          where: 'tbl = ? AND id = ?', whereArgs: [record.table, record.id]);
      return true;
    }

    var data = Map<String, Object?>.of(serverData);
    var deleted = record.deleted;

    if (pending.isNotEmpty) {
      if (pending.last['op'] == 'delete') {
        deleted = true;
      } else {
        deleted = false;
        for (final p in pending) {
          if (p['op'] == 'upsert') {
            data.addAll(_pick(_decode(p['data']), _decodeList(p['changed_fields'])));
          }
        }
      }
    }

    await txn.insert(
      'synq_records',
      {
        'tbl': record.table,
        'id': record.id,
        'data': deleted ? null : jsonEncode(data),
        'version': record.version,
        'deleted': deleted ? 1 : 0,
        'updated_at': (existing?['updated_at'] as int?) ?? DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return true;
  }

  // ----------------------------------------------------------------- meta

  Future<String?> getMeta(String key) async {
    final rows = await db.query('synq_meta', where: 'key = ?', whereArgs: [key]);
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  Future<void> setMeta(String key, String value) => _setMeta(db, key, value);

  Future<void> _setMeta(DatabaseExecutor ex, String key, String value) => ex.insert(
      'synq_meta', {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace);

  // -------------------------------------------------------------- helpers

  Future<Map<String, Object?>?> _row(DatabaseExecutor ex, String table, String id) async {
    final rows = await ex.query('synq_records',
        where: 'tbl = ? AND id = ?', whereArgs: [table, id]);
    return rows.isEmpty ? null : rows.first;
  }

  Future<Map<String, Object?>?> _pendingRow(DatabaseExecutor ex, String table, String id) async {
    final rows = await ex.query('synq_outbox',
        where: 'tbl = ? AND record_id = ? AND inflight = 0',
        whereArgs: [table, id],
        orderBy: 'seq DESC',
        limit: 1);
    return rows.isEmpty ? null : rows.first;
  }

  Future<bool> _hasPending(DatabaseExecutor ex, String table, String id) async =>
      (_firstInt(await ex.rawQuery(
              'SELECT COUNT(*) FROM synq_outbox WHERE tbl = ? AND record_id = ?',
              [table, id])) ??
          0) >
      0;

  Map<String, Object?> _toRecord(Map<String, Object?> row) =>
      _withId(row['id'] as String, _decode(row['data']));

  static Map<String, Object?> _withId(String id, Map<String, Object?> data) =>
      {'id': id, ...data};

  static Map<String, Object?> _decode(Object? json) => json == null
      ? <String, Object?>{}
      : (jsonDecode(json as String) as Map).cast<String, Object?>();

  static List<String> _decodeList(Object? json) =>
      json == null ? <String>[] : (jsonDecode(json as String) as List).cast<String>();

  static Map<String, Object?> _pick(Map<String, Object?> data, List<String> keys) => {
        for (final k in keys)
          if (data.containsKey(k)) k: data[k],
      };

  static int? _firstInt(List<Map<String, Object?>> rows) =>
      rows.isEmpty || rows.first.isEmpty ? null : (rows.first.values.first as num?)?.toInt();

  static bool _same(Object? a, Object? b) => jsonEncode(a) == jsonEncode(b);
}
