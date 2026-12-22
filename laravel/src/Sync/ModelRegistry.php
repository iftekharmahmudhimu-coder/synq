<?php

namespace Synq\Sync;

use Illuminate\Database\Eloquent\Model;
use InvalidArgumentException;
use Synq\Concerns\Syncable;

class ModelRegistry
{
    /** @param array<string, class-string<Model>> $models */
    public function __construct(private array $models)
    {
        foreach ($models as $table => $class) {
            if (! in_array(Syncable::class, class_uses_recursive($class), true)) {
                throw new InvalidArgumentException("Synq: {$class} (table '{$table}') must use the Syncable trait.");
            }
        }
    }

    /** @return class-string<Model>|null */
    public function resolve(string $table): ?string
    {
        return $this->models[$table] ?? null;
    }

    /** @return array<string, class-string<Model>> */
    public function all(): array
    {
        return $this->models;
    }
}
