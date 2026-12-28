# Development

Pupler targets Linux x86-64 with glibc. Install Git, curl, a POSIX shell, GNU
coreutils, CA certificates, tzdata, libsodium, libfido2 1.15 or newer with CBOR
support, OpenSSL 3 and libsqlite3. Only the one-way importer and test fixtures
open SQLite databases. The container and native test jobs use Debian 13.

The compiler and Monolith libraries come from the Git-ignored `./flexscript`
checkout. On a clean checkout the setup script fetches [the pinned revision](../flexscript.lock)
and verifies the seed compiler's SHA-256 digest. If a local checkout already
exists, setup keeps its branch and files in place. See [Toolchain](flexscript.md#toolchain)
for offline setup and overrides.

```sh
./flex/setup.sh
./flex/build.sh build
DATA_PATH="$(mktemp -d)" ./dist/pupler-server
```

Open [localhost:5995](http://localhost:5995) and create the first administrator.
For normal use, `./run.sh` combines setup, build and launch. In a checkout it rebuilds
the native executables so changes to embedded assets are included. The distributed
launcher runs the packaged binaries directly. Run `./run.sh cli --help` to list
available resources.

The [entry point](../pupler.flex) imports the [server](../flex/server.flex).
The [route registry](../flex/routes.flex) and [resource definitions](../flex/model.flex)
drive the API. [Monolith pages](../flex/web/pages.flex) use the same permission checks.
The [storage schema](../flex/schema.flex) and [importer](../flex/import.flex) define
the database boundary. Keep `flex/mcp/tools.json` in sync with tool implementations
and permission tests.

Run `./flex/build.sh test` for [proofs and integration tests](testing.md). The
browser module tests use Chromium or Chrome in headless mode. Only the optional
[official MCP SDK check](testing.md#optional-official-mcp-sdk) needs Node and npm.

An extracted release needs the native runtime libraries. Web clients execute
the embedded browser scripts. The compiler and test dependencies stay on
the build host.
