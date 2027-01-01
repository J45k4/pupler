# Pupler in Flexscript

Pupler runs as a single native Linux process. Flexscript handles the HTTP API,
Monolith renders the signed-in pages, and FlexDB stores both records and pictures.
The [deployment guide](deployment.md) covers existing installations and rollback.

## Run locally

From the Pupler repository root, use the local checkout in `./flexscript/`.
It is ignored by Git and Docker. Its compiler and libraries are used together.
See [Toolchain](#toolchain) for the required SDK and native libraries.

```sh
./flex/setup.sh
./flex/build.sh run
```

Open [localhost:5995](http://localhost:5995) and create the first administrator.
Use **localhost** consistently for passkeys and offline data. The server binds to
IPv4 loopback. A new database is created at `./pupler.flexdb` on first launch.
To choose a different port and database, pass both arguments in order.

```sh
./flex/build.sh run 5997 /tmp/pupler-demo.flexdb
```

Use a private directory for real data. Complete initial setup before exposing
the instance through a proxy. Anyone who can reach an empty instance can claim
the first account. Run one process per database.

### Toolchain

- The target is Linux x86-64 with glibc, the C.UTF-8 locale, zoneinfo, libsodium
  and OpenSSL 3. HTTPS connections use system CA certificates. Passkeys require
  libfido2 1.15 or newer with CBOR support and `fido_cred_set_attobj`.
  The SQLite importer and test fixtures need libsqlite3.
- Setup clones the revision in [flexscript.lock](../flexscript.lock) if the
  directory is absent. For offline bootstrap, set `FLEXSCRIPT_REPOSITORY` to a
  local clone and `FLEXSCRIPT_COMPILER` to a working seed. Setup preserves an
  existing checkout and reports revision differences.
- Setup needs a working Flexscript seed compiler. It first looks in the local
  checkout and downloads a pinned, checksum-verified seed if needed. Set
  `FLEXSCRIPT_COMPILER` to supply a specific binary. Use `--download-seed`
  to reproduce the clean CI bootstrap.
  If the seed predates compiler annotations, `./flex/setup.sh --upgrade-seed`
  upgrades a temporary copy. Setup compares two consecutive self-builds before
  installing the compiler at `./flexscript/build/flexscript`. Clear the override
  afterwards to use that binary for application builds.
- Building uses a POSIX shell and GNU coreutils. `./flex/build.sh build` writes
  `dist/pupler-server`, `dist/pupler-cli` and `dist/pupler-import`. The built
  server embeds its CSS, JavaScript, offline shell, icon and MCP tool schema. It
  runs without source files, a compiler or any JavaScript runtime.

The locked SDK includes the web service libraries, Monolith sync and the
native model verifier. On a fresh checkout, build and verify them from
the Pupler root.

```sh
./flex/setup.sh
./flex/build.sh verify
./flex/build.sh build
```

If you already have a local SDK checkout, check its working tree before
switching revisions. Setup leaves its branch and local edits in place.

### Library boundaries

The SDK's `docs/web-services.md` documents the interfaces and a standalone
clock service in `examples/web-services/tools.flex`. All imports below resolve
through the local `FLEXSCRIPT_LIB`.

| SDK import | Shared behavior | Pupler owns |
| --- | --- | --- |
| `http/server.flex` and `monolith/requests.flex` | HTTP framing, bounded receives, request routing, forms, same-origin checks, streams and deferred connections | Public origin configuration, application headers, routes and jobs |
| `monolith/permissions.flex` | Protected method and path dispatch, browser and admin guards, scope sets, ownership and ordered resource roles | Authenticated identities, route declarations, membership lookup and record visibility |
| `monolith/sync-flexdb.flex` and the Monolith sync browser modules | Persistent operation receipts, a device queue, optimistic projections, typed references, retries and public shell caching | Eligible resources, how edits change a record, permissions, transaction boundaries, history windows and conflict messages |
| `auth` | Passwords, bearer and cookie parsing, credential issuance, fixed-window limits and passkeys | Accounts, sessions, API key rows and sign-in policy |
| `oauth` | Discovery, redirects, PKCE, consent decisions, token lifetimes, rotation and revocation rules | Client registrations, consent screen, grant records, scope selection and transactions |
| `mcp` | JSON-RPC, registered tools, alternative scope sets and schema validation | The 98 definitions, team rules, domain validators, handlers and ownership checks |
| `encoding`, `json/nodes.flex` and `json/decimal.flex` | Base64url, URI components, UTF-8, JSON traversal and fixed-point conversion | Domain formats, limits and display |
| `datetime` | Timestamps, timezone conversion, calendar periods and interval pages | Report filters, time-entry records and totals |

### Route and record access

[The API registry](../flex/routes.flex) declares the permitted methods, paths
and credentials. Each [resource](../flex/model.flex) supplies its collection
and detail guard. Both JSON requests and the destination of a submitted form
go through the same dispatcher. Public sign-in, setup, sign-out and invitation
routes are explicit. An unknown route has no handler. A browser session is
required to manage credentials, and administration also requires the current
administrator role. An API key owned by an administrator cannot satisfy that
browser requirement. The UI can check a route before showing an action.
Dispatch checks it again.

[Account rules](../flex/access.flex) load from FlexDB on each authenticated
request. The server combines account permissions with method-specific scopes,
record ownership, list membership and any delegated scopes. See the
[user access guide](access.md) for defaults, overrides and upgrade behavior.

[Record access](../flex/resources.flex) filters FlexDB scans before counting
and pagination. It also checks decoded records for detail reads and changes.
Shopping and todo memberships must match the current actor and the specific
list. Contributors can check and uncheck items, Editors can change items and
Managers can change the list and sharing. All roles can hide a list for
themselves when the account can edit the module.
Offline retries require module write access and check the account, client and
visibility of both the saved snapshot and the live row. A successful deletion
can still be acknowledged with its ID and deletion flag.

OAuth and MCP use separate token and scope checks. MCP handlers share the
record policies with the API. Monolith supplies the dispatch mechanism and
predicates. The application must enforce the appropriate policy at each
entry point, including queries, offline operations and retained streams.

For source development the entry point [pupler.flex](../pupler.flex) loads
assets from the repository. Restart after changing assets.

```sh
FLEXSCRIPT_LIB="$PWD/flexscript/libs" ./flexscript/build/flexscript run pupler.flex 5995 pupler.flexdb
```

## Try a copy of existing data

Use a **consistent backup** from the final SQLite schema and its matching
`files/` tree. Use the existing [backup procedure](deployment.md) to include
committed WAL data. A copy of just the open SQLite file can miss recent changes.
Keep the original backup. The [importer](../flex/import.flex) opens SQLite
read-only and writes to a new destination. Run it from source with the local
SDK or use the [standalone executable](deployment.md#convert-on-a-separate-server).

```sh
FLEXSCRIPT_LIB="$PWD/flexscript/libs" ./flexscript/build/flexscript run flex/import.flex /path/to/backup/pupler.db ./trial.flexdb
./dist/pupler-server 5995 ./trial.flexdb
```

The second argument defaults to `pupler.flexdb` beside the SQLite file. The
optional third argument defaults to `files/` in that same source directory.
`DATA_PATH=/path/to/backup ./dist/pupler-import --migrate` reads `pupler.db`
and writes `pupler.flexdb` in that directory.

The importer checks SQLite integrity, foreign keys, tables and columns. It imports
IDs, sequence high water marks, relations, password hashes, passkeys, encrypted
integration settings and file data. Attachment paths must stay inside the files
tree without symlinks. Each imported file must be smaller than 64 MiB.
The importer reopens the temporary FlexDB, checks its integrity, ID sequences
and attachment sizes, then publishes it without replacing an existing path.
An interrupted import can leave a private `.import-<pid>` file.

The importer and REST API accept instants from year 0001 through 9999,
including dates before 1970. For example, `1969-12-31T23:59:59.999Z` is a
valid instant one millisecond before the Unix epoch. An invalid date or
an offset that puts the UTC instant outside the supported years aborts
the import without publishing a destination.

Sign in again after a default import. Sessions, invitations, personal API keys, OAuth
authorization requests and tokens, and unfinished MCP uploads are excluded.
Issue new keys and reconnect clients to the trial origin. Passkeys remain bound
to the relying-party domain on which they were enrolled. A passkey-only account
for another domain will need a suitable invitation or password before local use.
Pending changes in an older browser profile stay in that profile. Sync them before
taking the backup if they need to be included.

For a cutover at the original origin, see
[retaining credentials on the same service](deployment.md#retain-credentials-on-the-same-service).
The importer also recognizes SQLite UTC timestamps in `YYYY-MM-DD HH:MM:SS` format.

Browser sessions use `pupler_session`. When a browser presents a valid
`pupler_flex_session`, Pupler moves the token to `pupler_session` with its
remaining lifetime and clears the old name. If both sessions belong to
the same account, `pupler_session` takes precedence. If they belong to
different accounts, sign in again to select the account. Signing out clears
both names. The former `PUPLER_LEGACY_SESSION_COOKIE` setting can be removed.

### Back up and restore FlexDB

Stop the native process first. The backup command takes a shared lock, copies
the complete database and checks the private copy before publishing. Both
arguments must refer to different paths and the destination must be new.

```sh
./dist/pupler-server --backup ./trial.flexdb ./trial-backup.flexdb
./dist/pupler-server --backup ./trial-backup.flexdb ./restored.flexdb
./dist/pupler-server 5995 ./restored.flexdb
```

A native backup includes pictures, sync receipts and **all authentication
records**, including active sessions. Protect it accordingly. Keep the Clockify encryption key in a
separate secure location. Restoring to a new path leaves the original intact.
The server creates both sync tables together when opening an older database.
A partial ledger or mismatched totals fail validation. A backup only knows
about commits made before it was taken. Keep test restores off the live origin.
To roll back, restore the previous application, original database and files.
There is no reverse importer or automatic cutover.

## Application features

| Area | Native workflows |
| --- | --- |
| Time | Per-user timers, switching, manual entries, history, pinned and frequent actions, clients, project merge, weekly calendar with drag selection and monthly reports |
| Shopping and todos | Private lists, sharing roles, personal hiding, done and removed history, restoration and archiving |
| Products and purchases | Ingredients, product links and pictures, receipt board with store, group and date filters, line items, category and monthly spending, product statistics |
| Household | Inventory tree, nested containers, expiry and consumption, recipes, ingredient links, galleries and meal plans |
| Locations | Places and tracks, point editing and map display. Street tiles load from OpenStreetMap only when requested |
| Accounts | Passwords, invitations, passkeys, sessions, API keys, user administration and OAuth connections |
| Integrations | MCP at `/mcp`, OAuth discovery and consent, receipt uploads, Clockify configuration, imports, schedules and job events |

**Timer**, **Overview** and the time entry editor share one search field.
Type words from a client, project or past description in any order. Exact
project names and prefixes come first in the project results. Click a result
or use the arrow keys and Enter. A clock marks a previous description or pin
and fills in both fields. A folder changes just the project.

To keep a description while searching, click **Choose project** or the
current project name. Escape cancels that search. You can start without
a project and assign one before stopping. Offline search uses work saved on
the device. Project merges offer only eligible source projects.

On **Receipts**, scroll inside a group to see older purchases or scroll
down the board to see more groups. **View all**, **All receipts** and the
receipt list on a group's details page load more rows as you scroll.
Store, group and date filters carry over. Counts and currency totals cover
the entire filtered result. You can also follow the **Load more** link.

Drag a receipt to another group or move an item or container onto another
container. Drop inventory on **All locations** to unassign it. On a phone,
open the record and change the corresponding group or container field. Use
**Browse** to open a large container on its own page.

Places and tracks start on a private grid. **Show street map** requests
the visible tiles from OpenStreetMap. These requests reveal the map area
and your Pupler site's origin. The referrer excludes paths and query strings.

### Offline changes and recovery

Use the device status link for offline timer and shopping actions and to review,
download or discard pending changes. The device copy keeps up to 500 finished
entries, the running timer and up to 250 removed shopping items. It can also
retain up to 100 older entries and 100 older removed items opened on that
device. Weekly and monthly reports flag incomplete coverage.

The [device model](../flex/web/device-model.js) opts time entries, shopping
lists and shopping items into Monolith sync. It applies pending changes to a
copy of the confirmed snapshot. An offline list can have items before it has
a server ID. Confirmation replaces the temporary ID only in typed references
that have yet to be sent. A rejected edit and its dependents stay queued for
review and drop out of the preview. The timer and shopping queues can make
progress independently. If an edit conflicts with another device, review
the server version before discarding and reapplying your change. **Discard**
clears all remaining operations for this account, including blocked ones.

The service worker caches only the public shell. Account data, pending
operations and the exact first delivery request live in IndexedDB. Clearing
browser data loses unsynced work. A sign-out disables the active device
copy. Signing back into the same account can resume it. A different account
has a separate snapshot and queue. Existing version 1 browser records
upgrade in place.

Each successful [server operation](../flex/offline.flex) commits its change
and receipt in one FlexDB transaction. If a reply is lost, the device can
retry the original request across a process restart. The server checks the
actor, client, operation, original payload and current visibility before
returning a receipt. A deleted row yields only its ID and deletion flag.
The browser sends the known row version or a reference to a prior edit.
Updates advance the version even when the clock repeats a millisecond.
Older requests without a version cannot detect a concurrent edit that way.

Starting B while A runs closes A at B's start. The switch receipt saves
A's ID and the two version timestamps in `result.stopped` alongside the
new B record. An unsent edit of A based on its previous version takes
the saved stop version.
A replay uses that same version even after a restart. Another writer's
later edit to A still conflicts. Batch clients can set `base_operation_id`
to the switch operation's ID for either timer. A replay withholds the
stopped timer's metadata if the caller has lost access to it.

An edit already sent by an older client keeps its original request. If
that edit was rejected, download the pending changes and compare them
with the current timers before discarding and reapplying them. Check for
a pending stop as well as the failed edit.

Each sync session holds at most 10,000 receipts within a 32 MiB logical
budget. Each response may use up to 261,888 bytes plus a 256-byte allowance.
When a full-size slot no longer fits, the next session request rotates the
ledger atomically. An attempt from a retired session, including an unconfirmed
attempt from the older memory-only build, returns a conflict for review.
The device never silently assigns an attempted write a fresh session.

## Native MCP tools and permissions

Connect an MCP client to `http://localhost:5995/mcp` for local development.
The native server implements the 98 tools in Pupler `v0.1.8`. Use `tools/list`
for their input schemas and `get_account` to see your current permissions.
Existing connections keep their grants, limited by current account rules.
Edit them in **Connected apps** at
`/mcp/connections` or reconnect. Read and write permissions are independent.

| Area | Permissions | Behavior |
| --- | --- | --- |
| Products | `products:read`, `products:write` | Search before calling `create_product`. You can reuse its ID on a receipt, in inventory or on a shopping list. Inline receipt product creation also requires write access. |
| Shopping and todos | `shopping_lists:read`, `shopping_lists:write`, `todos:read`, `todos:write` | Only members can see a list. A [list role](access.md#sharing-lists-and-inviting-users) controls changes. |
| Time | `time:read`, `time:write` | Timers, entries, shortcuts and reports default to the connected account, including for administrators. |
| Team time | `time:read_all`, `time:write_all` | Only administrators can grant these. Both start unchecked on the consent page. Demotion removes team access immediately. |
| Projects and clients | `projects:read`, `projects:write`, `clients:read`, `clients:write` | These records are shared. Permission to see time does not grant access to project or client names. |

Use `list_todos` for open tasks. Set `status` to `done`, `archived` or `all`
to include other states. Due date filters include both endpoints and compare
instants across UTC offsets. Archive a task with `update_todo` to keep its
history. Deleting a list removes its tasks.

For receipt totals, an explicit `line_total` takes precedence. Otherwise
the native server multiplies quantity and price at six input decimal places
and rounds once to the currency precision. Half ties round away from zero.
For example, 0.419 kg at €2.4463/kg costs €1.02. The corresponding negative
line cancels that amount. Spending and product-cost reports retain the exact
product and the five-digit currency conversion through aggregation. They
round each displayed item and group separately, so a group of sub-cent
purchases can have a nonzero total even if each item displays as zero.

Check `get_running_timer` before starting work. Use `switch_timer` for an
atomic stop and start. Send `expected_updated_at` from the last read to
reject stale edits. `bulk_update_time_entries` accepts up to 100 updates and
rolls back the entire request on failure. Specify `user_id` for another user
or `null` for unassigned time. Team searches and reports accept
`all_users: true` in place of `user_id`.

For calendar reports pass an IANA `timezone` such as `Europe/Helsinki`.
The default is UTC. The native server uses the host's zoneinfo rules.
If the previous system used different zoneinfo data, a local date can resolve to a
different UTC offset. The start is inclusive and the end exclusive. Reports
clip work to those bounds and use complete local days for averages. Daily
reports include empty days and return up to 31 days per page. Pass
`next_cursor` as `cursor` to continue. Gap and overlap checks work on one
user at a time and use `next_offset`. Narrow the period or filter by project
or client for reports exceeding 2,000 project groups or interval scans
exceeding 50,000 entries.

Time entries, summaries and comparisons accumulate integer milliseconds.
Response fields such as `duration_seconds`, `total_seconds` and
`difference_seconds` can contain up to three fractional digits. Whole
seconds still serialize as integers. To enter a fractional duration, supply
`ended_at` with milliseconds. The `duration_seconds` input takes whole seconds.

Pass `next_before_id` as `before_id` for MCP collection pages. REST history
cursors carry both the signed instant and the last returned ID. Keep the
filters and sort order fixed. Concurrent edits can change the matching set
between requests.

Use `preview_project_merge` before `merge_projects`. The preview covers
only time you can read. Moving another user's time or unassigned time
requires `time:write_all`. `merge_clients` requires both client and project
write access. Merges archive the source by default. Shortcuts and import
links can prevent deletion even when all time has moved.

### OAuth lifetimes and grant changes

The native server requires [authorization code with S256 PKCE](https://www.rfc-editor.org/rfc/rfc7636.html#section-4.6).
Consent requests last ten minutes. Approval issues a single-use code for
five minutes. Access tokens and pending upload links last fifteen minutes.
Refresh tokens [rotate on use](https://www.rfc-editor.org/rfc/rfc9700.html#section-4.14.2)
and keep the original 30-day deadline. Replaying a used, unexpired refresh
token with the correct client and resource revokes the connection, including
its access tokens and pending uploads.

A client that registers with only `authorization_code` in
[`grant_types`](https://www.rfc-editor.org/rfc/rfc7591.html#section-2)
receives no refresh token. Pupler continues to advertise and enable both
grant types when registration omits the field. The native server adds
`oauth_client_modes` to FlexDB on open. Earlier native registrations and
imported clients have no stored choice and retain the previous default.
To enforce code-only access for one of those clients, revoke its old
connection and register a new client with just `authorization_code`.

The signed-in owner can change a connection's permissions or revoke it.
The next MCP request uses the current grant and current account role.
An optional `scope` on refresh must be a nonempty subset of those permissions.
The response reports the full effective grant. To narrow access, edit the
connection in **Connected apps**. Demotion masks team time scopes while
the account is a regular user. Remove those scopes from the grant to keep
them disabled after a later promotion.

## Configuration and CLI

The executables read exported environment variables directly. The server
rejects the obsolete `DB_PATH` option. Use `DATA_PATH` to set its data directory.

| Variable | Use |
| --- | --- |
| `DATA_PATH` | Existing directory containing `pupler.flexdb`. Defaults to the working directory. |
| `PORT` | HTTP port. Defaults to 5995. |
| `BIND_ADDRESS` | IPv4 listener address. Defaults to loopback. |
| `PUPLER_VERSION` | Version string set by the packaged launcher and container. |
| `PUBLIC_ORIGIN` | Stable HTTPS origin for a reverse proxy, OAuth URLs, invitations, Secure cookies and passkeys. HTTP is accepted only on loopback. |
| `TRUSTED_PROXY_IPS` | Comma-separated proxy IP addresses trusted for forwarded client IPs in rate limits. Leave unset for direct access. |
| `TZ` | Server default time zone. Browsers supply their own zone for local report periods. |
| `PUPLER_ENCRYPTION_KEY` | Base64-encoded 32-byte key for Clockify credentials. Reuse the original key when testing imported credentials. |
| `PUPLER_FLEX_JOBS=1` | Opt into automatic scheduling and processing existing jobs with the configured key. Leave unset for an isolated trial. |
| `PUPLER_DISABLE_JOB_WORKER=true` | Disable manual and scheduled jobs. |
| `PUPLER_CLOCKIFY_FULL_HISTORY_START` | Override the start of full-history Clockify imports. |

Manual runs can contact the configured provider when a key is available. Use a
test provider and keep automatic jobs off while comparing instances.

The native CLI defaults to `http://127.0.0.1:5995`. Use `PUPLER_BASE_URL` or
`--base-url` to override it. Supply a personal key in `PUPLER_API_KEY` or
set `PUPLER_USERNAME` and `PUPLER_PASSWORD` for a temporary login. The saved URL
uses `$XDG_CONFIG_HOME/pupler/flex.json` or `~/.config/pupler/flex.json` unless
`PUPLER_CONFIG_PATH` is set.

```sh
./dist/pupler-cli --help
./dist/pupler-cli --json projects list
./dist/pupler-cli time-report list --range all
./dist/pupler-cli receipt-items list --receipt-id 1
```

## Verification and limits

The verification command runs the SDK proofs followed by Pupler's permission,
workflow and calculation proofs. It uses the local compiler and a private
temporary directory. It needs neither a database nor a running server.

```sh
./flex/build.sh verify
```

Both gates use `flexscript verify --no-trusted`. The SDK gate checks the
production modules against `tests/web-services/proofs/` in the SDK checkout.
Pupler's [policy contracts](../flex/proofs/permissions.flex) and
[combined decisions](../flex/proofs/flows.flex) use the
[same policy functions](../flex/policy.flex) as the server. The gates also
check that every declared root was verified and every function in the
selected production modules was reached.

| Scope | Verified roots | Production functions reached in the selected modules | Mutations rejected by replay |
| --- | ---: | ---: | ---: |
| Flexscript SDK outside sync | 108 | 99 | 43 |
| Monolith sync | 28 | 22 | 37 |
| Pupler permissions and workflows | 32 | 22 | 22 |
| Pupler inventory, receipts, spending, time, retries and paging | 50 | 37 | 37 |

Roots include specification helpers. A single root may check several
production functions, and several roots can cover different properties of
one function. These counts apply to the modules named in the verification
scripts. They do not measure coverage across the entire application.

- Login sessions, API keys and administrator-only operations have separate rules.
  A matched challenge is consumed once. Rate checks update only the selected
  counter, leaving it untouched on failure.
- An update offer requires a newer release and a check less than five minutes
  old. Starting an update requires an enabled, idle service, an admin browser
  session, the same origin and a matching confirmation. The proofs cover
  decisions on those inputs. The integration tests exercise the HTTP and
  service scripts.
- Issued codes cannot return to pending consent. Consumed requests cannot
  issue another code or token. Rotation preserves the refresh deadline.
  Given a readable span, the PKCE scan terminates in bounds, finds the
  first invalid byte and accepts only the required lengths and alphabets.
- A grant cannot exceed the offer, approved selection or current role.
  Read and write stay independent. Removing scopes or demoting a user cannot
  enable a denied operation. Team time requires an administrator and the
  matching permission. For a valid registration, the SDK alternatives agree
  with Pupler's audience-specific permission calculation.
- Monolith stores and reads the request identity and scopes against the same
  route table. Only a successful guard can select the registered handler.
  Private lists require the matching actor, list, minimum role and account
  permission. Contributor toggles require a single active-state change.
  Account grants cannot give a non-admin team time. Delegated permissions
  equal the intersection of valid grants and current account access after
  the team check. Additional decisions check location ownership and moving
  someone else's time. Pending images can only be claimed by the original grant.
- Offline replay requires the original account and client. A non-admin
  reading a cached time entry must own both versions.
- SDK contracts also cover HTTP framing and receive budgets, Monolith request
  decisions, encodings, calendar arithmetic, clipping and interval page writes.

### Business rules

| Area | Checked property | Scope |
| --- | --- | --- |
| [Inventory](../flex/proofs/amounts.flex) | Partial consumption leaves exactly the difference. Full consumption retains the stored quantity and prevents a second spend. | Restore a partial use by adding back the amount used. Clear the consumed flag to undo a full use. Quantities use millionths. |
| [Receipts](../flex/proofs/amounts.flex) | Opposite prices cancel. A line rounds at the midpoint for currencies with 0, 2, 3 or 4 decimal places. | The compiler checks the sign and rounding steps, cent error and bounded families of complete products. The integer models check the product decomposition, overflow guard and rounding error over the full supported magnitudes. |
| [Spending](../flex/proofs/costs.flex) | Amounts and their credits cancel before display. Fractional carries, borrowing and conversion preserve the value. | The compiler checks the two-word representation, concrete weighted examples, overflow and half-cent boundaries. The models check addition of signed amounts, both exchange rates and the rounding of totals and averages. |
| [Time](../flex/proofs/intervals.flex) | The importer and REST date check accept the entire signed calendar range. A time entry crossing 1970 keeps its duration. Only an interior split is legal. | The compiler checks the date bounds, interval order and clipping, including all split points of the 8.064-second regression. The models check timezone adjustment, negative remainders, splits and report windows. Totals must fit the safe integer range in milliseconds. |
| [Offline sync](../flex/proofs/retries.flex) | A committed operation cannot apply twice under its original session and operation ID. A switch advances the stopped timer's version. An edit using that version succeeds only while it is current. | The proofs check typed references, version decisions, receipt bounds and staging. The models assume serialized writers, accurate lookup, atomic recovery and distinct session IDs. Restarts preserve the session. |
| [Pagination](../flex/proofs/paging.flex) | Each matching rank belongs to exactly one page. A full page continues only when there is another match. | The compiler checks filtering by cursor, skip and emit steps, saved keys, offset bounds and daily continuation. The model assumes a stable ordered sequence with unique IDs. It checks all supported millisecond timestamps through the Julian cursor conversion. |

### Native model verification

Both `verify` and `test` always run the 15 [Pupler models](../flex/proofs/invariants.smt2)
and nine SDK sync models. To check just those 24 claims, use either command.

```sh
./flex/build.sh verify-models --native-only
Z3=/path/to/z3 ./flex/build.sh verify-models --z3
```

The local compiler reads the same SMT-LIB files as Z3. It first finds and
replays a concrete starting state, then proves the negated property impossible.
It uses exact integers for products and division, including intermediate values
wider than 64 bits. The sync models use symbolic maps for queues and projections.
These claims supplement the 218 source proof roots above. Ordinary Flexscript
arithmetic keeps its machine-word behavior. A model only establishes the stated
property under its assumptions, including atomic recovery and serialized writers.

The runner makes 25 deliberate errors in temporary copies, covering every
claim. Each error must produce a replayable counterexample for its target
while the other claims still pass. Examples include a missing receipt, a
wrong sync group, admitting a request to a full queue, a skipped page and
rounding down at a tie. Timer switching has two checks, one for a missing
stop revision and one for a replay that overwrites a newer edit.

By default the scripts also cross-check the original files and every concrete
failure with Z3 when it is on `PATH` or configured through `Z3`. Use `--z3`
to require this check, or `--native-only` to skip it. The same choice for
the full suite is `Z3=z3` or `FLEXSCRIPT_MODELS_NATIVE_ONLY=1`. An unproved
claim, inconsistent premises, missing model, failed replay or disagreement
fails the gate. If an older local compiler rejects the model command, rerun
`./flex/setup.sh` with the updated SDK checkout.

### Independent checks and limitations

The schema expander cannot parse loop contracts. SDK verification enables
the `//%` clauses on temporary copies of the credential and permission scans.
Arbitrary observed positions characterize every element before each cursor.
The [verification script](../flex/proofs/check.sh) and the SDK gate require
each deliberate mutation to produce a replayed counterexample. A parse
error, a solver timeout or an unrelated failure cannot satisfy a control.

Separate native checks exercise 1,893,376 credential byte and position cases,
3,652,059 supported calendar days and 6,291,457 Base64url input sizes.
The [native executable](../flex/proofs/native.flex) round-trips all 262,144
Pupler scope sets for both roles and audiences. It also checks two million
signed cent remainders for both receipt and spending calculations with
four-place inputs, 4,000 ISO millisecond round trips at the calendar
boundaries and on both sides of 1970, two Julian cursor instants per
supported calendar day, 18,432 traversals of eight filtered rows with tied
timestamps and sparse IDs, and all 10,000 offline receipt slots.

The proofs depend on the stated buffer bounds, parsed inputs, lookup results,
comparisons and recorded state transitions. Route registration, path matching
and native callback execution are exercised by tests. The proofs do not cover the entire
parser, database writes, cryptographic primitives, foreign library calls,
timezone data, clock, socket I/O or compiler correctness. The FlexDB schema
extension cannot be verified as a whole by this compiler.

Run `python3 flexscript/scripts/test-web.py` to exercise the SDK examples,
loopback transport, both real receipt limits and interrupted transactions.
Pupler's
[HTTP permission tests](../test/permissions.flex) check the 98 tools
against an independent permission list. They stop authorized probes at
argument validation. Separate functional tests run the operations.
[Native OAuth tests](../test/oauth.flex) exercise real token exchange,
expiry and restart using temporary FlexDB copies. The [offline tests](../test/device-store.flex) connect the
Monolith queue to a real native server using Chromium’s IndexedDB implementation.
They cover a dropped reply followed by a killed process, version 1 queues,
account switches, concurrent tabs with and without a lock, and discarding a
conflict. Timer tests include switches followed by edits and stops, clock
rollback, reassignment, and a competing write between delivery and replay.
Migration tests import signed timestamps, edit the result and restart.
Shell checks run the packaged worker against a cache test double.
These tests exercise integration boundaries outside the formal proofs.

With Chromium or Chrome installed, run `./flex/build.sh test`.
This runs the proof checks, builds all binaries
and exercises isolated native databases, migration and recovery, account
permissions, reports, offline sync, Puplerbar, the CLI, MCP and a local
Clockify fixture. See [testing](testing.md) for focused commands.

The native schema lives in [schema.flex](../flex/schema.flex). The importer
checks source tables and columns against it. [tools.json](../flex/mcp/tools.json)
is the embedded MCP catalog. The HTTP tests compare `tools/list` to this
file and check each tool's permissions.

For [installed systemd user services](../service/README.md#update-and-back-up),
an admin browser session can use `GET /api/update?check=1` to start a release
check and `GET /api/update` to read progress. A newer stable version returns
a confirmation bound to that check and session. The same-origin
`POST /api/update` takes the confirmation in `X-Pupler-CSRF` and accepts no
release or download parameters. It returns 202 while the separate updater
handles the restart. Other deployments report `supported: false`.

API collections generally default to 200 rows and accept `limit` up to 500
and `offset` for paging.
Use narrower date ranges for reports that exceed the 8 MiB JSON response
limit. The transport accepts HTTP/1.x requests with a known body length,
serves one request at a time and relies on a proxy for public HTTPS.
