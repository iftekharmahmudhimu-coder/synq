import 'dart:async';
import 'dart:convert';

import 'package:synq/synq.dart';

class _Row {
  _Row(this.version, this.deleted, this.data);
  int version;
  bool deleted;
  Map<String, Object?> data;
}

/// An in-memory server that follows the same protocol as the Laravel
/// package, using the `merge` conflict strategy.
class FakeServer {
  final _rows = <String, _Row>{};
  final _applied = <String, PushResult>{};
  final forbidden = <String>{};
  var _version = 0;
  var pushCalls = 0;

  int versionOf(String table, String id) => _rows['$table/$id']!.version;
  Map<String, Object?>? dataOf(String table, String id) {
    final row = _rows['$table/$id'];
    return row == null || row.deleted ? null : row.data;
  }

  /// A server-side edit, like an admin panel change.
  void edit(String table, String id, Map<String, Object?> changes) {
    final row = _rows['$table/$id']!;
    row.data = {...row.data, ...changes};
    row.version = ++_version;
  }

  PushResponse push(List<OutgoingChange> changes) {
    pushCalls++;
    // Round-trip through JSON like the real transport.
    final decoded = (jsonDecode(jsonEncode(changes.map((c) => c.toJson()).toList())) as List)
        .cast<Map<String, Object?>>();
    return PushResponse(
      [for (final c in decoded) _applied[c['change_id'] as String] ??= _apply(c)],
      serverTime: DateTime.now().millisecondsSinceEpoch,
    );
  }

  PushResult _apply(Map<String, Object?> c) {
    final table = c['table'] as String;
    final id = c['id'] as String;
    final changeId = c['change_id'] as String;
    final key = '$table/$id';
    final data = (c['data'] as Map?)?.cast<String, Object?>() ?? {};
    final fields = (c['changed_fields'] as List?)?.cast<String>() ?? data.keys.toList();

    if (forbidden.contains(table)) {
      return PushResult(changeId: changeId, status: PushStatus.rejected, reason: 'forbidden');
    }

    final row = _rows[key];
    if (row == null) {
      if (c['op'] == 'delete') {
        return PushResult(changeId: changeId, status: PushStatus.applied);
      }
      final created = _rows[key] = _Row(++_version, false, Map.of(data));
      return _result(changeId, PushStatus.applied, table, id, created);
    }

    final fresh = c['base_version'] == row.version;
    if (c['op'] == 'delete') {
      if (!row.deleted) {
        row.deleted = true;
        row.version = ++_version;
      }
    } else if (fresh) {
      row.data = {...row.data, ...data};
      row.deleted = false;
      row.version = ++_version;
    } else if (!row.deleted) {
      row.data = {...row.data, for (final f in fields) if (data.containsKey(f)) f: data[f]};
      row.version = ++_version;
    }

    return _result(changeId, fresh ? PushStatus.applied : PushStatus.conflict, table, id, row);
  }

  PushResult _result(String changeId, PushStatus status, String table, String id, _Row row) =>
      PushResult(
        changeId: changeId,
        status: status,
        record: RemoteRecord(
          table: table,
          id: id,
          version: row.version,
          deleted: row.deleted,
          data: row.deleted ? null : {'id': id, ...row.data},
        ),
      );

  PullPage pull(int cursor, int limit) {
    final entries = _rows.entries.where((e) => e.value.version > cursor).toList()
      ..sort((a, b) => a.value.version.compareTo(b.value.version));
    final page = entries.take(limit).toList();
    return PullPage(
      changes: [
        for (final e in page)
          RemoteRecord(
            table: e.key.split('/').first,
            id: e.key.split('/').last,
            version: e.value.version,
            deleted: e.value.deleted,
            data: e.value.deleted ? null : {'id': e.key.split('/').last, ...e.value.data},
          ),
      ],
      cursor: page.isEmpty ? cursor : page.last.value.version,
      hasMore: entries.length > limit,
      serverTime: DateTime.now().millisecondsSinceEpoch,
    );
  }
}

/// One device's connection to the fake server, with switches for
/// simulating bad networks.
class FakeTransport implements SyncTransport {
  FakeTransport(this.server);

  final FakeServer server;
  var offline = false;

  /// The server processes the push but the response never arrives.
  var dropNextPushResponse = false;

  /// When set, push waits for it before answering.
  Completer<void>? holdPush;

  @override
  Future<PushResponse> push(List<OutgoingChange> changes) async {
    if (offline) throw SyncException('offline');
    final response = server.push(changes);
    if (holdPush != null) await holdPush!.future;
    if (dropNextPushResponse) {
      dropNextPushResponse = false;
      throw SyncException('connection reset');
    }
    return response;
  }

  @override
  Future<PullPage> pull({required int cursor, required int limit}) async {
    if (offline) throw SyncException('offline');
    return server.pull(cursor, limit);
  }
}
