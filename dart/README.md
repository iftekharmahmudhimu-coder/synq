# synq

The Flutter/Dart side of [Synq](../README.md), offline-first sync with a
Laravel backend.

```dart
final synq = await Synq.open(
  databaseFactory: databaseFactory,          // package:sqflite
  transport: HttpSyncTransport(baseUrl: 'https://api.example.com/api/synq'),
);
synq.startAutoSync();

final todos = synq.collection('todos');
await todos.insert({'title': 'Buy rice'});
todos.watchAll().listen(print);
```

| API | |
|---|---|
| `insert(data)` | New record; returns it with a UUIDv7 `id` |
| `put(data)` | Replace a whole record (needs `id`) |
| `update(id, changes)` | Change some fields; `null` if the record is missing |
| `delete(id)` | Delete; syncs as a tombstone |
| `get(id)`, `getAll(where:, orderBy:, limit:)` | Read; filters are SQL over `json_extract(data, '$.field')` |
| `watch(id)`, `watchAll(...)` | Streams for `StreamBuilder` |
| `synq.sync()` | Push then pull now |
| `synq.startAutoSync()` / `notifyOnline()` | Background sync with backoff |
| `synq.statusStream` | idle / syncing / error, pending count, last sync time |
| `synq.rejectedChanges` | Changes the server refused |

Full example: [example/main.dart](example/main.dart).
