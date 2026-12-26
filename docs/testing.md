# Testing

Run the full suite with `bun test`. Tests start temporary Pupler servers and
SQLite databases; they do not use the installed service or its data.

For focused checks:

```sh
bun test test/punisher.test.ts
bun test --timeout 30000 test/mcp.test.ts test/mcp-time.test.ts test/mcp-time-math.test.ts
bun test test/api.test.ts test/e2e.test.ts
bun test test/migrations.test.ts
bun test test/api-cache.test.ts test/fetch-optimization.test.ts test/offline.test.ts test/offline-refresh.test.ts test/static-assets.test.ts
bun test test/data-updates.test.ts test/time-changes.test.ts test/receipt-page-data.test.ts
```

## Punisher security suite

`test/punisher.test.ts` is the security regression suite. Its main scope is
**authentication and authorization**: protected API routes and `/mcp` must reject
missing or invalid credentials across HTTP methods, and users must not gain
access to another user's time entries. It also checks that a browser session
cannot stand in for an MCP OAuth token or an upload link.

The suite covers related security boundaries: cross-origin browser mutations,
trusted public-origin configuration, safe image responses, and administrator-only
update checks. Public login, OAuth discovery, registration, and authorization
routes have different access rules, so they are not part of Punisher's
protected-route loop.

`/mcp/uploads/:token` uses a short-lived, single-use upload token rather than a
session or ordinary OAuth bearer token. Punisher checks that an invalid link is
rejected. `test/mcp.test.ts` tests the complete upload lifecycle, OAuth code and
refresh flows, scopes, revocation, and shopping-list viewer/editor permissions.
`test/mcp-time.test.ts` connects the MCP SDK to isolated HTTP servers with OAuth
and checks all 39 time, project and client tools, including permissions, timer
races, rollback and agreement with the web API. `test/mcp-time-math.test.ts`
checks calendar boundaries, daylight saving changes, gap detection and overlaps.

API and migration behavior live in `test/api.test.ts` and
`test/migrations.test.ts`; `test/e2e.test.ts` checks HTTP integration. Keep
automated tests focused on behavior and permissions. Inspect visual UI changes
in a browser instead of adding brittle DOM or screenshot assertions.

## Mobile action refresh checks

Use headless Chrome with a phone viewport and network emulation (800 ms latency,
400 kbps download, 100 kbps upload). Hold follow-up API reads and offline sync
requests separately so successful saves and durable local actions can be checked
before background requests finish. Release captured old responses afterwards and
check that they do not undo the newer state.

Check timer start/stop/edit/discard, shopping changes and the overview in the
same tab and another tab. Include a frozen/resumed tab, a real offline reload,
device storage failure, reconnect, and verification that sync creates no duplicate
records. Check report edits/deletions, duration and client/project totals,
pending reloads, discarding unsent work and editing again after acknowledgement.

For other forms, confirm saved values and removed records appear immediately
while their refresh is held. Include image upload/replacement/removal, filtered
receipt creation and paging, inventory moves and consumption, project merge,
account controls, integrations and locations. Use isolated test databases, local
vendor fixtures and a virtual WebAuthn authenticator on localhost.
