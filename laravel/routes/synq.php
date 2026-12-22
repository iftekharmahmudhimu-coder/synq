<?php

use Illuminate\Support\Facades\Route;
use Synq\Http\Controllers\SyncController;

Route::prefix(config('synq.route_prefix'))
    ->middleware(config('synq.middleware'))
    ->group(function () {
        Route::post('push', [SyncController::class, 'push'])->name('synq.push');
        Route::get('pull', [SyncController::class, 'pull'])->name('synq.pull');
    });
