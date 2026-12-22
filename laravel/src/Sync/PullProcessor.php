<?php

namespace Synq\Sync;

use Illuminate\Contracts\Auth\Authenticatable;

/**
 * Returns every record this user can see whose version is above the cursor,
 * oldest first, across all synced tables.
 */
class PullProcessor
{
    public function __construct(private ModelRegistry $registry) {}

    /** @return array{changes: array<int, array>, cursor: int, has_more: bool} */
    public function process(?Authenticatable $user, int $cursor, int $limit, ?array $tables = null): array
    {
        $candidates = [];

        foreach ($this->registry->all() as $table => $class) {
            if ($tables !== null && ! in_array($table, $tables, true)) {
                continue;
            }

            // limit + 1 per table: if the merged list is longer than limit,
            // there is more to fetch.
            $rows = $class::syncQueryFor($user)
                ->where('sync_version', '>', $cursor)
                ->orderBy('sync_version')
                ->limit($limit + 1)
                ->get();

            foreach ($rows as $row) {
                $candidates[] = RecordPayload::from($row, $table);
            }
        }

        usort($candidates, fn ($a, $b) => $a['version'] <=> $b['version']);

        $hasMore = count($candidates) > $limit;
        $changes = array_slice($candidates, 0, $limit);

        return [
            'changes' => $changes,
            'cursor' => $changes === [] ? $cursor : end($changes)['version'],
            'has_more' => $hasMore,
        ];
    }
}
