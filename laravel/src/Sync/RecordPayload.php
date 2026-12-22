<?php

namespace Synq\Sync;

use Illuminate\Database\Eloquent\Model;

class RecordPayload
{
    public static function from(Model $record, ?string $table = null): array
    {
        $payload = [
            'id' => (string) $record->getKey(),
            'version' => (int) $record->sync_version,
            'deleted' => $record->trashed(),
            'data' => $record->trashed() ? null : $record->toSyncData(),
        ];

        return $table === null ? $payload : ['table' => $table] + $payload;
    }
}
