# Pupler in Flexscript

This development build runs one native Linux process. Flexscript handles the
HTTP API, Monolith renders the signed-in pages, and FlexDB stores both records
and pictures. Bun and SQLite remain the default for the existing application.
The two servers have separate databases, cookies, browser storage and CLI
configuration. Changes made in one database never sync to the other.

## Run locally

From the Pupler repository root, use the local checkout in `./flexscript/`.
It is ignored by Git and Docker. Its compiler and libraries are used together.

```sh
./flex/setup.sh
./flex/build.sh run
```

Open [localhost:5996](http://localhost:5996) and create the first administrator.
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
  libfido2 with CBOR support. Only the SQLite importer needs libsqlite3.
- Setup clones the revision in [flexscript.lock](../flexscript.lock) if the
  directory is absent. Set `FLEXSCRIPT_REPOSITORY` to a local clone to bootstrap
  offline. Setup preserves an existing checkout and reports revision differences.
- Setup needs a working Flexscript seed compiler. It first looks in the local
  checkout, then on PATH. Set `FLEXSCRIPT_COMPILER` to supply a specific binary.
  If the seed predates compiler annotations, `./flex/setup.sh --upgrade-seed`
  upgrades a temporary copy. Setup compares two consecutive self-builds before
  installing the compiler at `./flexscript/build/flexscript`. Clear the override
  afterwards to use that binary for application builds.
- Building uses a POSIX shell and GNU coreutils. `./flex/build.sh build` writes
  `dist/pupler-flex`, `dist/pupler-cli-flex` and `dist/pupler-import`. The built
  server embeds its CSS, JavaScript, offline shell, icon and MCP tool schema. It
  can run from a directory without source files or a Bun installation.

For source development the entry point [pupler.flex](../pupler.flex) loads
assets from the repository. Restart after changing assets.

```sh
FLEXSCRIPT_LIB="$PWD/flexscript/libs" ./flexscript/build/flexscript run pupler.flex 5996 pupler.flexdb
```

## Try a copy of existing data

Use a **consistent backup** from the current Bun schema and its matching
`files/` tree. Use the existing [backup procedure](deployment.md) to include
committed WAL data. A copy of just the open SQLite file can miss recent changes.
Keep the original backup. The native importer opens SQLite read-only and writes
to a new destination. It never runs Bun migrations or switches either service.

```sh
./flex/build.sh import /path/to/backup/pupler.db ./trial.flexdb /path/to/backup/files
./dist/pupler-flex 5996 ./trial.flexdb
```

The optional third argument defaults to `files` beside the SQLite file. The
importer checks SQLite integrity, foreign keys, tables and columns. It imports
IDs, sequence high water marks, relations, password hashes, passkeys, encrypted
integration settings and file data. Attachment paths must stay inside the files
tree without symlinks. The size limit for imported files is 64 MiB each.
The importer reopens the temporary FlexDB, checks its integrity, ID sequences
and attachment sizes, then publishes it without replacing an existing path.
An interrupted import can leave a private `.import-<pid>` file.

Sign in again after import. User sessions, invitations, personal API keys, OAuth
authorization requests and tokens, and unfinished MCP uploads are excluded.
Issue new keys and reconnect clients to the trial origin. Passkeys remain bound
to the relying-party domain on which they were enrolled. A passkey-only account
for another domain will need a suitable invitation or password before local use.
Pending changes in a Bun browser profile stay in that profile. Sync them before
taking the backup if they need to be included.

### Back up and restore FlexDB

Stop the native process first. The backup command takes a shared lock, copies
the complete database and checks the private copy before publishing. Both
arguments must refer to different paths and the destination must be new.

```sh
./dist/pupler-flex --backup ./trial.flexdb ./trial-backup.flexdb
./dist/pupler-flex --backup ./trial-backup.flexdb ./restored.flexdb
./dist/pupler-flex 5996 ./restored.flexdb
```

A native backup includes pictures **and all authentication records**, including
active sessions. Protect it accordingly. Keep the Clockify encryption key in a
separate secure location. Restoring to a new path leaves the original intact.
To return to Bun, stop the native process and use the original Bun database.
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

Drag a receipt to another group or move an item or container onto another
container. Drop inventory on **All locations** to unassign it. On a phone,
open the record and change the corresponding group or container field. Use
**Browse** to open a large container on its own page.

Use the device status link for offline timer and shopping actions and to review,
download or discard pending changes. The device copy keeps up to 500 finished
entries, the running timer and up to 250 removed shopping items. It can also
retain up to 100 older entries and 100 older removed items opened on that
device. Weekly and monthly reports flag incomplete coverage. The service
worker caches the application shell. Account
data and queued operations use IndexedDB. Like Bun, the server remembers up to
10,000 operation receipts or 32 MiB in memory. An attempted operation with no
confirmation after a restart requires review. Clearing browser data loses
unsynced work.

## Configuration and CLI

The native executables read exported environment variables directly. They do
not load the Bun `.env` file or use its `DB_PATH`.

| Variable | Use |
| --- | --- |
| `PUBLIC_ORIGIN` | Stable HTTPS origin for a reverse proxy, OAuth URLs, invitations, Secure cookies and passkeys. HTTP is accepted only on loopback. |
| `TRUSTED_PROXY_IPS` | Comma-separated proxy IP addresses trusted for forwarded client IPs in rate limits. Leave unset for direct access. |
| `TZ` | Server default time zone. Browsers supply their own zone for local report periods. |
| `PUPLER_ENCRYPTION_KEY` | Base64-encoded 32-byte key for Clockify credentials. Reuse the original key when testing imported credentials. |
| `PUPLER_FLEX_JOBS=1` | Opt into automatic scheduling and processing existing jobs with the configured key. Leave unset for an isolated trial. |
| `PUPLER_DISABLE_JOB_WORKER=true` | Disable manual and scheduled jobs. |
| `PUPLER_CLOCKIFY_FULL_HISTORY_START` | Override the start of full-history Clockify imports. |

Manual runs can contact the configured provider when a key is available. Use a
test provider and keep automatic jobs off while comparing instances.

The native CLI defaults to `http://127.0.0.1:5996`. Use `PUPLER_BASE_URL` or
`--base-url` to override it. Supply a personal key in `PUPLER_API_KEY` or
set `PUPLER_USERNAME` and `PUPLER_PASSWORD` for a temporary login. The saved URL
uses `$XDG_CONFIG_HOME/pupler/flex.json` or `~/.config/pupler/flex.json` unless
`PUPLER_CONFIG_PATH` is set.

```sh
./dist/pupler-cli-flex --help
./dist/pupler-cli-flex --json projects list
./dist/pupler-cli-flex time-report list --range all
./dist/pupler-cli-flex receipt-items list --receipt-id 1
```

## Verification and limits

Run `bun install --frozen-lockfile` for test dependencies, then run
`./flex/build.sh test`. This builds all binaries and exercises isolated native
databases, migration and recovery, account permissions, reports, offline sync,
MCP and a local Clockify fixture. Shared tests import a freshly migrated
SQLite fixture and exercise the native server over HTTP with both CLIs and
the MCP SDK. Run `bun test ./test` separately for the existing Bun application.
Browser layout and interaction checks are manual.

The native schema lives in [schema.flex](../flex/schema.flex). The importer
checks the source tables and columns against it. When the MCP tools change,
run `bun flex/mcp/catalog.ts` to capture the Bun tool definitions in an
isolated test database. Review [tools.json](../flex/mcp/tools.json), update
the corresponding handlers, then rebuild and run the tests.

This is a development build. The release installer, Docker entry point, update
service and production data paths still belong to Bun. The native update
endpoint reports updates as unsupported. API collections generally default to
200 rows and accept `limit` up to 500 and `offset` for paging. Use narrower date
ranges for reports that exceed the 8 MiB JSON response limit. The current native
transport accepts HTTP/1.x requests with a known body length, serves one request
at a time and relies on a local proxy for public HTTPS.
