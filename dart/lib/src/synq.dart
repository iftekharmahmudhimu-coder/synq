import 'dart:async';
import 'dart:math';

import 'package:sqflite_common/sqlite_api.dart';
import 'package:uuid/uuid.dart';

import 'collection.dart';
import 'local_store.dart';
import 'models.dart';
import 'transport.dart';

/// Offline-first sync. Reads and writes go to the local database straight
/// away; [sync] (or auto sync) sends local changes and fetches remote ones.
///
/// ```dart
/// final synq = await Synq.open(
///   databaseFactory: databaseFactory, // from package:sqflite
///   transport: HttpSyncTransport(
///     baseUrl: 'https://api.example.com/api/synq',
///     headers: () async => {'Authorization': 'Bearer ${await token()}'},
///   ),
/// );
/// synq.startAutoSync();
///
/// final todos = synq.collection('todos');
/// await todos.insert({'title': 'Buy rice', 'done': false});
/// ```
class Synq {
  Synq._(this._store, this._transport, this.pullLimit, this.pushBatchSize);

  /// Opens (or creates) the local database at [path].
  static Future<Synq> open({
    required DatabaseFactory databaseFactory,
    required SyncTransport transport,
    String path = 'synq.db',
    int pullLimit = 200,
    int pushBatchSize = 100,
  }) async {
    final db = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) => LocalStore.createSchema(db),
      ),
    );

    final store = LocalStore(db);
    await store.resetInflight();

    final synq = Synq._(store, transport, pullLimit, pushBatchSize);
    synq._clockOffset = int.tryParse(await store.getMeta('clock_offset') ?? '') ?? 0;
    await synq._refreshPending();
    return synq;
  }

  final LocalStore _store;
  final SyncTransport _transport;
  final int pullLimit;
  final int pushBatchSize;

  final _uuid = const Uuid();
  final _tableChanges = StreamController<String>.broadcast();
  final _statusController = StreamController<SyncStatus>.broadcast();
  final _rejectedController = StreamController<RejectedChange>.broadcast();

  var _status = const SyncStatus(state: SyncState.idle, pendingChanges: 0);
  Future<void>? _running;
  var _clockOffset = 0;

  Timer? _timer;
  Timer? _debounce;
  Duration _debounceDelay = const Duration(seconds: 2);
  var _failures = 0;
  DateTime? _retryAfter;
  var _closed = false;

  /// The local database, for your own tables if you want them in the same file.
  Database get database => _store.db;

  SyncStatus get status => _status;

  Stream<SyncStatus> get statusStream => _statusController.stream;

  /// Changes the server refused. They are already gone from the outbox.
  Stream<RejectedChange> get rejectedChanges => _rejectedController.stream;

  /// Emits a table name whenever records in it change locally or remotely.
  Stream<String> get tableChanges => _tableChanges.stream;

  SyncCollection collection(String name) => SyncCollection(this, _store, name);

  /// Pushes local changes, then pulls remote ones. Calls made while a sync
  /// is running wait for that sync instead of starting another.
  Future<void> sync() => _running ??= _sync().whenComplete(() => _running = null);

  Future<void> _sync() async {
    _setStatus(_status.copyWith(state: SyncState.syncing));
    try {
      await _push();
      await _pull();
      _failures = 0;
      _retryAfter = null;
      _setStatus(_status.copyWith(
        state: SyncState.idle,
        lastSyncedAt: DateTime.now(),
        pendingChanges: await _store.pendingCount(),
        clearError: true,
      ));
    } catch (e) {
      _failures++;
      final seconds = min(300, 2 * pow(2, _failures - 1).toInt());
      _retryAfter = DateTime.now().add(Duration(seconds: seconds));
      _setStatus(_status.copyWith(
        state: SyncState.error,
        lastError: e,
        pendingChanges: await _store.pendingCount(),
      ));
      rethrow;
    }
  }

  Future<void> _push() async {
    while (true) {
      final batch = await _store.claimBatch(pushBatchSize);
      if (batch.isEmpty) return;

      final PushResponse response;
      try {
        response = await _transport.push(batch);
      } catch (_) {
        await _store.releaseInflight();
        rethrow;
      }

      await _updateClock(response.serverTime);
      final outcome = await _store.applyPushResults(batch, response.results);

      outcome.tables.forEach(_tableChanges.add);
      outcome.rejected.forEach(_rejectedController.add);

      // Nothing left the outbox: the rest will be retried on the next sync.
      if (outcome.completed == 0) return;
    }
  }

  Future<void> _pull() async {
    var cursor = int.tryParse(await _store.getMeta('cursor') ?? '') ?? 0;
    while (true) {
      final page = await _transport.pull(cursor: cursor, limit: pullLimit);
      await _updateClock(page.serverTime);
      final tables = await _store.applyPull(page);
      tables.forEach(_tableChanges.add);
      cursor = page.cursor;
      if (!page.hasMore) return;
    }
  }

  /// Syncs every [interval], and [debounce] after local writes. After a
  /// failure it waits 2s, 4s, 8s ... up to 5 minutes before trying again.
  void startAutoSync({
    Duration interval = const Duration(seconds: 30),
    Duration debounce = const Duration(seconds: 2),
  }) {
    stopAutoSync();
    _debounceDelay = debounce;
    _timer = Timer.periodic(interval, (_) => _autoSync());
    _autoSync();
  }

  void stopAutoSync() {
    _timer?.cancel();
    _timer = null;
    _debounce?.cancel();
    _debounce = null;
  }

  /// Call when the device comes back online (for example from a
  /// connectivity_plus listener) to sync right away, skipping any backoff.
  Future<void> notifyOnline() {
    _retryAfter = null;
    return sync().catchError((_) {});
  }

  void _autoSync() {
    if (_closed) return;
    final retryAfter = _retryAfter;
    if (retryAfter != null && DateTime.now().isBefore(retryAfter)) return;
    sync().catchError((_) {});
  }

  /// Called by collections after every local write.
  Future<void> onLocalWrite(String table) async {
    _tableChanges.add(table);
    await _refreshPending();
    if (_timer != null) {
      _debounce?.cancel();
      _debounce = Timer(_debounceDelay, _autoSync);
    }
  }

  /// Milliseconds since epoch on the server's clock, used to timestamp
  /// changes so last-write-wins compares like with like.
  int now() => DateTime.now().millisecondsSinceEpoch + _clockOffset;

  String newId() => _uuid.v7();

  Future<void> _updateClock(int? serverTime) async {
    if (serverTime == null) return;
    _clockOffset = serverTime - DateTime.now().millisecondsSinceEpoch;
    await _store.setMeta('clock_offset', '$_clockOffset');
  }

  Future<void> _refreshPending() async {
    if (_closed) return;
    _setStatus(_status.copyWith(pendingChanges: await _store.pendingCount()));
  }

  void _setStatus(SyncStatus status) {
    _status = status;
    if (!_statusController.isClosed) _statusController.add(status);
  }

  Future<void> close() async {
    _closed = true;
    stopAutoSync();
    await _running?.catchError((_) {});
    await _tableChanges.close();
    await _statusController.close();
    await _rejectedController.close();
    await _store.db.close();
  }
}
