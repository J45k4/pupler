# Pupler systemd user service

Use a Linux x86-64 account with a systemd user manager. The release needs
glibc, a C.UTF-8 locale, tzdata, CA certificates, OpenSSL 3, libsodium and
libfido2 1.15 or newer with CBOR support for passkeys. The importer requires
libsqlite3. The installer uses Bash, curl,
tar, sha256sum and flock.

## Install

If you have SQLite data, stop the previous service, back up the data and
[complete migration](../docs/deployment.md#migrate-an-existing-installation)
before installing. A new service defaults to `~/.pupler/data` and
`127.0.0.1:5995`. Set `PUPLER_DATA_DIR` to the existing migrated directory.

From a checkout, package and install the local native archive with

```sh
./scripts/build-release.sh
PUPLER_RELEASE_ARCHIVE="$PWD/dist/assets/pupler-linux-x64.tar.gz" ./service/install.sh
```

For a published release, run `./service/install.sh` without the archive variable.
Use `PUPLER_RELEASE_VERSION` for a specific tag. The installer verifies the
archive hash, checks the file list and rejects incompatible releases. A local
archive needs its adjacent `.sha256` file. Use `--no-start` to leave the service
stopped without enabling it. Otherwise the installer starts and checks the
service, then enables it at login. To start at boot, configure systemd user
lingering for the service account.

Complete first-admin setup privately at [localhost:5995](http://localhost:5995).
For a default migration, use an existing account, issue new API keys and
reconnect OAuth clients. For a cutover at the original origin, you can
[retain credentials](../docs/deployment.md#retain-credentials-on-the-same-service).

## Configuration

- `PUPLER_INSTALL_DIR` defaults to `~/.pupler`. The installer saves
  `PUPLER_SERVICE_NAME`, `PUPLER_DATA_DIR`, `PUPLER_PORT` and
  `PUPLER_BIND_ADDRESS` in its private `.env` file. Use absolute paths without spaces.
- Optional server variables such as `PUBLIC_ORIGIN`, `TRUSTED_PROXY_IPS`,
  `PUPLER_ENCRYPTION_KEY` and `PUPLER_FLEX_JOBS` belong in
  `~/.pupler/server.env`. Use mode 0600 and restart the service after changes.
  Keep data, port and bind settings in the installation configuration.
- The active directory is `current`, a symlink into `releases/`. The installed
  unit runs `current/run.sh serve`. Check status and logs with
  `systemctl --user status pupler` and `journalctl --user -u pupler`.

## Update and back up

On a stable release installed as a systemd user service, sign in as an
administrator and open **Account settings → Account → Software updates**.
Choose **Check for updates** to check the configured GitHub repository.
When a newer stable release is available, choose **Update now** and confirm
the version within five minutes. If the latest release changes, check again.

Pupler starts a separate `systemd-run --user` unit so you can close the page.
It verifies the release, stops the service for a cold backup, switches the
`current` symlink, restarts Pupler and checks its health. The page reconnects
after the restart. If the update fails, inspect `~/.pupler/update.log` and
`journalctl --user -u pupler`. Previous releases and backups are retained.

Set `PUPLER_WEB_UPDATES=0` in `~/.pupler/server.env` and restart the service
to disable the controls. Source checkouts, local builds tagged `local-…`,
standalone archives and containers use their deployment tools.

For an existing v0.2.0 user service, use the terminal updater once to install
a release with these controls. The original user unit can stay in place.
Manual backup and update commands remain available.

```sh
~/.pupler/backup.sh
~/.pupler/update.sh
```

The updater accepts the same release variables and `--no-start`. It takes a
verified backup before switching releases. Use the terminal for a specific
tag or a local archive.
Manual backups restart a previously running service after the snapshot is safe.
Protect backups since they include settings and any saved secrets.

Each `pupler-flexdb-*.tar.gz` contains `data/pupler.flexdb` with attachments,
`settings/install.env`, the unit, any `server.env` file, a version and a manifest.
The default directory is `$PUPLER_DATA_DIR/backups`. Configure an absolute
`PUPLER_BACKUP_DIR` and `PUPLER_BACKUP_KEEP` if needed. The default is 14
native archives. Zero disables pruning. Older SQLite archives remain untouched.

To restore, extract the archive to a private, empty directory. Use
`~/.pupler/current/run.sh backup SOURCE NEW` to check and copy the restored
database. Start it on a separate port with jobs disabled, check login and
records, then stop both writers before changing the service's data path.
Preserve the previous version, database and encryption key until verified.

`~/.pupler/current/service/uninstall.sh` removes the user unit and keeps the
installation and data. `--purge` deletes the installation directory including
any data and backups stored inside it. External data directories remain.
