// Snapshot the original server's public tool contracts on an isolated test DB.
// Run only when the MCP interface changes. The native server reads tools.json.
import { Database } from "bun:sqlite"
import { createHash, randomBytes } from "node:crypto"
import { join } from "node:path"
import { nativeServer, TestServer } from "../../test/support/test-server"

if (nativeServer) throw new Error("Unset PUPLER_TEST_SERVER to capture the Bun catalog")
const fixture = await TestServer.start()
const token = "pmcp_" + randomBytes(32).toString("base64url")
const now = new Date().toISOString()
const expiry = new Date(Date.now() + 60_000).toISOString()
const database = new Database(fixture.dbPath)
try {
	database.query("INSERT INTO oauth_clients (id, name, redirect_uris, created_at) VALUES ('client', 'fixture', '[]', ?)").run(now)
	database.query("INSERT INTO oauth_grants (id, client_id, user_id, scope, resource, created_at) VALUES ('fixture', 'client', 1, '', ?, ?)").run(fixture.baseUrl + "/mcp", now)
	database.query("INSERT INTO oauth_tokens (hash, grant_id, kind, expires_at) VALUES (?, 'fixture', 'access', ?)").run(createHash("sha256").update(token).digest("hex"), expiry)
	const { body } = await fixture.call<{ result: { tools: { name: string }[] } }>("/mcp", {
		method: "POST", headers: { Authorization: "Bearer " + token, Accept: "application/json, text/event-stream" },
		body: { jsonrpc: "2.0", id: 1, method: "tools/list", params: {} },
	})
	if (!body.result?.tools.length) throw new Error("Missing MCP tool catalog")
	const entries = body.result.tools.map(tool => JSON.stringify(tool))
	await Bun.write(join(import.meta.dir, "tools.json"), "[\n\t" + entries.join(",\n\t") + "\n]\n")
	console.log("Captured", entries.length, "tool definitions.")
} finally {
	database.close()
	await fixture.close()
}
