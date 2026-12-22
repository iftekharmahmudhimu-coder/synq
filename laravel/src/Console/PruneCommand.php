<?php

namespace Synq\Console;

use Illuminate\Console\Command;
use Illuminate\Support\Facades\DB;

class PruneCommand extends Command
{
    protected $signature = 'synq:prune {--days= : Keep entries newer than this many days}';

    protected $description = 'Delete old entries from the Synq idempotency log';

    public function handle(): int
    {
        $days = (int) ($this->option('days') ?? config('synq.applied_changes_retention_days', 30));

        $deleted = DB::table('synq_applied_changes')
            ->where('created_at', '<', now()->subDays($days))
            ->delete();

        $this->info("Deleted {$deleted} entries older than {$days} days.");

        return self::SUCCESS;
    }
}
