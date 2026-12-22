<?php

namespace Synq\Tests;

use Illuminate\Foundation\Auth\User;
use Illuminate\Support\Str;
use Synq\Tests\Fixtures\Note;
use Synq\Tests\Fixtures\Todo;

class SyncTest extends TestCase
{
    private function push(User $user, array $changes): array
    {
        return $this->actingAs($user)
            ->postJson('/api/synq/push', ['changes' => $changes])
            ->assertOk()
            ->json('results');
    }

    private function pull(User $user, int $cursor = 0, int $limit = 200): array
    {
        return $this->actingAs($user)
            ->getJson("/api/synq/pull?cursor={$cursor}&limit={$limit}")
            ->assertOk()
            ->json();
    }

    private function change(array $overrides): array
    {
        return $overrides + [
            'change_id' => (string) Str::uuid(),
            'table' => 'todos',
            'op' => 'upsert',
            'changed_at' => now()->getTimestampMs(),
        ];
    }

    public function test_client_creates_a_record_and_owner_is_set_by_server(): void
    {
        $user = $this->makeUser();
        $id = (string) Str::uuid();

        $results = $this->push($user, [$this->change([
            'id' => $id,
            'data' => ['title' => 'Buy rice', 'done' => false, 'user_id' => 999],
        ])]);

        $this->assertSame('applied', $results[0]['status']);
        $this->assertSame(1, $results[0]['record']['version']);
        $this->assertSame($user->id, Todo::find($id)->user_id);
    }

    public function test_pull_returns_changes_after_the_cursor(): void
    {
        $user = $this->makeUser();
        $a = (string) Str::uuid();
        $b = (string) Str::uuid();

        $this->push($user, [
            $this->change(['id' => $a, 'data' => ['title' => 'A']]),
            $this->change(['id' => $b, 'data' => ['title' => 'B']]),
        ]);

        $page = $this->pull($user);
        $this->assertCount(2, $page['changes']);
        $this->assertSame(2, $page['cursor']);
        $this->assertFalse($page['has_more']);
        $this->assertSame('todos', $page['changes'][0]['table']);

        $this->assertCount(0, $this->pull($user, $page['cursor'])['changes']);
    }

    public function test_pull_paginates_across_tables(): void
    {
        $user = $this->makeUser();

        foreach (range(1, 3) as $i) {
            Todo::create(['title' => "T{$i}", 'user_id' => $user->id]);
            Note::create(['body' => "N{$i}"]);
        }

        $first = $this->pull($user, 0, 4);
        $this->assertCount(4, $first['changes']);
        $this->assertTrue($first['has_more']);
        $this->assertSame([1, 2, 3, 4], array_column($first['changes'], 'version'));

        $second = $this->pull($user, $first['cursor'], 4);
        $this->assertSame([5, 6], array_column($second['changes'], 'version'));
        $this->assertFalse($second['has_more']);
    }

    public function test_stale_edits_to_different_fields_are_merged(): void
    {
        $user = $this->makeUser();
        $id = (string) Str::uuid();
        $this->push($user, [$this->change(['id' => $id, 'data' => ['title' => 'Old', 'done' => false]])]);

        // Phone A renames it (base v1 -> v2).
        $this->push($user, [$this->change([
            'id' => $id, 'base_version' => 1,
            'data' => ['title' => 'New', 'done' => false], 'changed_fields' => ['title'],
        ])]);

        // Phone B, still on v1, marks it done.
        $results = $this->push($user, [$this->change([
            'id' => $id, 'base_version' => 1,
            'data' => ['title' => 'Old', 'done' => true], 'changed_fields' => ['done'],
        ])]);

        $this->assertSame('conflict', $results[0]['status']);
        $this->assertSame('New', $results[0]['record']['data']['title']);
        $this->assertTrue($results[0]['record']['data']['done']);
        $this->assertSame(3, $results[0]['record']['version']);
    }

    public function test_up_to_date_edit_is_applied(): void
    {
        $user = $this->makeUser();
        $id = (string) Str::uuid();
        $this->push($user, [$this->change(['id' => $id, 'data' => ['title' => 'A']])]);

        $results = $this->push($user, [$this->change([
            'id' => $id, 'base_version' => 1, 'data' => ['title' => 'B'], 'changed_fields' => ['title'],
        ])]);

        $this->assertSame('applied', $results[0]['status']);
        $this->assertSame('B', Todo::find($id)->title);
    }

    public function test_server_wins_strategy_keeps_server_record(): void
    {
        $user = $this->makeUser();
        $id = Note::create(['body' => 'v1'])->id;
        Note::find($id)->update(['body' => 'v2 from admin']);

        $results = $this->push($user, [$this->change([
            'table' => 'notes', 'id' => $id, 'base_version' => 1, 'data' => ['body' => 'phone'],
        ])]);

        $this->assertSame('conflict', $results[0]['status']);
        $this->assertSame('v2 from admin', $results[0]['record']['data']['body']);
        $this->assertSame('v2 from admin', Note::find($id)->body);
    }

    public function test_last_write_wins_uses_timestamps(): void
    {
        config(['synq.conflict_strategy' => 'last_write_wins']);
        $user = $this->makeUser();
        $id = (string) Str::uuid();
        $this->push($user, [$this->change(['id' => $id, 'data' => ['title' => 'A']])]);
        Todo::find($id)->update(['title' => 'Server']);

        $older = $this->push($user, [$this->change([
            'id' => $id, 'base_version' => 1, 'data' => ['title' => 'Old phone'],
            'changed_at' => now()->subHour()->getTimestampMs(),
        ])]);
        $this->assertSame('Server', $older[0]['record']['data']['title']);

        $newer = $this->push($user, [$this->change([
            'id' => $id, 'base_version' => 1, 'data' => ['title' => 'New phone'],
            'changed_at' => now()->addMinute()->getTimestampMs(),
        ])]);
        $this->assertSame('New phone', $newer[0]['record']['data']['title']);
    }

    public function test_delete_creates_a_tombstone_that_is_pulled(): void
    {
        $user = $this->makeUser();
        $id = (string) Str::uuid();
        $this->push($user, [$this->change(['id' => $id, 'data' => ['title' => 'A']])]);

        $results = $this->push($user, [$this->change(['id' => $id, 'op' => 'delete', 'base_version' => 1])]);
        $this->assertSame('applied', $results[0]['status']);
        $this->assertTrue($results[0]['record']['deleted']);

        $page = $this->pull($user, 1);
        $this->assertCount(1, $page['changes']);
        $this->assertTrue($page['changes'][0]['deleted']);
        $this->assertNull($page['changes'][0]['data']);
        $this->assertSame(2, $page['changes'][0]['version']);
    }

    public function test_stale_edit_does_not_resurrect_deleted_record_when_merging(): void
    {
        $user = $this->makeUser();
        $id = (string) Str::uuid();
        $this->push($user, [$this->change(['id' => $id, 'data' => ['title' => 'A']])]);
        $this->push($user, [$this->change(['id' => $id, 'op' => 'delete', 'base_version' => 1])]);

        $results = $this->push($user, [$this->change([
            'id' => $id, 'base_version' => 1, 'data' => ['title' => 'edit'], 'changed_fields' => ['title'],
        ])]);

        $this->assertSame('conflict', $results[0]['status']);
        $this->assertTrue($results[0]['record']['deleted']);
    }

    public function test_retried_change_returns_same_result_without_new_version(): void
    {
        $user = $this->makeUser();
        $change = $this->change(['id' => (string) Str::uuid(), 'data' => ['title' => 'Once']]);

        $first = $this->push($user, [$change]);
        $second = $this->push($user, [$change]);

        $this->assertSame($first, $second);
        $this->assertSame(1, Todo::count());
        $this->assertSame(1, $this->pull($user)['cursor']);
    }

    public function test_users_cannot_see_or_change_each_others_records(): void
    {
        $rahim = $this->makeUser('Rahim');
        $karim = $this->makeUser('Karim');
        $id = (string) Str::uuid();
        $this->push($rahim, [$this->change(['id' => $id, 'data' => ['title' => 'Private']])]);

        $this->assertCount(0, $this->pull($karim)['changes']);

        $results = $this->push($karim, [$this->change([
            'id' => $id, 'base_version' => 1, 'data' => ['title' => 'Hacked'],
        ])]);
        $this->assertSame('rejected', $results[0]['status']);
        $this->assertSame('forbidden', $results[0]['reason']);
        $this->assertSame('Private', Todo::find($id)->title);
    }

    public function test_non_fillable_fields_and_unknown_tables_are_ignored(): void
    {
        $user = $this->makeUser();
        $id = (string) Str::uuid();

        $results = $this->push($user, [
            $this->change(['id' => $id, 'data' => ['title' => 'A', 'secret' => 'x', 'sync_version' => 999]]),
            $this->change(['table' => 'users', 'id' => '1', 'data' => ['name' => 'x']]),
        ]);

        $this->assertSame('applied', $results[0]['status']);
        $this->assertNull(Todo::find($id)->secret);
        $this->assertSame(1, Todo::find($id)->sync_version);
        $this->assertSame('unknown_table', $results[1]['reason']);
    }

    public function test_server_side_edits_get_new_versions(): void
    {
        $user = $this->makeUser();
        $todo = Todo::create(['title' => 'A', 'user_id' => $user->id]);
        $todo->update(['done' => true]);
        $todo->save(); // no changes: no new version

        $this->assertSame(2, $todo->fresh()->sync_version);
        $todo->delete();
        $this->assertSame(3, Todo::withTrashed()->find($todo->id)->sync_version);
        $todo->restore();
        $this->assertSame(4, Todo::find($todo->id)->sync_version);
    }

    public function test_offline_create_then_delete_is_accepted(): void
    {
        $user = $this->makeUser();

        $results = $this->push($user, [$this->change(['id' => (string) Str::uuid(), 'op' => 'delete'])]);

        $this->assertSame('applied', $results[0]['status']);
        $this->assertNull($results[0]['record']);
    }

    public function test_push_validates_input(): void
    {
        $this->actingAs($this->makeUser())
            ->postJson('/api/synq/push', ['changes' => [['table' => 'todos', 'op' => 'explode']]])
            ->assertStatus(422);
    }
}
