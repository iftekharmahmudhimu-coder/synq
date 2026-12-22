<?php

namespace Synq\Tests\Fixtures;

use Illuminate\Database\Eloquent\Model;
use Synq\Concerns\Syncable;

class Note extends Model
{
    use Syncable;

    protected bool $syncShared = true;

    protected string $syncConflictStrategy = 'server_wins';

    protected $fillable = ['body'];
}
