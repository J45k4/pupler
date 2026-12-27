// Capture the released Bun server's MCP contract without switching branches
// or touching a live database. The native server only needs tools.json.
import { Database } from "bun:sqlite"
import { execFileSync } from "node:child_process"
import { createHash, randomBytes } from "node:crypto"
import { mkdtempSync, rmSync, symlinkSync } from "node:fs"
import { tmpdir } from "node:os"
import { join, resolve } from "node:path"
import type { TestServer } from "../../test/support/test-server"

const revision = "v0.1.8"
const root = resolve(import.meta.dir, "../..")
const catalog = join(import.meta.dir, "tools.json")
const check = process.argv.includes("--check")

async function capture(fixture: TestServer) {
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
		const json = "[\n\t" + entries.join(",\n\t") + "\n]\n"
		if (check) {
			if (await Bun.file(catalog).text() !== json) throw new Error(`The MCP catalog differs from ${revision}`)
		} else {
			await Bun.write(catalog, json)
		}
		console.log(check ? "Verified" : "Captured", entries.length, "tool definitions from", revision)
	} finally {
		database.close()
	}
}

if (process.env.PUPLER_TEST_SERVER === "flex") throw new Error("Unset PUPLER_TEST_SERVER to capture the Bun catalog")
const source = mkdtempSync(join(tmpdir(), "pupler-mcp-reference-"))
try {
	const archive = join(source, "source.tar")
	execFileSync("git", ["archive", "-o", archive, revision, "src", "test/support", "prisma", "package.json", "tsconfig.json"], { cwd: root })
	execFileSync("tar", ["-xf", archive, "-C", source])
	for (const path of ["node_modules", "src/generated"]) symlinkSync(join(root, path), join(source, path), "dir")
	const reference: typeof import("../../test/support/test-server") = await import(join(source, "test/support/test-server.ts"))
	const fixture = await reference.TestServer.start()
	try { await capture(fixture) } finally { await fixture.close() }
} finally {
	rmSync(source, { recursive: true, force: true })
}
