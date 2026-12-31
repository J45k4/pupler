# MCP integration

For a summary of Pupler's 98 MCP tools and their access rules, see
[native MCP tools and permissions](flexscript.md#native-mcp-tools-and-permissions).

Pupler exposes a Streamable HTTP MCP server at `/mcp`. It supports OAuth browser
login and receipt management: product/group lookup, standalone product creation
with `create_product`, receipt creation with multiple lines and an image, editing
and deleting receipts/lines, and viewing or replacing receipt images. Inventory tools find, add, edit, consume and delete inventory items
and organize them in containers. Shopping list tools list accessible lists and items, add and edit
items, remove or restore items, create or rename lists, and manage sharing. Todo
tools manage private and shared todo lists, todos, statuses, personal visibility
and sharing. [Time tracking](#time-tracking-projects-and-clients) covers timers,
time entries, shortcuts, reports, projects and clients.

After [migrating from SQLite](deployment.md#migrate-an-existing-installation),
sign in and reconnect each OAuth client to issue fresh tokens unless you
[retained credentials on the same service](deployment.md#retain-credentials-on-the-same-service).
Set `PUBLIC_ORIGIN=https://your-pupler-host` to the externally reachable origin.
The reverse proxy must forward `/mcp`, `/oauth/*`, `/.well-known/*`, and the
normal login, settings, and `/mcp/connections` routes to Pupler. Permit
image uploads up to 10 MiB.
Loopback HTTP works for local development; production requires an explicit origin.
OAuth client registration is limited to 20 requests per minute per source IP.
Behind a reverse proxy, set `TRUSTED_PROXY_IPS` to the proxy's IP address so
Pupler can use the client IP from `X-Forwarded-For`. Only list proxies that set
or append the real connecting address in that header.

Connect from Codex:

```sh
codex mcp add pupler --url https://your-pupler-host/mcp
codex mcp login pupler
```

Sign in with your Pupler username/password and approve the requested permissions.
Dynamic client registration and authorization code with PKCE S256 are supported.
Access tokens expire after 15 minutes; refresh tokens rotate and have a 30-day
absolute lifetime. Reusing an old refresh token revokes that connection.
Disconnect an app on the **MCP** page (`/mcp/connections`) to immediately revoke its
access, refresh tokens, and pending upload links. Normal browser logout ends the
browser session; connected apps stay connected until revoked or expired.

Permissions are `receipts:read`, `receipts:write`, `products:read`,
`products:write`, `inventory:read`, `inventory:write`, `shopping_lists:read`,
`shopping_lists:write`, `todos:read`, `todos:write`, `time:read`, `time:write`,
`projects:read`, `projects:write`, `clients:read`, and `clients:write`.
Administrators can also grant `time:read_all` and `time:write_all`.
`products:write` allows creating products directly with
`create_product` or inline via `new_product` in `create_receipt` and
`add_receipt_lines`; importing lines that use existing product IDs needs no
product-write permission. An app can only use permissions that its connected
[user account](access.md) currently has. Account changes apply on the next
request, including for previously issued tokens. Searching receipt groups
requires the app's `products:read` scope and receipt access on the account.
Use `get_account` to see the effective scopes and **Connected apps** at
`/mcp/connections` to edit or revoke the connection.

For example, ask Codex: **“Import this receipt photo into Pupler with every line,
reuse matching products, and keep the original image.”** Codex can read the image
and submit its extracted fields. Pupler validates and stores the supplied data;
it does not run a separate OCR service. Unclear amounts or product matches should
be resolved before saving.

The image workflow transfers the original file bytes:

1. Call `prepare_receipt_image_upload` with a filename and MIME type.
2. From the machine holding the image, `PUT` the file bytes to the returned
   `upload_url`, for example `curl --fail --upload-file receipt.jpg "$UPLOAD_URL"`.
   Treat this URL as a secret. It expires after 15 minutes and accepts one upload.
3. Optionally call `get_uploaded_receipt_image` to inspect the image.
4. Pass its `image_id` to `create_receipt` or `replace_receipt_image` before expiry.

Codex must have access to the original image file to perform step 2. Seeing an
image in a chat does not guarantee its original bytes are available to tools;
provide a local file when needed. PNG, JPEG, GIF, WebP, and AVIF are accepted,
up to 10 MiB. Images stay private behind Pupler authentication. Abandoned uploads
expire and are cleaned up automatically.

Example `create_receipt` arguments:

```json
{
  "idempotency_key": "receipt-import-unique-id",
  "store_name": "Example shop",
  "purchased_at": "2026-09-26T12:30:00+03:00",
  "currency": "EUR",
  "total_amount": 5.0,
  "image_id": "returned-upload-image-id",
  "lines": [
    {
      "product_id": 123,
      "quantity": 2,
      "unit": "pcs",
      "unit_price": 2.5,
      "line_total": 5.0
    }
  ]
}
```

`create_product` creates a standalone product (requiring `products:write`) with
`name`, `category`, and `is_perishable`, plus optional `barcode`, `default_unit`,
and `ingredient_id`. Each receipt line supplies exactly one of `product_id` or
`new_product`. A new inline product requires `name`, `category`, and
`is_perishable`; `barcode` and `default_unit` are optional. Search products first
to avoid duplicates. Receipt groups can be looked up and supplied through
`group_id`. Prices can be null when unknown, and negative prices can represent
discounts. The printed total is preserved and differences from calculated line
totals are reported. New receipts accept up to 300 lines.

The receipt, lines, any new products, and the image attachment commit together.
Reuse the same `idempotency_key` and arguments after a timeout; the original result
is returned without creating a duplicate. Keys are scoped to the OAuth connection.
`add_receipt_lines` also accepts an idempotency key. Deleting receipts/lines
unlinks their inventory references while preserving inventory items.

## Shopping list tools

`list_shopping_lists` returns only lists that include the connected user. It and
`list_shopping_list_items` return pages with `next_before_id`. List creation, listing,
and detail responses include the connected user's `hidden` status. List listing
includes hidden lists by default; pass `hidden: false` for visible lists or
`hidden: true` for hidden lists. Item listing shows
active items by default; set `removed` to `removed` or `all` to see hidden items.
The optional `done` filter selects bought or unbought items.

- Lists: `list_shopping_lists`, `get_shopping_list`, `create_shopping_list`,
  `rename_shopping_list`, `set_shopping_list_visibility`, `delete_shopping_list`.
- Items: `list_shopping_list_items`, `get_shopping_list_item`,
  `create_shopping_list_item`, `update_shopping_list_item`,
  `remove_shopping_list_item`, `restore_shopping_list_item`.
- Sharing: `list_shopping_list_members`, `share_shopping_list`,
  `set_shopping_list_member_role`, `remove_shopping_list_member`.

Reading requires `shopping_lists:read` and membership in the list. Changes
require `shopping_lists:write`. A `contributor` can set only `done` on an
active item. An `editor` can also add, edit, remove and restore items. A
`manager` can additionally rename, delete and share the list. With write access,
any member including a `viewer` can use `set_shopping_list_visibility`. Pass `{ list_id, hidden: true }` to hide a list or
`{ list_id, hidden: false }` to show it again. This preference is saved across
devices and does not affect other members, access permissions, or list items.
`remove_shopping_list_item` hides an item but preserves it for restoration;
`delete_shopping_list` permanently deletes the list and its items.

## Inventory tools

- Items: `list_inventory_items`, `get_inventory_item`, `create_inventory_item`,
  `update_inventory_item`, `consume_inventory_item`, `delete_inventory_item`.
- Containers: `list_inventory_containers`, `get_inventory_container`,
  `create_inventory_container`, `update_inventory_container`,
  `delete_inventory_container`.

Reading requires `inventory:read`; changes require `inventory:write`.
`list_inventory_items` shows unconsumed items by default; set `status` to
`consumed` or `all` to include used items. Filter by `query`, `container_id`
(`null` for unassigned items), `product_id`, or `ingredient_id`.
`consume_inventory_item` marks an item consumed, or reduces its quantity when a
smaller `quantity` is given. Deleting a container keeps its items and child
containers, which become unassigned or top-level. Container moves that would
create a cycle are rejected. Timestamps use ISO 8601 with an offset.

## Todo tools

- Lists: `list_todo_lists`, `get_todo_list`, `create_todo_list`,
  `rename_todo_list`, `set_todo_list_visibility`, `delete_todo_list`.
- Todos: `list_todos`, `get_todo`, `create_todo`, `update_todo`, `delete_todo`.
- Sharing: `list_todo_list_members`, `share_todo_list`,
  `set_todo_list_member_role`, `remove_todo_list_member`.

Reading requires `todos:read` and membership in the list. Changes require
`todos:write`. A `contributor` can set only `status` to `open` or `done` on
an active task. An `editor` can also create, edit, archive, restore and delete
tasks. A `manager` can additionally rename, delete and share the list. With
write access, any member including a `viewer` can hide or show a list for
themselves using `set_todo_list_visibility`. `list_todos` returns open todos across all accessible lists by
default; pass `list_id` to scope to one list, `status` (`open`, `done`,
`archived`, or `all`) to include other statuses, `query` to match titles, and
`due_after` / `due_before` (ISO 8601 with an offset) to filter by due date.
`create_todo` accepts an optional `completed_at`. Setting `status` to `done` on
a todo that is not already done sets `completed_at` automatically unless
provided (repeating `status: "done"` preserves an existing `completed_at` unless
overridden), setting `status` to `open` clears `completed_at` unless provided,
and archiving preserves `completed_at`. Write-only grants (`todos:write` without
`todos:read`) return minimal acknowledgements instead of existing todo details
or member lists. Prefer archiving with `update_todo` over `delete_todo` when
history should be kept; `delete_todo_list` permanently deletes the list and its
todos.

## Time tracking, projects and clients

Existing connections keep their permissions. Edit them on **MCP** at
`/mcp/connections` or reconnect. Use `get_account` to check the current grant.
Read and write permissions are independent. An app with only write access gets
an acknowledgement or IDs without the existing record details.

| Area | Read tools | Write tools |
| --- | --- | --- |
| Timers | `get_running_timer` | `start_timer`, `stop_timer`, `switch_timer`, `restart_timer` |
| Entries | `list_time_entries`, `get_time_entry` | `create_time_entry`, `update_time_entry`, `delete_time_entry`, `split_time_entry`, `merge_time_entries`, `bulk_update_time_entries` |
| Shortcuts | `list_time_quick_actions`, `suggest_time_descriptions` | `star_time_quick_action`, `unstar_time_quick_action` |
| Reports | `get_time_report`, `get_daily_time_report`, `compare_time_periods`, `find_time_gaps`, `find_time_overlaps` | — |
| Projects | `list_projects`, `get_project`, `preview_project_merge` | `create_project`, `update_project`, `archive_project`, `restore_project`, `merge_projects`, `delete_project` |
| Clients | `list_clients`, `get_client` | `create_client`, `update_client`, `archive_client`, `restore_client`, `merge_clients`, `delete_client` |

Time tools use `time:read` or `time:write` and default to the connected user,
even for administrators. For another user's entries, pass their `user_id`.
Use `user_id: null` for unassigned entries. These requests require the matching
administrator permission, `time:read_all` or `time:write_all`. Each includes
its personal equivalent. Both are opt-in. Entry lists, totals, daily reports and
comparisons accept `all_users: true` with `time:read_all` instead of `user_id`.
Gaps and overlaps always refer to one user. Stars are personal.

Projects and clients are shared. Each uses its own `:read` and `:write` scopes.
Grant the corresponding read permissions for project and client names in
reports. `get_project` includes personal usage with `time:read`. `get_client`
includes its projects with `projects:read`.

### Tracking and correcting time

1. Search `list_clients` and `list_projects` with `query` before creating anything.
   Filter projects by `client_id` when names overlap. Use the ID from the result.
2. Check `get_running_timer`. When idle, call `start_timer` with optional
   `project_id`, `description` and `started_at`. `restart_timer` copies a
   finished `entry_id` into a new timer when idle.
3. Use `stop_timer` to save the running timer, or `switch_timer` to stop it
   and start another in one transaction. Supply the running `entry_id` to guard
   against a concurrent switch. A timer needs a project before it can finish.
   Supply the missing `project_id` on stop or `previous_project_id` on switch.
   The new timer's `started_at` is also the old timer's end.

Use ISO timestamps with a UTC offset or `Z`. For example, to log 90 minutes
of completed work, call `create_time_entry` with the following arguments.

```json
{
  "project_id": 42,
  "description": "Review",
  "started_at": "2026-03-16T09:00:00+02:00",
  "duration_seconds": 5400
}
```

- Supply `ended_at` or `duration_seconds`. Edits use `entry_id` and `changes`.
  Set `description` to `null` to clear it. Pass the last `updated_at` as
  `expected_updated_at` on edits, deletes, splits, stops and switches to reject
  stale changes. Deleting a running timer discards it.
- `bulk_update_time_entries` accepts up to 100 distinct entries for one user.
  Pass `entry_ids` and shared `changes`, or `updates` containing `entry_id`,
  `changes` and optional `expected_updated_at` for each. The whole batch succeeds
  or rolls back.
- `split_time_entry` takes a `split_at` inside a completed entry. The first
  part keeps the ID. `merge_time_entries` combines 2–100 touching or overlapping
  completed entries for one project and owner. Supply a shared `description` if
  the originals differ. Clockify-linked entries cannot be split or combined.
- Star or unstar a shortcut with `project_id` (nullable) and `description`.
  Frequent combinations can still appear after unstarring. Filter description
  suggestions with `project_id` and optional `query`.

### Finding entries and reporting

`list_time_entries` filters by description `query`, `running`, `project_id`,
`client_id` and overlapping time range. It returns entire matching entries
and defaults to all dates. Supply just `from` or `to` for an open-ended search.
Reports clip entries to the requested interval and count running work through
the current instant. Overlapping entries each contribute their own duration.
Use `find_time_overlaps` to identify pairs and `find_time_gaps` for uncovered
intervals including the edges. Set `min_seconds` to ignore short intervals.

Use `timezone` (IANA name, default `UTC`) for calendar dates. `from` is
inclusive and `to` exclusive. A date like `2026-03-16` means local midnight.
Ranges include `today`, `yesterday`, `this_week`, `last_week`, `last_14_days`,
`last_30_days`, `this_month`, `last_month`, `this_year`, `last_year`, `all` and
`custom`. Weeks start on Monday. Reports default to today so far, daily reports
to this week. A custom report requires `from` and defaults `to` to now.
Daily averages use complete local days only.

For example, compare two weeks with `compare_time_periods` using the following
arguments. The difference is current minus previous. Percentage change is
`null` when the previous total is zero.

```json
{
  "timezone": "Europe/Helsinki",
  "current": { "from": "2026-03-23", "to": "2026-03-30" },
  "previous": { "from": "2026-03-16", "to": "2026-03-23" }
}
```

Entry, client and project lists use `limit` (default 30, maximum 100). Pass
`next_before_id` as `before_id` for the next page. Daily reports include empty
days and return up to 31 days per page. Pass `next_cursor` as `cursor`.
Shortcuts, gaps and overlaps use `next_offset` as `offset`.
For large histories, filter by project, client or date. A report query covers
up to 2,000 project groups across its time windows. Gap and overlap scans cover
up to 50,000 entries at a time.

### Managing shared projects and clients

Lists default to active records. Set `status` to `archived` or `all` to include
archived records. Create with `name` and optional `color` (`#RRGGBB`). Update
with `client_id` or `project_id` and a `changes` object. Set the project's
`changes.client_id` to `null` to detach it.

- Use `source_id` and `target_id` for merges. The target must be active. A merge
  archives the source by default. Use `archive_source: false` to leave it in
  place or `delete_source: true` to remove it. Failed merges roll back.
- `merge_clients` moves all projects and requires `clients:write` and
  `projects:write`. Archiving a client alone leaves its projects unchanged.
- `preview_project_merge` requires `projects:read` and `time:read`. Check
  `includes_all_users` before interpreting the counts. `merge_projects` moves
  all entries, including running timers. It requires `projects:write` and
  `time:write`, with `time:write_all` required for other or unassigned owners.
- Prefer archiving to preserve history. Recorded time, shortcuts and import links
  block project deletion. Linked projects and scheduled or active imports block
  client deletion.

Security and integration test coverage is described in [Testing](testing.md).
