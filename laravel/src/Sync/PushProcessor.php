<?php

namespace Synq\Sync;

use Illuminate\Contracts\Auth\Authenticatable;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\UniqueConstraintViolationException;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Log;
use Throwable;

/**
 * Applies a batch of client changes. Each change is handled in its own
 * transaction and gets one result:
 *
 *   applied   the change was made as sent
 *   conflict  the record had changed on the server; it was resolved and the
 *             client must replace its copy with the returned record
 *   rejected  not allowed or invalid; the client should drop the change
 */
class PushProcessor
{
    public function __construct(
        private ModelRegistry $registry,
        private ConflictResolver $resolver,
    ) {}

    /**
     * @param  array<int, array<string, mixed>>  $changes
     * @return array<int, array<string, mixed>>
     */
    public function process(?Authenticatable $user, array $changes): array
    {
        return array_map(fn (array $change) => $this->processOne($user, $change), $changes);
    }

    private function processOne(?Authenticatable $user, array $change): array
    {
        $changeId = (string) $change['change_id'];
        $userKey = $user ? (string) $user->getAuthIdentifier() : null;

        if ($previous = $this->previousResult($changeId, $userKey)) {
            return $previous;
        }

        $class = $this->registry->resolve((string) $change['table']);

        if ($class === null) {
            return $this->rejected($changeId, 'unknown_table');
        }

        try {
            return DB::transaction(function () use ($class, $user, $userKey, $change, $changeId) {
                $result = $this->apply($class, $user, $change, $changeId);

                if ($result['status'] !== 'rejected') {
                    DB::table('synq_applied_changes')->insert([
                        'change_id' => $changeId,
                        'user_key' => $userKey,
                        'result' => json_encode($result),
                        'created_at' => now(),
                    ]);
                }

                return $result;
            });
        } catch (UniqueConstraintViolationException) {
            // The same change was processed by a concurrent request.
            return $this->previousResult($changeId, $userKey) ?? $this->rejected($changeId, 'duplicate');
        } catch (Throwable $e) {
            Log::warning('Synq push failed', ['change_id' => $changeId, 'error' => $e->getMessage()]);

            return $this->rejected($changeId, 'error');
        }
    }

    /** @param class-string<Model> $class */
    private function apply(string $class, ?Authenticatable $user, array $change, string $changeId): array
    {
        $id = (string) $change['id'];

        /** @var Model|null $record */
        $record = $class::syncQueryFor($user)->lockForUpdate()->find($id);

        if ($record === null) {
            if ((new $class)->newQueryWithoutScopes()->whereKey($id)->exists()) {
                return $this->rejected($changeId, 'forbidden');
            }

            if ($change['op'] === 'delete') {
                // Created and deleted offline, never reached the server.
                return ['change_id' => $changeId, 'status' => 'applied', 'record' => null];
            }

            $record = new $class;
            $record->setAttribute($record->getKeyName(), $id);
            $this->fill($record, $change['data'] ?? []);
            $record->syncCreating($user);

            if (! $record->syncCanWrite($user)) {
                return $this->rejected($changeId, 'forbidden');
            }

            $record->save();

            return $this->result($changeId, 'applied', $record);
        }

        if (! $record->syncCanWrite($user)) {
            return $this->rejected($changeId, 'forbidden');
        }

        $baseVersion = isset($change['base_version']) ? (int) $change['base_version'] : null;

        if ($baseVersion === (int) $record->sync_version) {
            $this->perform($record, $change['op'] === 'delete'
                ? ['action' => 'delete']
                : ['action' => 'apply', 'data' => $change['data'] ?? []]);

            return $this->result($changeId, 'applied', $record);
        }

        $this->perform($record, $this->resolver->resolve($record, $change));

        return $this->result($changeId, 'conflict', $record);
    }

    private function perform(Model $record, array $resolution): void
    {
        switch ($resolution['action']) {
            case 'delete':
                if (! $record->trashed()) {
                    $record->delete();
                }
                break;

            case 'apply':
                if ($record->trashed()) {
                    $record->{$record->getDeletedAtColumn()} = null;
                }
                $this->fill($record, $resolution['data'] ?? []);
                $record->save();
                break;
        }
    }

    /**
     * Only $fillable attributes are taken from the client, and never the
     * key, sync columns, timestamps or the owner column.
     */
    private function fill(Model $record, array $data): void
    {
        $blocked = array_filter([
            $record->getKeyName(),
            'sync_version',
            $record->getDeletedAtColumn(),
            $record->getCreatedAtColumn(),
            $record->getUpdatedAtColumn(),
            $record->syncOwnerColumnName(),
        ]);

        foreach ($data as $key => $value) {
            if (! in_array($key, $blocked, true) && $record->isFillable($key)) {
                $record->setAttribute($key, $value);
            }
        }
    }

    private function result(string $changeId, string $status, Model $record): array
    {
        return [
            'change_id' => $changeId,
            'status' => $status,
            'record' => RecordPayload::from($record),
        ];
    }

    private function rejected(string $changeId, string $reason): array
    {
        return ['change_id' => $changeId, 'status' => 'rejected', 'reason' => $reason, 'record' => null];
    }

    private function previousResult(string $changeId, ?string $userKey): ?array
    {
        $row = DB::table('synq_applied_changes')->where('change_id', $changeId)->first();

        if ($row === null) {
            return null;
        }

        if ($row->user_key !== $userKey) {
            return $this->rejected($changeId, 'duplicate');
        }

        return json_decode($row->result, true);
    }
}
