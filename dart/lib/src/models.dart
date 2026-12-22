/// A change waiting in the outbox to be sent to the server.
class OutgoingChange {
  OutgoingChange({
    required this.changeId,
    required this.table,
    required this.id,
    required this.op,
    required this.data,
    required this.changedFields,
    required this.baseVersion,
    required this.changedAt,
  });

  final String changeId;
  final String table;
  final String id;

  /// `upsert` or `delete`.
  final String op;
  final Map<String, Object?>? data;
  final List<String> changedFields;

  /// The server version this change was made on top of; null for a record
  /// the server has never seen.
  final int? baseVersion;

  /// Milliseconds since epoch, corrected to the server clock.
  final int changedAt;

  Map<String, Object?> toJson() => {
        'change_id': changeId,
        'table': table,
        'id': id,
        'op': op,
        'data': data,
        'changed_fields': changedFields,
        'base_version': baseVersion,
        'changed_at': changedAt,
      };
}

/// A record as the server sends it.
class RemoteRecord {
  RemoteRecord({
    required this.table,
    required this.id,
    required this.version,
    required this.deleted,
    required this.data,
  });

  factory RemoteRecord.fromJson(Map<String, Object?> json, {String? table}) {
    return RemoteRecord(
      table: (json['table'] as String?) ?? table ?? '',
      id: json['id'] as String,
      version: (json['version'] as num).toInt(),
      deleted: json['deleted'] == true,
      data: (json['data'] as Map?)?.cast<String, Object?>(),
    );
  }

  final String table;
  final String id;
  final int version;
  final bool deleted;
  final Map<String, Object?>? data;
}

enum PushStatus { applied, conflict, rejected }

class PushResult {
  PushResult({
    required this.changeId,
    required this.status,
    this.reason,
    this.record,
  });

  factory PushResult.fromJson(Map<String, Object?> json, String table) {
    final record = json['record'] as Map?;
    return PushResult(
      changeId: json['change_id'] as String,
      status: PushStatus.values.byName(json['status'] as String),
      reason: json['reason'] as String?,
      record: record == null
          ? null
          : RemoteRecord.fromJson(record.cast<String, Object?>(), table: table),
    );
  }

  final String changeId;
  final PushStatus status;
  final String? reason;
  final RemoteRecord? record;
}

class PullPage {
  PullPage({
    required this.changes,
    required this.cursor,
    required this.hasMore,
    this.serverTime,
  });

  final List<RemoteRecord> changes;
  final int cursor;
  final bool hasMore;
  final int? serverTime;
}

class PushResponse {
  PushResponse(this.results, {this.serverTime});

  final List<PushResult> results;
  final int? serverTime;
}

enum SyncState { idle, syncing, error }

class SyncStatus {
  const SyncStatus({
    required this.state,
    required this.pendingChanges,
    this.lastSyncedAt,
    this.lastError,
  });

  final SyncState state;

  /// Local changes not yet accepted by the server.
  final int pendingChanges;
  final DateTime? lastSyncedAt;
  final Object? lastError;

  SyncStatus copyWith({
    SyncState? state,
    int? pendingChanges,
    DateTime? lastSyncedAt,
    Object? lastError,
    bool clearError = false,
  }) {
    return SyncStatus(
      state: state ?? this.state,
      pendingChanges: pendingChanges ?? this.pendingChanges,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }

  @override
  String toString() =>
      'SyncStatus($state, pending: $pendingChanges, lastSyncedAt: $lastSyncedAt, error: $lastError)';
}

/// A change the server refused (not allowed, unknown table). It has been
/// removed from the outbox.
class RejectedChange {
  RejectedChange(this.table, this.id, this.reason);

  final String table;
  final String id;
  final String reason;
}

class SyncException implements Exception {
  SyncException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() =>
      'SyncException(${statusCode == null ? '' : '$statusCode: '}$message)';
}
