# Synq protocol v1

Two HTTP endpoints, JSON in and out. Authentication is whatever middleware the
server puts in front of them (Sanctum by default).

## Versions

The server keeps one global counter. Every write to a synced record (create,
update, soft delete, restore) takes the next number and stores it in that
record's `sync_version`. The counter row stays locked until the write commits,
so versions become visible in increasing order. A client that has seen
everything up to version N can safely ask for "everything above N".

Clients create record IDs themselves (UUIDv7) so records can be made offline.

## Push

`POST {base}/push`

```json
{
  "changes": [
    {
      "change_id": "0193f1c2-...",
      "table": "todos",
      "id": "0193f1c0-...",
      "op": "upsert",
      "data": {"title": "Buy rice", "done": true},
      "changed_fields": ["done"],
      "base_version": 41,
      "changed_at": 1766400000000
    }
  ]
}
```

| Field | Meaning |
|---|---|
| `change_id` | Unique per change. The server remembers it, so a retried change returns the first answer. |
| `op` | `upsert` or `delete` |
| `data` | The full record as the client has it (ignored for `delete`) |
| `changed_fields` | The fields this device changed since `base_version`. Used by `merge`. |
| `base_version` | The server version the edit was made on. `null` means the server has never seen the record. |
| `changed_at` | Milliseconds since epoch, corrected to the server clock. Used by `last_write_wins`. |

Response:

```json
{
  "results": [
    {
      "change_id": "0193f1c2-...",
      "status": "conflict",
      "record": {"id": "0193f1c0-...", "version": 43, "deleted": false, "data": {"id": "...", "title": "Buy rice and dal", "done": true}}
    }
  ],
  "server_time": 1766400000123
}
```

| `status` | Meaning | What the client does |
|---|---|---|
| `applied` | Saved as sent (`base_version` matched) | Store `record`; drop the change |
| `conflict` | The record had moved on; the server resolved it | Store `record` (it's the resolved result); drop the change |
| `rejected` | `reason`: `forbidden`, `unknown_table`, `duplicate` or `error` | Drop the change, except `error`, which is retried |

`record` is `null` when a record created and deleted offline is pushed as a
delete the server never needed to apply.

The server processes changes one at a time, each in its own transaction, in
the order sent.

## Pull

`GET {base}/pull?cursor=41&limit=200`

```json
{
  "changes": [
    {"table": "todos", "id": "...", "version": 42, "deleted": false, "data": {"...": "..."}},
    {"table": "todos", "id": "...", "version": 43, "deleted": true, "data": null}
  ],
  "cursor": 43,
  "has_more": false,
  "server_time": 1766400000456
}
```

The response holds every record the user can see with `version > cursor`,
oldest first, in its current state. A record that changed five times appears
once. Save `cursor` and send it on the next pull. Keep pulling while
`has_more` is true.

## Client rules

1. Write locally first, then add an outbox entry. While an entry hasn't been
   sent, merge later edits to the same record into it (union of
   `changed_fields`, keep the original `base_version`).
2. When pulled data arrives for a record that still has outbox entries, show
   the server data with the pending fields laid over it. Don't change those
   entries' `base_version`: the server has to see them as stale so it can
   resolve the conflict.
3. When a push result arrives and the same record has newer outbox entries
   (made while the push was in flight), rebase them: set `base_version` to
   the returned version and rebuild their `data` from the returned record plus
   their own changed fields.
4. After a crash, resend changes that were in flight with the same
   `change_id`.
5. Push before pull.
