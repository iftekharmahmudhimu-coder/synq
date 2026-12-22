<?php

namespace Synq\Tests\Fixtures;

use Illuminate\Database\Eloquent\Model;
use Synq\Concerns\Syncable;

class Todo extends Model
{
    use Syncable;

    protected string $syncOwnerColumn = 'user_id';

    protected $fillable = ['title', 'done', 'user_id'];

    protected $casts = ['done' => 'boolean'];
}
