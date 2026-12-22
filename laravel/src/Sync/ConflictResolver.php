<?php

namespace Synq\Sync;

use Illuminate\Database\Eloquent\Model;
use Illuminate\Support\Carbon;
use InvalidArgumentException;

/**
 * Decides what happens when a client change was made against an old
 * version of a record.
 *
 * Returns one of:
 *   ['action' => 'keep']                      leave the server record as it is
 *   ['action' => 'apply', 'data' => [...]]    write these attributes (restores a deleted record)
 *   ['action' => 'delete']                    delete the record
 *
 * A model can take over by defining
 *   public function resolveSyncConflict(array $change): array
 * which returns the same shape. $this is the current server record.
 */
class ConflictResolver
{
    public function resolve(Model $server, array $change): array
    {
        if (method_exists($server, 'resolveSyncConflict')) {
            return $server->resolveSyncConflict($change);
        }

        return match ($server->syncConflictStrategy()) {
            'server_wins' => ['action' => 'keep'],
            'client_wins' => $this->clientWins($change),
            'last_write_wins' => $this->lastWriteWins($server, $change),
            'merge' => $this->merge($server, $change),
            default => throw new InvalidArgumentException(
                "Synq: unknown conflict strategy '{$server->syncConflictStrategy()}'."
            ),
        };
    }

    private function clientWins(array $change): array
    {
        return $change['op'] === 'delete'
            ? ['action' => 'delete']
            : ['action' => 'apply', 'data' => $change['data'] ?? []];
    }

    private function lastWriteWins(Model $server, array $change): array
    {
        $clientAt = isset($change['changed_at']) ? (int) $change['changed_at'] : 0;

        $serverTime = $server->trashed()
            ? $server->{$server->getDeletedAtColumn()}
            : $server->{$server->getUpdatedAtColumn()};

        $serverAt = $serverTime ? Carbon::parse($serverTime)->getTimestampMs() : 0;

        return $clientAt > $serverAt ? $this->clientWins($change) : ['action' => 'keep'];
    }

    /**
     * Field-level merge: fields the client did not touch keep their server
     * values. A delete on either side wins over edits.
     */
    private function merge(Model $server, array $change): array
    {
        if ($change['op'] === 'delete') {
            return ['action' => 'delete'];
        }

        if ($server->trashed()) {
            return ['action' => 'keep'];
        }

        $data = $change['data'] ?? [];
        $fields = $change['changed_fields'] ?? array_keys($data);

        return ['action' => 'apply', 'data' => array_intersect_key($data, array_flip($fields))];
    }
}
