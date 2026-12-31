# Deploy Pupler

Pupler serves Monolith pages, the API and MCP from one Linux x86-64 process.
The live store is `$DATA_PATH/pupler.flexdb`, including uploads and offline
receipts. Run one writer per file. Keep the data directory private and keep
backups on a separate disk or backup service.

When upgrading an older FlexDB store or starting a SQLite import, review
[account permissions](access.md#changes-and-upgrades) before opening access.
Existing non-admins keep their earlier permissions under **Legacy**, and
existing list editors retain sharing rights as Managers. Earlier releases
do not enforce the new restrictions. Keep a pre-upgrade backup and review
access again before reverting to an older release.

## Migrate an existing installation

For a host without a checkout, see [the standalone importer](#convert-on-a-separate-server).

1. Sync pending browser changes on every device. Verify that an administrator
   can sign in with a password or a passkey for the target domain. Keep the
   existing `PUPLER_ENCRYPTION_KEY` for encrypted integrations.
2. Stop the old service, workers and all other writers. Preserve the old
   release, settings, database and matching `files/` directory. Include SQLite
   WAL data in your snapshot. Copying an open `pupler.db` by itself can lose writes.
3. Rehearse on a copy. Use the same steps on a final snapshot after all changes
   are frozen. The commands below assume the SQLite command line tool is available,
   the source paths are correct and both backup and destination are new.

```sh
umask 077
old=/srv/pupler
snapshot=/srv/backup/pupler-before-flexdb
data=/srv/pupler-native
mkdir -m 700 "$snapshot" "$data"
sqlite3 -readonly "$old/pupler.db" ".backup '$snapshot/pupler.db'"
if [ -d "$old/files" ]; then cp -a "$old/files" "$snapshot/"; fi
./run.sh import "$snapshot/pupler.db" "$data/pupler.flexdb" "$snapshot/files"
DATA_PATH="$data" PUPLER_DISABLE_JOB_WORKER=true ./run.sh
```

For an already backed-up directory containing `pupler.db` and its `files/`,
`DATA_PATH=/path/to/data ./run.sh migrate` writes `pupler.flexdb` alongside
them. The importer opens SQLite read-only and refuses to replace a destination.
It checks the schema, foreign keys, ID sequences and attachment sizes, then
reopens the new store before publishing it. Use the final supported SQLite
schema. A schema mismatch, bad file or missing attachment stops the import.

4. Compare record counts, timers, receipt totals and attachments. Check the
   original public origin and the administrator account before opening access.
   Stop the trial and point the service at the verified destination directory.
5. With a default import, sign in again, create replacement personal API keys
   and reconnect OAuth clients. Password hashes, passkeys, clients and grants
   transfer. Passkeys remain bound to their original relying-party domain.
   Restore the original integration key before enabling jobs.

### Retain credentials on the same service

For a final cutover at the original public origin, stop all writers, take a fresh
backup and use the following import command in place of the default import above.

```sh
./run.sh import --same-instance "$snapshot/pupler.db" "$data/pupler.flexdb" "$snapshot/files"
```

This also copies personal API key hashes, sessions and OAuth access and refresh
token hashes with their existing expiration, usage and revocation state. Only use
this option for the original service. A second deployment with these records could
accept the same credentials. Both modes exclude pending invitations, OAuth
authorization requests and codes, and unfinished upload URLs.

Keep the same `PUBLIC_ORIGIN` and `PUPLER_ENCRYPTION_KEY`. Pupler uses
`pupler_session` for browser sessions, including those retained from v0.1.8.
Browsers with a valid `pupler_flex_session` from v0.2.0 or v0.2.1 switch
automatically without extending the session. No cookie setting is needed.

For the user service, put the origin and key in the private `~/.pupler/server.env`
or retain existing systemd drop-ins. The installer replaces the main unit.
Enable scheduled imports with `PUPLER_FLEX_JOBS=1` if they were in use.

### Rollback

Rollback to the previous version requires its original SQLite database, files
and configuration. FlexDB writes do not flow back to SQLite. If users have
already made changes after the switch, preserve the current FlexDB and reconcile
those changes before restarting an older installation.

### Convert on a separate server

Build the [Flexscript importer](../flex/import.flex) with
`./flex/build.sh converter`. Copy just `dist/pupler-import` to the Linux x86-64
server. It runs offline with glibc, the C.UTF-8 locale and `libsqlite3.so.0`.
It requires no shell, compiler or SQLite command-line tool and leaves service
activation to you.

Sync devices, stop all writers and back up SQLite (including its WAL) and
`files/`. Run the following as the service user. If the installation uses a
custom directory, use the `PUPLER_DATA_DIR` saved in `~/.pupler/.env`.

```sh
./pupler-import "$HOME/.pupler/data/pupler.db"
```

By default the importer reads `files/` beside the SQLite file and writes a new
`pupler.flexdb` there. It refuses to overwrite an existing destination.
To keep the output separate or use another attachment directory, supply both
paths explicitly. The destination directory must already exist.

```sh
./pupler-import /backup/pupler.db /srv/pupler-native/pupler.flexdb /backup/files
```

After checking the result, set the **native** service's `DATA_PATH` to the
directory containing `pupler.flexdb`. The [user installer](../service/README.md)
calls that directory `PUPLER_DATA_DIR`. The old SQLite server cannot use FlexDB.

## Native release

The [development guide](development.md) lists runtime libraries and compiler
setup. To build a local package from a Git checkout, run

```sh
./flex/setup.sh
./scripts/build-release.sh
(cd dist/assets && sha256sum --check pupler-linux-x64.tar.gz.sha256)
DATA_PATH=/srv/pupler-native ./dist/release/run.sh
```

The same archive works with the [systemd user installer](../service/README.md).
It contains `pupler-server`, `pupler-cli`, `pupler-import`, `VERSION`, `run.sh`
and the user-service scripts. To use a downloaded release, verify its checksum
and extract it into a new directory. Keep data outside release directories.

Administrators of the installed user service can check for stable releases
and apply them from **Account settings → Software updates**. See the
[update and backup instructions](../service/README.md#update-and-back-up)
for the one-time upgrade from v0.2.0, configuration and logs.

## Docker

Build locally or use an image published from the native workflow. A Docker
named volume uses the image's UID and GID 10001. The image listens on all
container interfaces. Publish the host port on loopback. Keep the external and
internal ports equal, or set `PUBLIC_ORIGIN` to the browser's exact origin.

```sh
docker build --build-arg version="$(git rev-parse --short HEAD)" -t pupler:local .
docker volume create pupler-data
docker run -d --name pupler -p 127.0.0.1:5995:5995 -v pupler-data:/data pupler:local
curl --fail http://127.0.0.1:5995/health
```

Use a fresh volume only for a new instance. For existing data, mount the
verified directory at `/data`. With a bind mount, ensure the container user
can read and write the directory and database. Rootless Docker remaps numeric
UIDs. A directory owned by the daemon's host user usually appears as UID 0
inside a rootless container. Prefer a named volume or prepare a **new** private
directory with the mapped owner. Keep the original backup untouched.

For a new Compose deployment with a rootful daemon, create `deploy/data` as a
private directory writable by the selected user and put the following settings
in `deploy/.env`. Choose the actual numeric UID and GID that own the directory.

```ini
PUPLER_IMAGE=pupler:local
PUPLER_UID=1000
PUPLER_GID=1000
PUPLER_PORT=5995
PUPLER_BIND_ADDRESS=127.0.0.1
```

```sh
docker compose -f deploy/compose.yaml up -d --wait
./deploy/backup.sh
PUPLER_PULL=0 ./deploy/update.sh
```

Use `PUPLER_DATA_DIR` for an absolute custom bind mount. Compose refuses to
create a missing data directory. With a published native image, use the
`jaska/pupler:flexscript` tag or pin an immutable digest and omit
`PUPLER_PULL=0`. The updater verifies the native image layout and requires a
successful cold backup. The system-wide Docker installer, `sudo ./deploy/install.sh`,
creates a new stack in `/opt/pupler` and a system unit. Keep optional environment
settings in the installed `.env` and restrict that file to its owner. Run
`backup.sh` and `update.sh` from that installation.

## Networking and credentials

The native server defaults to `BIND_ADDRESS=127.0.0.1`, `PORT=5995` and
`DATA_PATH=.`. Use an existing directory and remove obsolete `DB_PATH` settings.
Executables read exported variables directly. Complete first-admin setup
privately. Anyone who can reach an unclaimed instance can set up its first account.

For public access, terminate TLS at a reverse proxy. Set `PUBLIC_ORIGIN` to the
external HTTPS origin, preserve the public Host header and forward all paths,
including OAuth discovery, MCP, uploads and events. Buffer requests with a
known content length and disable buffering for event streams. Set
`TRUSTED_PROXY_IPS` only to connecting proxies that control forwarded addresses.
Use `PUPLER_FLEX_JOBS=1` to enable scheduled work after configuring the
integration key. See [server configuration](flexscript.md#configuration-and-cli).

## Back up and restore

Stop the writer before copying FlexDB. The native backup checks the source
lock, verifies the copy and refuses to overwrite a file. Use a new destination
for each backup and restore.

```sh
./run.sh backup /srv/pupler-native/pupler.flexdb /srv/backup/pupler-01.flexdb
mkdir -m 700 /srv/pupler-restore
./run.sh backup /srv/backup/pupler-01.flexdb /srv/pupler-restore/pupler.flexdb
PUPLER_DISABLE_JOB_WORKER=true DATA_PATH=/srv/pupler-restore PORT=5997 ./run.sh
```

For the named Docker volume, stop the container first. Mount a second private
destination volume for the backup.

```sh
docker stop pupler
docker volume create pupler-backup
docker run --rm -v pupler-data:/source:ro -v pupler-backup:/data pupler:local backup /source/pupler.flexdb /data/pupler-01.flexdb
docker start pupler
```

The Compose and systemd backup helpers resume a previously running service.
Their private archives contain `data/pupler.flexdb` and deployment settings.
Protect them as credentials. The default retention is 14 native archives.
Set `PUPLER_BACKUP_KEEP=0` to disable pruning or set `PUPLER_BACKUP_DIR` to
an absolute destination. Keep the encryption key separately, including when
a backup already contains a copy of the environment file.
