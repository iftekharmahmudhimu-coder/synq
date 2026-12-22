import 'dart:async';

import 'local_store.dart';
import 'synq.dart';

/// One synced table. Records are plain maps with a string `id`.
///
/// Filters and ordering are SQL over the JSON `data` column:
/// ```dart
/// todos.getAll(
///   where: "json_extract(data, '\$.done') = ?",
///   whereArgs: [0],
///   orderBy: "json_extract(data, '\$.title')",
/// );
/// ```
class SyncCollection {
  SyncCollection(this._synq, this._store, this.name);

  final Synq _synq;
  final LocalStore _store;
  final String name;

  /// Saves a new record and returns it with its `id` (a UUIDv7 unless you
  /// pass one).
  Future<Map<String, Object?>> insert(Map<String, Object?> data) async {
    final id = (data['id'] as String?) ?? _synq.newId();
    return (await put({...data, 'id': id}));
  }

  /// Saves the whole record, replacing what was stored. [data] must
  /// contain an `id`.
  Future<Map<String, Object?>> put(Map<String, Object?> data) async {
    final id = data['id'];
    if (id is! String || id.isEmpty) {
      throw ArgumentError.value(data, 'data', 'put() needs a string id; use insert() to create one');
    }
    final saved = await _store.write(name, id, data,
        replace: true, changedAt: _synq.now(), changeId: _synq.newId());
    await _synq.onLocalWrite(name);
    return saved!;
  }

  /// Changes only the given fields. Returns null if the record does not exist.
  Future<Map<String, Object?>?> update(String id, Map<String, Object?> changes) async {
    final saved = await _store.write(name, id, changes,
        replace: false, changedAt: _synq.now(), changeId: _synq.newId());
    if (saved != null) await _synq.onLocalWrite(name);
    return saved;
  }

  Future<void> delete(String id) async {
    final deleted = await _store.delete(name, id,
        changedAt: _synq.now(), changeId: _synq.newId());
    if (deleted) await _synq.onLocalWrite(name);
  }

  Future<Map<String, Object?>?> get(String id) => _store.get(name, id);

  /// Newest first unless [orderBy] says otherwise.
  Future<List<Map<String, Object?>>> getAll({
    String? where,
    List<Object?>? whereArgs,
    String? orderBy,
    int? limit,
    int? offset,
  }) =>
      _store.getAll(name,
          where: where, whereArgs: whereArgs, orderBy: orderBy, limit: limit, offset: offset);

  /// The current results, then new results whenever this table changes.
  /// Fits straight into a Flutter StreamBuilder.
  Stream<List<Map<String, Object?>>> watchAll({
    String? where,
    List<Object?>? whereArgs,
    String? orderBy,
    int? limit,
  }) =>
      _watch(() => getAll(where: where, whereArgs: whereArgs, orderBy: orderBy, limit: limit));

  /// The record (or null), then again whenever this table changes.
  Stream<Map<String, Object?>?> watch(String id) => _watch(() => get(id));

  /// Listens for changes before the first load so none are missed, and
  /// runs at most one load at a time; a burst of changes causes one reload.
  Stream<T> _watch<T>(Future<T> Function() load) {
    late final StreamController<T> controller;
    StreamSubscription<String>? changes;
    var loading = false;
    var dirty = false;

    Future<void> refresh() async {
      if (loading) {
        dirty = true;
        return;
      }
      loading = true;
      do {
        dirty = false;
        try {
          final value = await load();
          if (!controller.isClosed) controller.add(value);
        } catch (e, st) {
          if (!controller.isClosed) controller.addError(e, st);
        }
      } while (dirty && !controller.isClosed);
      loading = false;
    }

    controller = StreamController<T>(
      onListen: () {
        changes = _synq.tableChanges.where((t) => t == name).listen((_) => refresh());
        refresh();
      },
      onCancel: () => changes?.cancel(),
    );
    return controller.stream;
  }
}
