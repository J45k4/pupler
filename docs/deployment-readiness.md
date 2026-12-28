# Release checks

Build and verify the exact revision to deploy. Record the Pupler commit,
the [SDK revision](../flexscript.lock), the target origin, the image digest or
archive checksum and the backup location.

- Run [the native proofs and integration tests](testing.md). Review any
  assumptions in the [verification guide](flexscript.md#verification-and-limits).
- Test the release archive after extraction and the built container image
  with [the smoke test](../scripts/smoke-release.flex).
- Rehearse [migration](deployment.md#migrate-an-existing-installation) with
  a private, consistent copy of the real database and attachments. Compare
  row counts, IDs, financial totals, time reports and file contents. Verify
  that an administrator can sign in. Keep outgoing jobs disabled during rehearsal.
- On the intended public origin, check proxy routing, HTTPS, cookies,
  passkeys and OAuth redirects. Reconnect MCP clients and replace API keys.
- Manually inspect desktop and mobile workflows, including first sign-in,
  timer edits, receipts, uploads, list sharing and offline recovery. Earlier
  [mobile measurements](mobile-performance.md) cover the retired client.
- Stop writers, take a final backup, migrate and verify the restored data
  before allowing writes. Test a cold backup and restore on a separate port.
  Keep the original data and version available for rollback.

A local test run cannot establish public proxy behavior, device compatibility
or production capacity. Include realistic connection concurrency, upload
sizes, report ranges and job traffic in deployment testing.
