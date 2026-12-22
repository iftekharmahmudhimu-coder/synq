# Synq

**Offline-first sync for Flutter apps with a Laravel backend.**

Your app reads and writes a local SQLite database, so it works the same on a
weak 2G signal, in a lift or in a village with no network. Synq sends the
changes to your Laravel API when it can, brings other devices' changes back,
and settles conflicts field by field instead of throwing work away.

```dart
final todos = synq.collection('todos');

await todos.insert({'title': 'Buy rice', 'done': false});   // instant, works offline
await todos.update(id, {'done': true});
await todos.delete(id);

StreamBuilder(stream: todos.watchAll(), builder: ...);       // UI updates on local and remote changes
```

```php
class Todo extends Model
{
    use Syncable;

    protected string $syncOwnerColumn = 'user_id';   // each user syncs only their own rows
    protected $fillable = ['title', 'done'];          // the only fields clients may write
}
```

| Folder | Package | What it is |
|---|---|---|
| [laravel/](laravel/) | `synq/laravel` (Composer) | Push and pull endpoints, the `Syncable` model trait, conflict resolution |
| [dart/](dart/) | `synq` (pub) | Local store, outbox, background sync, reactive queries. Pure Dart, so it runs in Flutter and in tests |
| [docs/PROTOCOL.md](docs/PROTOCOL.md) | | The wire protocol, if you want to write another client or server |

## What it handles

- **Offline writes.** Every write lands in SQLite first, plus an outbox entry.
  Ten edits to one record while offline go to the server as one change.
- **Conflicts.** Two phones edit the same record offline: one renames it, the
  other ticks it done. Both changes survive (`merge`, the default). Or pick
  `server_wins`, `client_wins`, `last_write_wins`, or write your own resolver
  per model.
- **Flaky networks.** If the connection drops after the server saved a change
  but before the reply arrived, the client sends it again and the server
  recognises the change ID. Nothing is applied twice and no false conflict is
  reported.
- **Deletes.** Soft deletes become tombstones that reach every device.
- **Edits made on the server.** Changes from an admin panel, a queue job or
  tinker get a sync version like any other save, so devices pull them too.
- **Per-user data.** `$syncOwnerColumn` scopes pull and push to the
  signed-in user. Clients can't read or overwrite other users' rows, can't
  change the owner, and can only write `$fillable` fields.
- **Paging.** Pulls come in pages with a cursor, so a first sync of 50,000
  rows doesn't run out of memory.
- **Backoff.** Auto sync retries after 2s, 4s, 8s and so on, up to 5 minutes.
  `notifyOnline()` skips the wait when the network comes back.

## Quick start

### 1. Laravel

```bash
composer require synq/laravel
php artisan vendor:publish --tag=synq-config
php artisan migrate
```

Synced tables need a UUID key and the sync columns:

```php
Schema::create('todos', function (Blueprint $table) {
    $table->uuid('id')->primary();
    $table->foreignId('user_id')->constrained();
    $table->string('title');
    $table->boolean('done')->default(false);
    $table->timestamps();
    $table->syncable();          // sync_version + deleted_at
});
```

Register the model in `config/synq.php`:

```php
'models' => [
    'todos' => App\Models\Todo::class,
],
'middleware' => ['api', 'auth:sanctum'],
```

That gives you `POST /api/synq/push` and `GET /api/synq/pull`.

### 2. Flutter

```yaml
dependencies:
  synq: ^0.1.0
  sqflite: ^2.4.0
```

```dart
final synq = await Synq.open(
  databaseFactory: databaseFactory,                    // from package:sqflite
  path: p.join(await getDatabasesPath(), 'synq.db'),
  transport: HttpSyncTransport(
    baseUrl: 'https://api.example.com/api/synq',
    headers: () async => {'Authorization': 'Bearer $token'},
  ),
);
synq.startAutoSync();
```

There's a full todo screen with a sync status icon in
[dart/example/main.dart](dart/example/main.dart).

## Access control options

On each model, pick one:

```php
protected string $syncOwnerColumn = 'user_id';  // users sync their own rows
protected bool $syncShared = true;              // every signed-in user syncs every row (e.g. a product catalogue)
```

Or override the three hooks for teams, shops or branches:

```php
public function syncScope(Builder $query, ?Authenticatable $user): Builder
{
    return $query->where('shop_id', $user->shop_id);
}

public function syncCanWrite(?Authenticatable $user): bool
{
    return $user?->shop_id === $this->shop_id && $user->can('edit-orders');
}

public function syncCreating(?Authenticatable $user): void
{
    $this->shop_id = $user->shop_id;
}
```

A model that sets none of these refuses to sync and throws an exception, so
nothing is shared by accident.

## Conflict strategies

Set it globally in `config/synq.php` (`conflict_strategy`) or per model
(`protected string $syncConflictStrategy = 'server_wins';`).

| Strategy | When a client edited an old version of the record |
|---|---|
| `merge` (default) | Fields the client changed are applied, everything else keeps the server value. A delete on either side wins. |
| `server_wins` | The client's change is dropped and the device gets the server record. |
| `client_wins` | The client's change overwrites the server record. |
| `last_write_wins` | The newer change wins. Client timestamps are corrected for clock drift using the server's time. |

Custom: define `resolveSyncConflict(array $change): array` on the model and
return `['action' => 'keep']`, `['action' => 'apply', 'data' => [...]]` or
`['action' => 'delete']`.

## Limits in v0.1

- Saves that bypass Eloquent (`Todo::where(...)->update([...])`, raw SQL)
  don't get a new version, so devices won't see them. Use model saves, or
  bump `sync_version` yourself.
- `forceDelete()` leaves no tombstone. Devices keep the record until they
  reinstall.
- If a record moves out of a user's scope (for example it's reassigned to
  another user), that user's devices keep their copy.
- Writes to synced models take a short lock on one counter row, so they are
  serialized. That's fine for typical app traffic. Very write-heavy tables
  should be measured.
- Synced models and the Synq tables must use the same database connection.
- Local queries filter the JSON `data` column with `json_extract`, which suits
  thousands of rows per table. Add your own indexed tables for heavy
  reporting.

## Development

```bash
cd laravel && composer install && vendor/bin/phpunit     # 15 tests
cd dart && dart pub get && dart test                     # 14 tests, two simulated devices
dart run tool/e2e.dart http://your-app.test/api/synq  # live check against a real Laravel app
```

`tool/e2e.dart` expects the test app to pick the user from an `X-User`
header. Never ship that middleware.

## License

MIT
