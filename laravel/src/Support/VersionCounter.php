<?php

namespace Synq\Support;

use Illuminate\Database\ConnectionInterface;
use RuntimeException;

class VersionCounter
{
    /**
     * Take the next global sync version.
     *
     * Must run inside a transaction: the row lock is held until commit, which
     * is what keeps version order equal to commit order. Without that, a pull
     * could move its cursor past a version that commits a moment later.
     */
    public static function next(ConnectionInterface $connection): int
    {
        if ($connection->transactionLevel() === 0) {
            throw new RuntimeException('Synq: VersionCounter::next() must be called inside a transaction.');
        }

        $row = $connection->table('synq_state')->where('id', 1)->lockForUpdate()->first();

        if ($row === null) {
            throw new RuntimeException('Synq: the synq_state table is empty. Run the Synq migrations.');
        }

        $next = (int) $row->version + 1;

        $connection->table('synq_state')->where('id', 1)->update(['version' => $next]);

        return $next;
    }

    public static function current(ConnectionInterface $connection): int
    {
        return (int) $connection->table('synq_state')->where('id', 1)->value('version');
    }
}
