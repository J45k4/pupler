import { expect } from "bun:test"
import { Database } from "bun:sqlite"
import { createHash } from "node:crypto"
import { nativeServer, type TestServer } from "./test-server"

export const mcpTestHelpers = (current: () => TestServer) => {
	const hash = (value: string) => createHash("sha256").update(value).digest("hex")
	const sql = <T>(action: (db: Database) => T) => {
		const db = new Database(current().dbPath)
		try { return action(db) } finally { db.close() }
	}
	const postForm = (path: string, values: Record<string, string>, extraHeaders: Record<string, string> = {}) => fetch(`${current().baseUrl}${path}`, { method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded", ...extraHeaders }, body: new URLSearchParams(values), redirect: "manual" })
	const client = async () => {
		const response = await fetch(`${current().baseUrl}/oauth/register`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ client_name: "Receipt test", redirect_uris: ["http://127.0.0.1:43123/callback"], token_endpoint_auth_method: "none" }) })
		expect(response.status).toBe(201)
		return response.json() as Promise<{ client_id: string; redirect_uris: string[] }>
	}
	const registerClient = (forwardedFor: string) => fetch(`${current().baseUrl}/oauth/register`, { method: "POST", headers: { "Content-Type": "application/json", "X-Forwarded-For": forwardedFor }, body: JSON.stringify({ client_name: "Rate test", redirect_uris: ["http://127.0.0.1:43123/callback"] }) })
	const pendingAuthorization = async (scope = "receipts:read receipts:write products:read products:write", cookie = current().sessionCookie) => {
		const registered = await client()
		const verifier = "v".repeat(43)
		const values = { response_type: "code", client_id: registered.client_id, redirect_uri: registered.redirect_uris[0]!, resource: `${current().baseUrl}/mcp`, scope, state: "state-for-test", code_challenge_method: "S256", code_challenge: createHash("sha256").update(verifier).digest("base64url") }
		const start = await fetch(`${current().baseUrl}/oauth/authorize?${new URLSearchParams(values)}`, { redirect: "manual" })
		expect(start.status).toBe(303)
		const location = start.headers.get("location")!
		const request = new URL(location, current().baseUrl).searchParams.get("request")!
		const consent = await fetch(`${current().baseUrl}${location}`, { headers: { Cookie: cookie, Accept: nativeServer ? "application/json" : "text/html" }, redirect: "manual" })
		expect(consent.status).toBe(200)
		if (nativeServer) {
			const { csrf } = await consent.json() as { csrf: string }
			return { ...values, verifier, request, csrf, cookie }
		}
		await consent.body?.cancel()
		// Provision the one-time form secret directly; test API behavior, not rendered HTML.
		const csrf = "test-form-secret"
		sql(db => db.query("UPDATE oauth_authorizations SET csrf_hash = ? WHERE id = ?").run(hash(csrf), request))
		return { ...values, verifier, request, csrf, cookie }
	}
	const approve = async (pending: Awaited<ReturnType<typeof pendingAuthorization>>, decision = "allow", scope = pending.scope) => {
		const body = new URLSearchParams({ request: pending.request, csrf: pending.csrf, decision })
		for (const permission of scope.split(" ")) body.append("scope", permission)
		return fetch(`${current().baseUrl}/oauth/authorize`, { method: "POST", redirect: "manual", headers: { "Content-Type": "application/x-www-form-urlencoded", Cookie: pending.cookie, Origin: current().baseUrl }, body })
	}
	const connect = async (scope?: string, cookie?: string) => {
		const pending = await pendingAuthorization(scope, cookie)
		const approval = await approve(pending)
		expect(approval.status).toBe(303)
		const callback = new URL(approval.headers.get("location")!)
		expect(callback.searchParams.get("state")).toBe("state-for-test")
		expect(callback.searchParams.get("iss")).toBe(current().baseUrl)
		const exchange = { grant_type: "authorization_code", code: callback.searchParams.get("code")!, client_id: pending.client_id, redirect_uri: pending.redirect_uri, resource: pending.resource, code_verifier: pending.verifier }
		const response = await postForm("/oauth/token", exchange)
		expect(response.status).toBe(200)
		return { ...await response.json() as { access_token: string; refresh_token: string; scope: string }, client_id: pending.client_id, exchange }
	}
	const rpc = async (token: string, method: string, params: unknown) => {
		const response = await fetch(`${current().baseUrl}/mcp`, { method: "POST", headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json", Accept: "application/json, text/event-stream", "MCP-Protocol-Version": "2025-11-25" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }) })
		return { response, body: await response.json() as any }
	}
	const tool = (token: string, name: string, args: unknown = {}) => rpc(token, "tools/call", { name, arguments: args })
	return { hash, sql, postForm, client, registerClient, pendingAuthorization, approve, connect, rpc, tool }
}
