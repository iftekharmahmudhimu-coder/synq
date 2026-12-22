<?php

namespace Synq\Concerns;

use Illuminate\Contracts\Auth\Authenticatable;
use Illuminate\Database\Eloquent\Builder;
use Illuminate\Database\Eloquent\SoftDeletes;
use Illuminate\Support\Str;
use LogicException;
use Synq\Support\VersionCounter;

/**
 * Makes an Eloquent model syncable.
 *
 * The table needs a string/UUID primary key (clients create IDs offline) and
 * the columns added by $table->syncable(): sync_version and deleted_at.
 *
 * Who can see and change records — pick one:
 *   protected string $syncOwnerColumn = 'user_id';   // each user syncs their own rows
 *   protected bool $syncShared = true;               // every authenticated user syncs all rows
 *   or override syncScope(), syncCanWrite() and syncCreating() yourself.
 *
 * Clients can only write attributes listed in $fillable.
 *
 * @property int $sync_version
 */
trait Syncable
{
    use SoftDeletes;

    public static function bootSyncable(): void
    {
        static::saving(function ($model) {
            if (! $model->exists && blank($model->getKey())) {
                $model->setAttribute($model->getKeyName(), (string) Str::uuid7());
            }

            if (! $model->exists || $model->isDirty()) {
                $model->sync_version = VersionCounter::next($model->getConnection());
            }
        });
    }

    public function initializeSyncable(): void
    {
        $this->incrementing = false;
        $this->keyType = 'string';
    }

    /**
     * Saves run in a transaction so the version lock is held until commit.
     */
    public function save(array $options = [])
    {
        return $this->getConnection()->transaction(fn () => parent::save($options));
    }

    /**
     * A soft delete is a sync change too: it gets a new version so clients
     * receive the tombstone on their next pull.
     */
    protected function runSoftDelete()
    {
        $this->getConnection()->transaction(function () {
            $query = $this->setKeysForSaveQuery($this->newModelQuery());

            $time = $this->freshTimestamp();
            $version = VersionCounter::next($this->getConnection());

            $columns = [
                $this->getDeletedAtColumn() => $this->fromDateTime($time),
                'sync_version' => $version,
            ];

            $this->{$this->getDeletedAtColumn()} = $time;
            $this->sync_version = $version;

            if ($this->usesTimestamps() && ! is_null($this->getUpdatedAtColumn())) {
                $this->{$this->getUpdatedAtColumn()} = $time;
                $columns[$this->getUpdatedAtColumn()] = $this->fromDateTime($time);
            }

            $query->update($columns);

            $this->syncOriginalAttributes(array_keys($columns));
        });

        $this->fireModelEvent('trashed', false);
    }

    /**
     * The records this user may pull and push, trashed ones included.
     */
    public static function syncQueryFor(?Authenticatable $user): Builder
    {
        $model = new static;

        return $model->syncScope($model->newQuery()->withTrashed(), $user);
    }

    public function syncScope(Builder $query, ?Authenticatable $user): Builder
    {
        if ($owner = $this->syncOwnerColumnName()) {
            return $user === null
                ? $query->whereRaw('1 = 0')
                : $query->where($owner, $user->getAuthIdentifier());
        }

        if ($this->syncIsShared()) {
            return $query;
        }

        throw new LogicException(sprintf(
            'Synq: %s must set $syncOwnerColumn, set $syncShared = true, or override syncScope().',
            static::class
        ));
    }

    public function syncCanWrite(?Authenticatable $user): bool
    {
        if ($owner = $this->syncOwnerColumnName()) {
            return $user !== null && (string) $this->getAttribute($owner) === (string) $user->getAuthIdentifier();
        }

        return $this->syncIsShared() && $user !== null;
    }

    /**
     * Called before a record created by a client is saved.
     */
    public function syncCreating(?Authenticatable $user): void
    {
        if (($owner = $this->syncOwnerColumnName()) && $user !== null) {
            $this->setAttribute($owner, $user->getAuthIdentifier());
        }
    }

    /**
     * The record data sent to clients (hidden attributes stay hidden).
     */
    public function toSyncData(): array
    {
        $data = $this->attributesToArray();

        unset($data['sync_version'], $data[$this->getDeletedAtColumn()]);

        return $data;
    }

    public function syncConflictStrategy(): string
    {
        return property_exists($this, 'syncConflictStrategy') && $this->syncConflictStrategy
            ? $this->syncConflictStrategy
            : config('synq.conflict_strategy', 'merge');
    }

    public function syncOwnerColumnName(): ?string
    {
        return property_exists($this, 'syncOwnerColumn') && $this->syncOwnerColumn
            ? $this->syncOwnerColumn
            : null;
    }

    protected function syncIsShared(): bool
    {
        return property_exists($this, 'syncShared') && $this->syncShared === true;
    }
}
