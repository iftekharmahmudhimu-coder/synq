<?php

return [

    /*
    |--------------------------------------------------------------------------
    | Synced models
    |--------------------------------------------------------------------------
    |
    | The name clients use for a table => the Eloquent model behind it.
    | Every model listed here must use the Synq\Concerns\Syncable trait.
    |
    | 'todos' => App\Models\Todo::class,
    |
    */
    'models' => [],

    /*
    |--------------------------------------------------------------------------
    | Routes
    |--------------------------------------------------------------------------
    |
    | POST {prefix}/push and GET {prefix}/pull. Keep an auth middleware here:
    | the push and pull endpoints read and write your data.
    |
    */
    'route_prefix' => 'api/synq',

    'middleware' => ['api', 'auth:sanctum'],

    /*
    |--------------------------------------------------------------------------
    | Conflict strategy
    |--------------------------------------------------------------------------
    |
    | Used when a client edits a record that changed on the server after the
    | client last saw it. A model can override this with a
    | $syncConflictStrategy property or a resolveSyncConflict() method.
    |
    | merge           - keep server changes, apply only the fields the client
    |                   changed; a delete on either side wins (default)
    | server_wins     - drop the client change, send back the server record
    | client_wins     - the client change overwrites the server record
    | last_write_wins - the change with the newer timestamp wins
    |
    */
    'conflict_strategy' => 'merge',

    /*
    |--------------------------------------------------------------------------
    | Limits
    |--------------------------------------------------------------------------
    */
    'max_push_changes' => 500,

    'max_pull_limit' => 1000,

    'default_pull_limit' => 200,

    /*
    |--------------------------------------------------------------------------
    | Idempotency log
    |--------------------------------------------------------------------------
    |
    | Every processed change ID is remembered so a client that retries after a
    | dropped connection gets the same answer instead of a false conflict.
    | `php artisan synq:prune` removes entries older than this many days.
    |
    */
    'applied_changes_retention_days' => 30,

];
