<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    public function up(): void
    {
        // A single row holding the global version counter. Every write to a
        // synced model takes the next number while holding a row lock, so
        // versions become visible in the same order they were assigned.
        Schema::create('synq_state', function (Blueprint $table) {
            $table->unsignedTinyInteger('id')->primary();
            $table->unsignedBigInteger('version')->default(0);
        });

        DB::table('synq_state')->insert(['id' => 1, 'version' => 0]);

        Schema::create('synq_applied_changes', function (Blueprint $table) {
            $table->string('change_id', 64)->primary();
            $table->string('user_key', 64)->nullable();
            $table->json('result');
            $table->timestamp('created_at')->nullable()->index();
        });
    }

    public function down(): void
    {
        Schema::dropIfExists('synq_applied_changes');
        Schema::dropIfExists('synq_state');
    }
};
