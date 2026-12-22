<?php

namespace Synq\Http\Controllers;

use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Routing\Controller;
use Synq\Sync\PullProcessor;
use Synq\Sync\PushProcessor;

class SyncController extends Controller
{
    public function push(Request $request, PushProcessor $processor): JsonResponse
    {
        $max = (int) config('synq.max_push_changes', 500);

        $validated = $request->validate([
            'changes' => ['present', 'array', "max:{$max}"],
            'changes.*.change_id' => ['required', 'string', 'max:64'],
            'changes.*.table' => ['required', 'string', 'max:64'],
            'changes.*.id' => ['required', 'string', 'max:64'],
            'changes.*.op' => ['required', 'in:upsert,delete'],
            'changes.*.data' => ['nullable', 'array'],
            'changes.*.changed_fields' => ['nullable', 'array'],
            'changes.*.changed_fields.*' => ['string'],
            'changes.*.base_version' => ['nullable', 'integer', 'min:0'],
            'changes.*.changed_at' => ['nullable', 'integer', 'min:0'],
        ]);

        return response()->json([
            'results' => $processor->process($request->user(), $validated['changes']),
            'server_time' => now()->getTimestampMs(),
        ]);
    }

    public function pull(Request $request, PullProcessor $processor): JsonResponse
    {
        $max = (int) config('synq.max_pull_limit', 1000);

        $validated = $request->validate([
            'cursor' => ['nullable', 'integer', 'min:0'],
            'limit' => ['nullable', 'integer', 'min:1', "max:{$max}"],
            'tables' => ['nullable', 'string'],
        ]);

        $tables = isset($validated['tables'])
            ? array_values(array_filter(explode(',', $validated['tables'])))
            : null;

        return response()->json($processor->process(
            $request->user(),
            (int) ($validated['cursor'] ?? 0),
            (int) ($validated['limit'] ?? config('synq.default_pull_limit', 200)),
            $tables,
        ) + ['server_time' => now()->getTimestampMs()]);
    }
}
