<?php

namespace Synq;

use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\ServiceProvider;
use Synq\Console\PruneCommand;
use Synq\Sync\ModelRegistry;

class SynqServiceProvider extends ServiceProvider
{
    public function register(): void
    {
        $this->mergeConfigFrom(__DIR__.'/../config/synq.php', 'synq');

        $this->app->singleton(ModelRegistry::class, fn ($app) => new ModelRegistry(
            $app['config']->get('synq.models', [])
        ));
    }

    public function boot(): void
    {
        $this->loadRoutesFrom(__DIR__.'/../routes/synq.php');
        $this->loadMigrationsFrom(__DIR__.'/../database/migrations');

        if ($this->app->runningInConsole()) {
            $this->publishes([
                __DIR__.'/../config/synq.php' => config_path('synq.php'),
            ], 'synq-config');

            $this->commands([PruneCommand::class]);
        }

        // $table->syncable() adds the columns a synced table needs.
        Blueprint::macro('syncable', function () {
            /** @var Blueprint $this */
            $this->unsignedBigInteger('sync_version')->default(0)->index();
            $this->softDeletes();
        });
    }
}
