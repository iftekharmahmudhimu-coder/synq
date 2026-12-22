# synq/laravel

The Laravel side of [Synq](../README.md), offline-first sync for Flutter apps.

```bash
composer require synq/laravel
php artisan vendor:publish --tag=synq-config
php artisan migrate
```

Add `use Syncable;` to a model, `$table->syncable()` to its migration, and
register it in `config/synq.php`. See the [main README](../README.md) for
setup, access control and conflict strategies, and
[docs/PROTOCOL.md](../docs/PROTOCOL.md) for the endpoints.

Schedule `php artisan synq:prune` daily to trim the idempotency log.
