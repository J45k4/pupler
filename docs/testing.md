# Testing Pupler

Use Linux x86-64 with the [native libraries](development.md), Bash, tar,
gzip and Chromium or Google Chrome. The Flexscript compiler and libraries
come from the Git-ignored `./flexscript` checkout.

```sh
./flex/setup.sh
./flex/build.sh test
```

This runs the SDK and application proofs, checks negative controls, builds
the server, importer and CLI, and runs all 265 cases with the
[Flexscript runner](../test/main.flex). Each case has a private working
directory, fresh processes and loopback ports. SQLite fixtures use the
[legacy schema](../test/fixtures/legacy.sql) and the real one-way importer.

The 29 browser module cases use a headless Chromium worker and an isolated
profile to exercise the JavaScript embedded in the server. They cover
calculations, timer search, cache policy, IndexedDB, Web Locks, tab coordination and
outbox recovery. Set `CHROME_BIN` to an absolute executable path if needed.
A missing browser fails these cases. No user browser profile is used.
Verify page layout and interaction manually.

## Focused regression tests

Use `./flex/build.sh test-integration` to rebuild and run without the proofs.
Pass `--filter` with a case-sensitive substring to select cases, `-v` to see
case names, `-x` to stop at the first failure or `--json` for a machine-readable
summary. An empty selection fails. The summary counts one process result per
case. The separate native check count includes fixture and transport checks.
After building the test runner once, use
`dist/pupler-tests` from the repository root to repeat tests on the same binaries.

```sh
./flex/build.sh test-integration -v --filter 'mcp-time /'
dist/pupler-tests --filter 'standalone SQLite converter'
dist/pupler-tests --filter 'Flexscript source importer'
dist/pupler-tests --filter 'session cookies'
dist/pupler-tests --filter 'passkeys /'
dist/pupler-tests --filter 'access /'
dist/pupler-tests --filter 'punisher /'
dist/pupler-tests --filter 'offline'
dist/pupler-tests --filter 'timer options'
dist/pupler-tests --filter 'Clockify'
dist/pupler-tests --filter 'release-service /'
./flex/build.sh verify
```

[Authorization tests](../test/authorization.flex) exercise credentials and
account isolation across both the original API contract and registered native
routes. [Account access tests](../test/access.flex) cover preset and custom
permissions, API keys, OAuth, list roles, invitation rollback, hidden relations,
location ownership, project merges, offline replay and upgrade behavior. The
[device model](../test/device-model.flex) also checks access changes while a
request is unconfirmed. [Permission tests](../test/permissions.flex) compare the 98 MCP tools
against an independent [list of required scopes](../test/fixtures/mcp-scopes.json).
The local Clockify fixture
controls pagination, failures and delayed responses. The service tests run
the real installer, updater, backup scripts and installed HTTP server. A
local fixture supplies release downloads and simulates the user service
manager. The tests cover admin access, session-bound confirmation, stale
or changed releases, launch failures, backup, activation and restart.

See [proof coverage and assumptions](flexscript.md#verification-and-limits)
and the [optional Z3 cross-check](flexscript.md#native-model-verification).

## Optional official MCP SDK

The default suite uses a native JSON-RPC client. To check interoperability
with the official TypeScript SDK, install Node 24 or newer and npm, then run
these commands from the repository root.

```sh
npm ci --ignore-scripts --prefix test/mcp-sdk
./flex/build.sh test-mcp-sdk
```

The [compatibility runner](../test/mcp-sdk/main.flex) reuses the Flexscript MCP
scenarios. The [SDK client](../test/mcp-sdk/client.mjs) connects to a temporary
server over Streamable HTTP. It checks initialization and discovery and makes
tool calls for products, receipts, projects, clients, time tracking and other
resources. The native client also checks raw HTTP failures and headers.
Only this optional check needs npm packages. It can also be started manually
with the **MCP SDK compatibility** workflow.

## Standalone release and container

These tests use generated accounts, isolated storage and loopback ports. The
container test needs a local Docker daemon. Each run verifies the migration
guard, host and origin checks, the packaged version, a write, backup locking
and data after restore. The test enrolls a software passkey and checks both
password and signed passkey login after restart. This catches systems that
ship libfido2 without the required attestation API.

```sh
PUPLER_VERSION=local-check ./scripts/build-release.sh
./flex/build.sh smoke --release dist/release local-check
docker build --build-arg version=local-check -t pupler:local-check .
./flex/build.sh smoke --image pupler:local-check local-check
```

CI tests the extracted archive and the same container image it publishes.
Use the [release checklist](deployment-readiness.md) before a live cutover.
