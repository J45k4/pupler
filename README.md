# Pupler

Pupler manages time, projects, shopping, todos, inventory, recipes and receipts.
One native Flexscript process serves the HTTP API, MCP and Monolith pages.
FlexDB keeps records and uploaded files together.

## Start on Linux x86-64

From this checkout, run the following command and open [localhost:5995](http://localhost:5995).

```sh
./run.sh
```

The launcher builds with the Git-ignored `./flexscript` checkout. A fresh instance
creates `pupler.flexdb` in the working directory. Set `DATA_PATH` to choose another
existing directory. Complete first-admin setup on loopback before exposing the server.

**Existing SQLite installation** — Sync pending device changes, stop writers and
[back up and migrate the database](docs/deployment.md#migrate-an-existing-installation)
before starting the native service. The importer keeps the original database and files.
For an upgrade at the original origin, you can
[retain credentials](docs/deployment.md#retain-credentials-on-the-same-service).
A default import requires a new sign-in, replacement API keys and OAuth reconnection.

## Guides

- [Development](docs/development.md) and [Flexscript architecture](docs/flexscript.md)
- [Deployment, migration, backups and recovery](docs/deployment.md)
- [Linux user service](service/README.md)
- [CLI](docs/cli.md), [API keys and Puplerbar](docs/api-keys.md)
- [User access, invitations and list sharing](docs/access.md)
- [MCP tools and permissions](docs/mcp.md)
- [Offline changes and conflicts](docs/offline.md)
- [Tests and proofs](docs/testing.md) and [release checks](docs/deployment-readiness.md)
