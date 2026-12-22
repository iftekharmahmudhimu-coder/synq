<?php

namespace Synq\Tests;

use Illuminate\Database\Schema\Blueprint;
use Illuminate\Foundation\Auth\User;
use Illuminate\Support\Facades\Schema;
use Orchestra\Testbench\TestCase as Orchestra;
use Synq\SynqServiceProvider;
use Synq\Tests\Fixtures\Note;
use Synq\Tests\Fixtures\Todo;

abstract class TestCase extends Orchestra
{
    protected function getPackageProviders($app): array
    {
        return [SynqServiceProvider::class];
    }

    protected function defineEnvironment($app): void
    {
        $app['config']->set('database.default', 'testing');
        $app['config']->set('database.connections.testing', [
            'driver' => 'sqlite',
            'database' => ':memory:',
            'prefix' => '',
        ]);
        $app['config']->set('synq.middleware', ['api']);
        $app['config']->set('synq.models', [
            'todos' => Todo::class,
            'notes' => Note::class,
        ]);
    }

    protected function defineDatabaseMigrations(): void
    {
        (require __DIR__.'/../database/migrations/2026_01_01_000000_create_synq_tables.php')->up();

        Schema::create('users', function (Blueprint $table) {
            $table->id();
            $table->string('name');
            $table->string('email');
            $table->string('password');
            $table->timestamps();
        });

        Schema::create('todos', function (Blueprint $table) {
            $table->uuid('id')->primary();
            $table->foreignId('user_id');
            $table->string('title');
            $table->boolean('done')->default(false);
            $table->string('secret')->nullable();
            $table->timestamps();
            $table->syncable();
        });

        Schema::create('notes', function (Blueprint $table) {
            $table->uuid('id')->primary();
            $table->text('body');
            $table->timestamps();
            $table->syncable();
        });
    }

    protected function makeUser(string $name = 'Rahim'): User
    {
        return User::forceCreate([
            'name' => $name,
            'email' => strtolower($name).'@example.com',
            'password' => 'x',
        ]);
    }
}
