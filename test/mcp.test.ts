import { afterEach, expect, test } from "bun:test"
import { Database } from "bun:sqlite"
import { createHash } from "node:crypto"
import { existsSync } from "node:fs"
import { join } from "node:path"
import { Client } from "@modelcontextprotocol/sdk/client/index.js"
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js"
import { TestServer } from "./support/test-server"
import { receiptTotals } from "../src/mcp/receipts"

let server: TestServer
afterEach(async () => { await server?.close() })
const hash = (value: string) => createHash("sha256").update(value).digest("hex")
const png = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=", "base64")
const sql = <T>(action: (db: Database) => T) => {
	const db = new Database(server.dbPath)
	try { return action(db) } finally { db.close() }
}
const postForm = (path: string, values: Record<string, string>, extraHeaders: Record<string, string> = {}) => fetch(`${server.baseUrl}${path}`, { method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded", ...extraHeaders }, body: new URLSearchParams(values), redirect: "manual" })
const client = async () => {
	const response = await fetch(`${server.baseUrl}/oauth/register`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ client_name: "Receipt test", redirect_uris: ["http://127.0.0.1:43123/callback"], token_endpoint_auth_method: "none" }) })
	expect(response.status).toBe(201)
	return response.json() as Promise<{ client_id: string; redirect_uris: string[] }>
}
const registerClient = (forwardedFor: string) => fetch(`${server.baseUrl}/oauth/register`, { method: "POST", headers: { "Content-Type": "application/json", "X-Forwarded-For": forwardedFor }, body: JSON.stringify({ client_name: "Rate test", redirect_uris: ["http://127.0.0.1:43123/callback"] }) })
const pendingAuthorization = async (scope = "receipts:read receipts:write products:read products:write", cookie = server.sessionCookie) => {
	const registered = await client()
	const verifier = "v".repeat(43)
	const values = { response_type: "code", client_id: registered.client_id, redirect_uri: registered.redirect_uris[0]!, resource: `${server.baseUrl}/mcp`, scope, state: "state-for-test", code_challenge_method: "S256", code_challenge: createHash("sha256").update(verifier).digest("base64url") }
	const start = await fetch(`${server.baseUrl}/oauth/authorize?${new URLSearchParams(values)}`, { redirect: "manual" })
	expect(start.status).toBe(303)
	const location = start.headers.get("location")!
	const request = new URL(location, server.baseUrl).searchParams.get("request")!
	const consent = await fetch(`${server.baseUrl}${location}`, { headers: { Cookie: cookie }, redirect: "manual" })
	expect(consent.status).toBe(200)
	await consent.body?.cancel()
	// Provision the one-time form secret directly; test API behavior, not rendered HTML.
	const csrf = "test-form-secret"
	sql(db => db.query("UPDATE oauth_authorizations SET csrf_hash = ? WHERE id = ?").run(hash(csrf), request))
	return { ...values, verifier, request, csrf, cookie }
}
const approve = async (pending: Awaited<ReturnType<typeof pendingAuthorization>>, decision = "allow", scope = pending.scope) => {
	const body = new URLSearchParams({ request: pending.request, csrf: pending.csrf, decision })
	for (const permission of scope.split(" ")) body.append("scope", permission)
	return fetch(`${server.baseUrl}/oauth/authorize`, { method: "POST", redirect: "manual", headers: { "Content-Type": "application/x-www-form-urlencoded", Cookie: pending.cookie, Origin: server.baseUrl }, body })
}
const connect = async (scope?: string, cookie?: string) => {
	const pending = await pendingAuthorization(scope, cookie)
	const approval = await approve(pending)
	expect(approval.status).toBe(303)
	const callback = new URL(approval.headers.get("location")!)
	expect(callback.searchParams.get("state")).toBe("state-for-test")
	expect(callback.searchParams.get("iss")).toBe(server.baseUrl)
	const exchange = { grant_type: "authorization_code", code: callback.searchParams.get("code")!, client_id: pending.client_id, redirect_uri: pending.redirect_uri, resource: pending.resource, code_verifier: pending.verifier }
	const response = await postForm("/oauth/token", exchange)
	expect(response.status).toBe(200)
	return { ...await response.json() as { access_token: string; refresh_token: string; scope: string }, client_id: pending.client_id, exchange }
}
const rpc = async (token: string, method: string, params: unknown) => {
	const response = await fetch(`${server.baseUrl}/mcp`, { method: "POST", headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json", Accept: "application/json, text/event-stream", "MCP-Protocol-Version": "2025-11-25" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }) })
	return { response, body: await response.json() as any }
}
const tool = (token: string, name: string, args: unknown = {}) => rpc(token, "tools/call", { name, arguments: args })
const receiptInput = (key: string = crypto.randomUUID()) => ({ store_name: "Test shop", purchased_at: "2026-09-26T12:30:00Z", currency: "EUR", total_amount: 5, idempotency_key: key, lines: [{ new_product: { name: "Milk", category: "food", default_unit: "pcs", is_perishable: true }, quantity: 2, unit: "pcs", unit_price: 2.5, line_total: 5 }] })

test("registration limits each trusted proxy client separately", async () => {
	server = await TestServer.start({ trustedProxyIps: "127.0.0.1" })
	for (let index = 0; index < 20; index++) expect((await registerClient("198.51.100.10")).status).toBe(201)
	expect((await registerClient("198.51.100.99, 198.51.100.10")).status).toBe(429)
	expect((await registerClient("198.51.100.11")).status).toBe(201)
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM oauth_clients").get() as { count: number })).toEqual({ count: 21 })
}, 20000)

test("registration ignores forwarded addresses from untrusted peers", async () => {
	server = await TestServer.start()
	for (let index = 0; index < 20; index++) expect((await registerClient(`198.51.100.${index + 1}`)).status).toBe(201)
	expect((await registerClient("198.51.100.99")).status).toBe(429)
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM oauth_clients").get() as { count: number })).toEqual({ count: 20 })
}, 20000)

test("OAuth discovery, SDK initialization, browser authorization, PKCE, refresh and replay revocation", async () => {
	server = await TestServer.start()
	const missing = await fetch(`${server.baseUrl}/mcp`)
	expect(missing.status).toBe(401)
	expect(missing.headers.get("www-authenticate")).toContain("oauth-protected-resource/mcp")
	const metadata = await (await fetch(`${server.baseUrl}/.well-known/oauth-protected-resource/mcp`)).json() as any
	expect(metadata.resource).toBe(`${server.baseUrl}/mcp`)
	const discovery = await (await fetch(`${server.baseUrl}/.well-known/oauth-authorization-server`)).json() as any
	expect(discovery.code_challenge_methods_supported).toEqual(["S256"])
	const connection = await connect()
	const sdk = new Client({ name: "test", version: "1" })
	await sdk.connect(new StreamableHTTPClientTransport(new URL(`${server.baseUrl}/mcp`), { requestInit: { headers: { Authorization: `Bearer ${connection.access_token}` } } }))
	expect((await sdk.listTools()).tools.some(tool => tool.name === "create_receipt")).toBe(true)
	const account = await sdk.callTool({ name: "get_account", arguments: {} })
	expect((account.structuredContent as any).user.username).toBe("test")
	await sdk.close()
	expect((await postForm("/oauth/token", connection.exchange)).status).toBe(400)
	const refreshed = await postForm("/oauth/token", { grant_type: "refresh_token", refresh_token: connection.refresh_token, client_id: connection.client_id, resource: `${server.baseUrl}/mcp` })
	expect(refreshed.status).toBe(200)
	const next = await refreshed.json() as any
	expect(next.refresh_token).not.toBe(connection.refresh_token)
	expect((await tool(next.access_token, "get_account")).response.status).toBe(200)
	expect((await postForm("/oauth/token", { grant_type: "refresh_token", refresh_token: connection.refresh_token, client_id: connection.client_id })).status).toBe(400)
	expect((await tool(next.access_token, "get_account")).response.status).toBe(401)
}, 20000)

test("OAuth rejects wrong redirects, PKCE, resource, consent forgery, code replay and expired tokens", async () => {
	server = await TestServer.start()
	const registered = await client()
	const bad = await fetch(`${server.baseUrl}/oauth/authorize?${new URLSearchParams({ client_id: registered.client_id, redirect_uri: "https://evil.example/callback" })}`, { redirect: "manual" })
	expect(bad.status).toBe(400)
	expect(bad.headers.has("location")).toBe(false)
	const pending = await pendingAuthorization()
	const forged = await postForm("/oauth/authorize", { request: pending.request, csrf: "wrong", decision: "allow", scope: pending.scope }, { Cookie: server.sessionCookie, Origin: server.baseUrl })
	expect(forged.status).toBe(400)
	const cross = await postForm("/oauth/authorize", { request: pending.request, csrf: pending.csrf, decision: "allow", scope: pending.scope }, { Cookie: server.sessionCookie, Origin: "https://evil.example" })
	expect(cross.status).toBe(403)
	const approval = await approve(pending)
	const code = new URL(approval.headers.get("location")!).searchParams.get("code")!
	const exchange = { grant_type: "authorization_code", code, client_id: pending.client_id, redirect_uri: pending.redirect_uri, resource: pending.resource, code_verifier: pending.verifier }
	for (const changes of [{ code_verifier: "x".repeat(43) }, { resource: "https://evil.example/mcp" }, { redirect_uri: "http://127.0.0.1:99/callback" }, { client_id: "other" }]) expect((await postForm("/oauth/token", { ...exchange, ...changes })).status).toBe(400)
	const good = await postForm("/oauth/token", exchange)
	expect(good.status).toBe(200)
	const token = (await good.json() as any).access_token
	sql(db => db.query("UPDATE oauth_tokens SET expires_at = '2000-01-01T00:00:00Z' WHERE hash = ?").run(hash(token)))
	expect((await tool(token, "get_account")).response.status).toBe(401)
	const denied = await approve(await pendingAuthorization(), "deny")
	expect(new URL(denied.headers.get("location")!).searchParams.get("error")).toBe("access_denied")
	expect((await fetch(`${server.baseUrl}/mcp`, { headers: { Cookie: server.sessionCookie } })).status).toBe(401)
}, 20000)

test("receipt import saves original image and lines atomically, retries safely and supports editing", async () => {
	server = await TestServer.start()
	const connection = await connect()
	const prepared = await tool(connection.access_token, "prepare_receipt_image_upload", { filename: "receipt.png", content_type: "image/png" })
	const upload = prepared.body.result.structuredContent
	expect((await fetch(upload.upload_url, { method: "PUT", body: png })).status).toBe(200)
	expect((await fetch(upload.upload_url, { method: "PUT", body: png })).status).toBe(401)
	const preview = await tool(connection.access_token, "get_uploaded_receipt_image", { image_id: upload.image_id })
	expect(preview.body.result.content[0].data).toBe(png.toString("base64"))
	const input = { ...receiptInput(), image_id: upload.image_id }
	const first = await tool(connection.access_token, "create_receipt", input)
	expect(first.body.result.isError).not.toBe(true)
	const receipt = first.body.result.structuredContent
	expect(receipt.receipt_items).toHaveLength(1)
	expect(receipt.totals.difference).toBe(0)
	const retried = await tool(connection.access_token, "create_receipt", input)
	expect(retried.body.result.structuredContent.id).toBe(receipt.id)
	expect((await tool(connection.access_token, "create_receipt", { ...input, store_name: "Different" })).body.result.isError).toBe(true)
	expect(sql(db => db.query("SELECT count(*) AS n FROM receipts").get())).toEqual({ n: 1 })
	// Binary responses are verified through fetch; the app's authenticated endpoint serves the same bytes.
	const original = await fetch(`${server.baseUrl}/api/receipts/${receipt.id}/picture`, { headers: { Cookie: server.sessionCookie } })
	expect(Buffer.from(await original.arrayBuffer())).toEqual(png)
	const productId = receipt.receipt_items[0].product_id
	const append = { receipt_id: receipt.id, idempotency_key: "append", lines: [{ product_id: productId, quantity: 1, unit: "pcs", unit_price: -1, line_total: -1 }] }
	expect((await tool(connection.access_token, "add_receipt_lines", append)).body.result.structuredContent.receipt_items).toHaveLength(2)
	expect((await tool(connection.access_token, "add_receipt_lines", append)).body.result.structuredContent.receipt_items).toHaveLength(2)
	const changed = await tool(connection.access_token, "update_receipt", { receipt_id: receipt.id, changes: { total_amount: 4 } })
	expect(changed.body.result.structuredContent.totals.difference).toBe(0)
	expect((await tool(connection.access_token, "update_receipt_line", { line_id: receipt.receipt_items[0].id, changes: { quantity: 3, line_total: 7.5 } })).body.result.structuredContent.quantity).toBe(3)
	expect((await tool(connection.access_token, "search_products", { query: "Milk" })).body.result.structuredContent.products).toHaveLength(1)
	const replaced = (await tool(connection.access_token, "prepare_receipt_image_upload", { filename: "replacement.png", content_type: "image/png" })).body.result.structuredContent
	await fetch(replaced.upload_url, { method: "PUT", body: png })
	expect((await tool(connection.access_token, "replace_receipt_image", { receipt_id: receipt.id, image_id: replaced.image_id })).body.result.isError).not.toBe(true)
	expect((await tool(connection.access_token, "get_receipt_image", { receipt_id: receipt.id })).body.result.content[0].data).toBe(png.toString("base64"))
	expect((await tool(connection.access_token, "remove_receipt_image", { receipt_id: receipt.id })).body.result.structuredContent.success).toBe(true)
	expect((await tool(connection.access_token, "delete_receipt_line", { line_id: receipt.receipt_items[0].id })).body.result.structuredContent.success).toBe(true)
	expect((await tool(connection.access_token, "delete_receipt", { receipt_id: receipt.id })).body.result.structuredContent.success).toBe(true)
}, 20000)

test("invalid lines roll back product, receipt and image claims; upload checks ownership, bytes and expiry", async () => {
	server = await TestServer.start()
	const connection = await connect()
	const upload = (await tool(connection.access_token, "prepare_receipt_image_upload", { filename: "receipt.png", content_type: "image/png" })).body.result.structuredContent
	expect((await fetch(upload.upload_url, { method: "PUT", body: "not an image" })).status).toBe(400)
	expect((await fetch(upload.upload_url, { method: "PUT", body: Buffer.alloc(10 * 1024 * 1024 + 1) })).status).toBe(413)
	expect((await fetch(upload.upload_url, { method: "PUT", body: png })).status).toBe(200)
	const input = receiptInput()
	const invalid = await tool(connection.access_token, "create_receipt", { ...input, image_id: upload.image_id, lines: [...input.lines, { product_id: 999999, quantity: 1, unit: "pcs" }] })
	expect(invalid.body.result.isError).toBe(true)
	expect(sql(db => db.query("SELECT count(*) AS n FROM receipts").get())).toEqual({ n: 0 })
	expect(sql(db => db.query("SELECT count(*) AS n FROM products").get())).toEqual({ n: 0 })
	expect(sql(db => db.query("SELECT consumed FROM mcp_uploads WHERE id = ?").get(upload.image_id))).toEqual({ consumed: 0 })
	const other = await connect()
	expect((await tool(other.access_token, "create_receipt", { ...input, image_id: upload.image_id })).body.result.isError).toBe(true)
	expect((await tool(other.access_token, "get_uploaded_receipt_image", { image_id: upload.image_id })).body.result.isError).toBe(true)
	const path = sql(db => db.query("SELECT path FROM mcp_uploads WHERE id = ?").get(upload.image_id)) as { path: string }
	sql(db => db.query("UPDATE mcp_uploads SET expires_at = '2000-01-01T00:00:00Z' WHERE id = ?").run(upload.image_id))
	await tool(connection.access_token, "prepare_receipt_image_upload", { filename: "next.png", content_type: "image/png" })
	expect(existsSync(join(server.filesPath, path.path))).toBe(false)
}, 20000)

test("OAuth scope and connection ownership checks prevent privilege escalation and revocation stops uploads", async () => {
	server = await TestServer.start()
	const read = await connect("receipts:read products:read")
	expect((await tool(read.access_token, "create_receipt", receiptInput())).response.status).toBe(403)
	const writer = await connect("receipts:read receipts:write products:read")
	expect((await tool(writer.access_token, "create_receipt", receiptInput())).body.result.isError).toBe(true)
	expect((await server.call("/api/auth/connections", { headers: { Authorization: `Bearer ${writer.access_token}` } })).response.status).toBe(401)
	const all = await connect()
	const upload = (await tool(all.access_token, "prepare_receipt_image_upload", { filename: "receipt.png", content_type: "image/png" })).body.result.structuredContent
	const connections = await server.call<any[]>("/api/auth/connections")
	const grantId = sql(db => db.query("SELECT grant_id FROM oauth_tokens WHERE hash = ?").get(hash(all.access_token))) as { grant_id: string }
	expect(connections.body.some(connection => connection.id === grantId.grant_id)).toBe(true)
	await server.call("/api/users", { method: "POST", body: { name: "Other", username: "other", password: "other-password" } })
	const login = await server.call("/api/auth/login", { method: "POST", body: { username: "other", password: "other-password" } })
	const otherCookie = login.response.headers.get("set-cookie")!.split(";")[0]!
	expect((await server.call(`/api/auth/connections/${grantId.grant_id}`, { method: "DELETE", headers: { Cookie: otherCookie } })).response.status).toBe(404)
	expect((await server.call(`/api/auth/connections/${grantId.grant_id}`, { method: "DELETE" })).response.status).toBe(204)
	expect((await tool(all.access_token, "list_receipts")).response.status).toBe(401)
	expect((await fetch(upload.upload_url, { method: "PUT", body: png })).status).toBe(401)
	expect((await postForm("/oauth/token", { grant_type: "refresh_token", refresh_token: all.refresh_token, client_id: all.client_id })).status).toBe(400)
}, 20000)

test("shopping list MCP tools list accessible lists and manage items", async () => {
	server = await TestServer.start()
	const connection = await connect("shopping_lists:read shopping_lists:write")
	const token = connection.access_token
	expect((await tool(token, "get_account")).body.result.structuredContent.user.username).toBe("test")
	expect((await tool(token, "list_shopping_lists")).body.result.structuredContent.shopping_lists).toEqual([])
	const created = (await tool(token, "create_shopping_list", { name: "Groceries" })).body.result.structuredContent
	expect(created.role).toBe("editor")
	const listId = created.id
	expect((await tool(token, "list_shopping_lists", { limit: 1 })).body.result.structuredContent.shopping_lists).toMatchObject([{ id: listId, name: "Groceries", role: "editor" }])
	expect((await tool(token, "get_shopping_list", { list_id: listId })).body.result.structuredContent.members).toHaveLength(1)
	const ids: number[] = []
	for (const name of ["Milk", "Bread", "Apples"]) {
		const item = (await tool(token, "create_shopping_list_item", { list_id: listId, name })).body.result.structuredContent
		expect(item).toMatchObject({ shopping_list_id: listId, name, quantity: 1, unit: "pcs", done: false })
		ids.push(item.id)
	}
	const firstPage = (await tool(token, "list_shopping_list_items", { list_id: listId, limit: 2 })).body.result.structuredContent
	expect(firstPage.items.map((item: any) => item.name)).toEqual(["Apples", "Bread"])
	expect(firstPage.next_before_id).toBe(ids[1])
	expect((await tool(token, "list_shopping_list_items", { list_id: listId, limit: 2, before_id: firstPage.next_before_id })).body.result.structuredContent.items.map((item: any) => item.name)).toEqual(["Milk"])
	expect((await tool(token, "update_shopping_list_item", { item_id: ids[0], changes: { done: true, notes: "Bought" } })).body.result.structuredContent).toMatchObject({ done: true, notes: "Bought" })
	expect((await tool(token, "list_shopping_list_items", { list_id: listId, done: true })).body.result.structuredContent.items.map((item: any) => item.id)).toEqual([ids[0]])
	expect((await tool(token, "remove_shopping_list_item", { item_id: ids[0] })).body.result.structuredContent).toMatchObject({ done: false })
	expect((await tool(token, "list_shopping_list_items", { list_id: listId })).body.result.structuredContent.items).toHaveLength(2)
	expect((await tool(token, "list_shopping_list_items", { list_id: listId, removed: "removed" })).body.result.structuredContent.items.map((item: any) => item.id)).toEqual([ids[0]])
	expect((await tool(token, "list_shopping_list_items", { list_id: listId, removed: "all" })).body.result.structuredContent.items).toHaveLength(3)
	expect((await tool(token, "restore_shopping_list_item", { item_id: ids[0] })).body.result.structuredContent.removed_at).toBeNull()
	expect((await tool(token, "get_shopping_list_item", { item_id: ids[0] })).body.result.structuredContent.name).toBe("Milk")
	expect((await tool(token, "rename_shopping_list", { list_id: listId, name: "Weekly groceries" })).body.result.structuredContent.name).toBe("Weekly groceries")
	expect((await tool(token, "delete_shopping_list", { list_id: listId })).body.result.structuredContent.success).toBe(true)
	expect((await tool(token, "get_shopping_list", { list_id: listId })).body.result.isError).toBe(true)
}, 20000)

test("shopping list MCP visibility persists per member, supports filtering and requires write scope", async () => {
	server = await TestServer.start()
	const owner = await connect("shopping_lists:read shopping_lists:write")
	const token = owner.access_token
	const created = (await tool(token, "create_shopping_list", { name: "Shared" })).body.result.structuredContent
	const listId = created.id
	expect(created.hidden).toBe(false)
	const visibleId = (await tool(token, "create_shopping_list", { name: "Visible" })).body.result.structuredContent.id
	const archiveId = (await tool(token, "create_shopping_list", { name: "Archived" })).body.result.structuredContent.id
	const itemId = (await tool(token, "create_shopping_list_item", { list_id: listId, name: "Milk" })).body.result.structuredContent.id
	const guestUser = await server.call<{ id: number }>("/api/users", { method: "POST", body: { name: "Guest", username: "guest", password: "guest" } })
	expect(guestUser.response.status).toBe(201)
	const login = await server.call("/api/auth/login", { method: "POST", body: { username: "guest", password: "guest" } })
	const cookie = login.response.headers.get("set-cookie")!.split(";")[0]!
	const guest = await connect("shopping_lists:read shopping_lists:write", cookie)
	const readOnly = await connect("shopping_lists:read", cookie)
	const visibility = (accessToken: string, id: number, hidden: boolean) => tool(accessToken, "set_shopping_list_visibility", { list_id: id, hidden })
	expect((await visibility(guest.access_token, listId, true)).body.result.isError).toBe(true)
	expect((await visibility(token, 999999, true)).body.result.isError).toBe(true)
	await tool(token, "share_shopping_list", { list_id: listId, username: "guest", role: "viewer" })
	const discovery = await rpc(guest.access_token, "tools/list", {})
	expect(discovery.body.result.tools.some((entry: any) => entry.name === "set_shopping_list_visibility")).toBe(true)
	expect((await visibility(readOnly.access_token, listId, true)).response.status).toBe(403)
	for (const args of [{ list_id: listId }, { list_id: listId, hidden: "true" }, { list_id: listId, hidden: null }, { list_id: listId, hidden: true, user_id: guestUser.body.id }]) {
		expect((await tool(guest.access_token, "set_shopping_list_visibility", args)).body.result.isError).toBe(true)
	}
	expect((await tool(guest.access_token, "get_shopping_list", { list_id: listId })).body.result.structuredContent.hidden).toBe(false)
	expect((await visibility(guest.access_token, listId, true)).body.result.structuredContent).toMatchObject({ id: listId, hidden: true, role: "viewer" })
	expect((await visibility(guest.access_token, listId, true)).body.result.structuredContent.hidden).toBe(true)
	expect((await tool(guest.access_token, "list_shopping_lists")).body.result.structuredContent.shopping_lists).toMatchObject([{ id: listId, hidden: true }])
	expect((await tool(guest.access_token, "list_shopping_lists", { hidden: false })).body.result.structuredContent.shopping_lists).toEqual([])
	expect((await tool(guest.access_token, "get_shopping_list", { list_id: listId })).body.result.structuredContent.hidden).toBe(true)
	expect((await tool(token, "get_shopping_list", { list_id: listId })).body.result.structuredContent.hidden).toBe(false)
	expect((await server.call<{ hidden: boolean }>(`/api/shopping-lists/${listId}`, { headers: { Cookie: cookie } })).body.hidden).toBe(true)
	expect((await tool(guest.access_token, "get_shopping_list_item", { item_id: itemId })).body.result.structuredContent.name).toBe("Milk")
	expect((await visibility(guest.access_token, archiveId, true)).body.result.isError).toBe(true)
	expect((await visibility(token, listId, true)).body.result.structuredContent.hidden).toBe(true)
	expect((await visibility(token, archiveId, true)).body.result.structuredContent.hidden).toBe(true)
	expect((await tool(token, "list_shopping_lists")).body.result.structuredContent.shopping_lists).toHaveLength(3)
	expect((await tool(token, "list_shopping_lists", { hidden: false })).body.result.structuredContent.shopping_lists.map((list: any) => list.id)).toEqual([visibleId])
	const firstPage = (await tool(token, "list_shopping_lists", { hidden: true, limit: 1 })).body.result.structuredContent
	expect(firstPage.shopping_lists.map((list: any) => list.id)).toEqual([archiveId])
	expect(firstPage.next_before_id).toBe(archiveId)
	const secondPage = (await tool(token, "list_shopping_lists", { hidden: true, limit: 1, before_id: firstPage.next_before_id })).body.result.structuredContent
	expect(secondPage.shopping_lists.map((list: any) => list.id)).toEqual([listId])
	expect(secondPage.next_before_id).toBeNull()
	expect((await tool(token, "list_shopping_lists", { hidden: "true" })).body.result.isError).toBe(true)
	expect((await visibility(readOnly.access_token, listId, false)).response.status).toBe(403)
	expect((await visibility(guest.access_token, listId, false)).body.result.structuredContent.hidden).toBe(false)
	expect((await tool(guest.access_token, "list_shopping_lists", { hidden: false })).body.result.structuredContent.shopping_lists).toMatchObject([{ id: listId, hidden: false }])
	expect((await tool(token, "get_shopping_list", { list_id: listId })).body.result.structuredContent.hidden).toBe(true)
	expect((await tool(token, "get_shopping_list", { list_id: listId })).body.result.structuredContent.members.every((member: any) => !("hidden" in member))).toBe(true)
}, 20000)

test("shopping list MCP scopes and membership keep private lists private", async () => {
	server = await TestServer.start()
	const owner = await connect("shopping_lists:read shopping_lists:write")
	const listId = (await tool(owner.access_token, "create_shopping_list", { name: "Shared" })).body.result.structuredContent.id
	const privateId = (await tool(owner.access_token, "create_shopping_list", { name: "Private" })).body.result.structuredContent.id
	const firstPage = (await tool(owner.access_token, "list_shopping_lists", { limit: 1 })).body.result.structuredContent
	expect(firstPage.shopping_lists.map((list: any) => list.id)).toEqual([privateId])
	expect((await tool(owner.access_token, "list_shopping_lists", { limit: 1, before_id: firstPage.next_before_id })).body.result.structuredContent.shopping_lists.map((list: any) => list.id)).toEqual([listId])
	const itemId = (await tool(owner.access_token, "create_shopping_list_item", { list_id: listId, name: "Eggs" })).body.result.structuredContent.id
	const createdUser = await server.call<any>("/api/users", { method: "POST", body: { name: "Guest", username: "guest", password: "guest" } })
	expect(createdUser.response.status).toBe(201)
	const guestId = createdUser.body.id
	const login = await server.call("/api/auth/login", { method: "POST", body: { username: "guest", password: "guest" } })
	const cookie = login.response.headers.get("set-cookie")!.split(";")[0]!
	const guest = await connect("shopping_lists:read shopping_lists:write", cookie)
	expect((await tool(guest.access_token, "list_shopping_lists")).body.result.structuredContent.shopping_lists).toEqual([])
	expect((await tool(guest.access_token, "get_shopping_list", { list_id: listId })).body.result.isError).toBe(true)
	expect((await tool(guest.access_token, "list_shopping_list_items", { list_id: listId })).body.result.isError).toBe(true)
	expect((await tool(guest.access_token, "get_shopping_list_item", { item_id: itemId })).body.result.isError).toBe(true)
	expect((await tool(owner.access_token, "share_shopping_list", { list_id: listId, username: "guest", role: "viewer" })).body.result.structuredContent.members).toHaveLength(2)
	expect((await tool(guest.access_token, "list_shopping_lists")).body.result.structuredContent.shopping_lists).toMatchObject([{ id: listId, role: "viewer" }])
	expect((await tool(guest.access_token, "list_shopping_list_items", { list_id: listId })).body.result.structuredContent.items).toHaveLength(1)
	expect((await tool(guest.access_token, "get_shopping_list", { list_id: privateId })).body.result.isError).toBe(true)
	expect((await tool(guest.access_token, "create_shopping_list_item", { list_id: listId, name: "No" })).body.result.isError).toBe(true)
	expect((await tool(guest.access_token, "share_shopping_list", { list_id: listId, username: "test", role: "editor" })).body.result.isError).toBe(true)
	const readOnly = await connect("shopping_lists:read", cookie)
	expect((await tool(readOnly.access_token, "create_shopping_list", { name: "No" })).response.status).toBe(403)
	expect((await tool(owner.access_token, "set_shopping_list_member_role", { list_id: listId, user_id: guestId, role: "editor" })).body.result.structuredContent.members).toHaveLength(2)
	expect((await tool(guest.access_token, "create_shopping_list_item", { list_id: listId, name: "Allowed" })).body.result.structuredContent.name).toBe("Allowed")
	expect((await tool(owner.access_token, "list_shopping_list_members", { list_id: listId })).body.result.structuredContent.members).toHaveLength(2)
	expect((await tool(owner.access_token, "remove_shopping_list_member", { list_id: listId, user_id: guestId })).body.result.structuredContent.success).toBe(true)
	expect((await tool(guest.access_token, "list_shopping_lists")).body.result.structuredContent.shopping_lists).toEqual([])
	expect((await tool(owner.access_token, "remove_shopping_list_member", { list_id: listId, user_id: 1 })).body.result.isError).toBe(true)
}, 20000)

test("shopping list MCP denies content and sharing mutations to viewers and read-only OAuth grants", async () => {
	server = await TestServer.start()
	const owner = await connect("shopping_lists:read shopping_lists:write")
	const listId = (await tool(owner.access_token, "create_shopping_list", { name: "Shared" })).body.result.structuredContent.id
	const itemId = (await tool(owner.access_token, "create_shopping_list_item", { list_id: listId, name: "Milk" })).body.result.structuredContent.id
	const created = await server.call<{ id: number }>("/api/users", { method: "POST", body: { name: "Guest", username: "guest", password: "guest" } })
	expect(created.response.status).toBe(201)
	const login = await server.call("/api/auth/login", { method: "POST", body: { username: "guest", password: "guest" } })
	const cookie = login.response.headers.get("set-cookie")!.split(";")[0]!
	await tool(owner.access_token, "share_shopping_list", { list_id: listId, username: "guest", role: "viewer" })
	const viewer = await connect("shopping_lists:read shopping_lists:write", cookie)
	const readOnly = await connect("shopping_lists:read", cookie)
	const writes = [
		{ name: "rename_shopping_list", args: { list_id: listId, name: "Changed" } },
		{ name: "delete_shopping_list", args: { list_id: listId } },
		{ name: "create_shopping_list_item", args: { list_id: listId, name: "Bread" } },
		{ name: "update_shopping_list_item", args: { item_id: itemId, changes: { name: "Changed" } } },
		{ name: "remove_shopping_list_item", args: { item_id: itemId } },
		{ name: "restore_shopping_list_item", args: { item_id: itemId } },
		{ name: "share_shopping_list", args: { list_id: listId, username: "test", role: "editor" } },
		{ name: "set_shopping_list_member_role", args: { list_id: listId, user_id: created.body.id, role: "editor" } },
		{ name: "remove_shopping_list_member", args: { list_id: listId, user_id: created.body.id } }
	]
	for (const { name, args } of writes) {
		const denied = await tool(viewer.access_token, name, args)
		expect(denied.response.status).toBe(200)
		expect(denied.body.result.isError).toBe(true)
		expect((await tool(readOnly.access_token, name, args)).response.status).toBe(403)
	}
	expect((await tool(readOnly.access_token, "create_shopping_list", { name: "No" })).response.status).toBe(403)
	expect((await tool(owner.access_token, "get_shopping_list", { list_id: listId })).body.result.structuredContent).toMatchObject({ name: "Shared", members: [{ role: "editor" }, { role: "viewer" }] })
	expect((await tool(owner.access_token, "get_shopping_list_item", { item_id: itemId })).body.result.structuredContent).toMatchObject({ name: "Milk", done: false, removed_at: null })
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM shopping_list_items WHERE shopping_list_id = ?").get(listId))).toEqual({ count: 1 })
}, 20000)

test("shopping list MCP rejects invalid items, duplicate sharing and missing resources without changing data", async () => {
	server = await TestServer.start()
	const { access_token: token } = await connect("shopping_lists:read shopping_lists:write")
	const ownerId = (await tool(token, "get_account")).body.result.structuredContent.user.id
	const listId = (await tool(token, "create_shopping_list", { name: "Shared" })).body.result.structuredContent.id
	const refs = sql(db => {
		const now = "2026-09-28T00:00:00Z"
		const ingredientId = Number(db.query("INSERT INTO ingredients (name, created_at, updated_at) VALUES (?, ?, ?)").run("Flour", now, now).lastInsertRowid)
		const otherIngredientId = Number(db.query("INSERT INTO ingredients (name, created_at, updated_at) VALUES (?, ?, ?)").run("Milk", now, now).lastInsertRowid)
		const productId = Number(db.query("INSERT INTO products (ingredient_id, name, category, is_perishable, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)").run(ingredientId, "Wheat flour", "food", 0, now, now).lastInsertRowid)
		return { ingredientId, otherIngredientId, productId }
	})
	const created = await server.call<{ id: number }>("/api/users", { method: "POST", body: { name: "Guest", username: "guest", password: "guest" } })
	expect(created.response.status).toBe(201)
	const invalidItems = [
		{ list_id: listId, name: " " },
		{ list_id: listId, name: "Milk", quantity: 0 },
		{ list_id: listId, name: "Milk", product_id: 999999 },
		{ list_id: listId, name: "Milk", ingredient_id: 999999 },
		{ list_id: listId, name: "Milk", ingredient_id: refs.otherIngredientId, product_id: refs.productId }
	]
	for (const args of invalidItems) expect((await tool(token, "create_shopping_list_item", args)).body.result.isError).toBe(true)
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM shopping_list_items WHERE shopping_list_id = ?").get(listId))).toEqual({ count: 0 })
	const itemId = (await tool(token, "create_shopping_list_item", { list_id: listId, name: "Milk" })).body.result.structuredContent.id
	for (const changes of [{ quantity: -1 }, { product_id: 999999 }, { ingredient_id: 999999 }, {}]) expect((await tool(token, "update_shopping_list_item", { item_id: itemId, changes })).body.result.isError).toBe(true)
	expect((await tool(token, "get_shopping_list_item", { item_id: itemId })).body.result.structuredContent).toMatchObject({ name: "Milk", quantity: 1, product_id: null, ingredient_id: null })
	const linkedId = (await tool(token, "create_shopping_list_item", { list_id: listId, name: "Flour", ingredient_id: refs.ingredientId, product_id: refs.productId })).body.result.structuredContent.id
	expect((await tool(token, "update_shopping_list_item", { item_id: linkedId, changes: { ingredient_id: refs.otherIngredientId } })).body.result.isError).toBe(true)
	expect((await tool(token, "get_shopping_list_item", { item_id: linkedId })).body.result.structuredContent).toMatchObject({ ingredient_id: refs.ingredientId, product_id: refs.productId })
	const shared = await tool(token, "share_shopping_list", { list_id: listId, username: "guest", role: "viewer" })
	expect(shared.body.result.structuredContent.members).toHaveLength(2)
	for (const args of [{ list_id: listId, username: "guest", role: "editor" }, { list_id: listId, username: "missing", role: "viewer" }, { list_id: listId, username: "test", role: "invalid" }]) expect((await tool(token, "share_shopping_list", args)).body.result.isError).toBe(true)
	for (const args of [{ list_id: listId, user_id: ownerId, role: "viewer" }, { list_id: listId, user_id: 999999, role: "editor" }, { list_id: listId, user_id: created.body.id, role: "invalid" }]) expect((await tool(token, "set_shopping_list_member_role", args)).body.result.isError).toBe(true)
	expect((await tool(token, "remove_shopping_list_member", { list_id: listId, user_id: 999999 })).body.result.isError).toBe(true)
	expect((await tool(token, "list_shopping_list_members", { list_id: listId })).body.result.structuredContent.members).toMatchObject([{ role: "editor" }, { role: "viewer" }])
	for (const { name, args } of [
		{ name: "get_shopping_list", args: { list_id: 999999 } },
		{ name: "list_shopping_list_items", args: { list_id: 999999 } },
		{ name: "rename_shopping_list", args: { list_id: 999999, name: "No" } },
		{ name: "delete_shopping_list", args: { list_id: 999999 } },
		{ name: "get_shopping_list_item", args: { item_id: 999999 } },
		{ name: "update_shopping_list_item", args: { item_id: 999999, changes: { name: "No" } } },
		{ name: "remove_shopping_list_item", args: { item_id: 999999 } },
		{ name: "restore_shopping_list_item", args: { item_id: 999999 } }
	]) expect((await tool(token, name, args)).body.result.isError).toBe(true)
	expect((await tool(token, "remove_shopping_list_item", { item_id: itemId })).body.result.structuredContent.removed_at).not.toBeNull()
	expect((await tool(token, "update_shopping_list_item", { item_id: itemId, changes: { done: true } })).body.result.structuredContent).toMatchObject({ done: true, removed_at: null })
}, 20000)

test("inventory MCP tools manage containers and items", async () => {
	server = await TestServer.start()
	const { access_token: token } = await connect("inventory:read inventory:write")
	const fridge = (await tool(token, "create_inventory_container", { name: "Fridge" })).body.result.structuredContent
	const shelf = (await tool(token, "create_inventory_container", { name: "Top shelf", parent_container_id: fridge.id })).body.result.structuredContent
	expect(shelf.parent_container_id).toBe(fridge.id)
	expect((await tool(token, "update_inventory_container", { container_id: fridge.id, changes: { parent_container_id: shelf.id } })).body.result.isError).toBe(true)
	expect((await tool(token, "create_inventory_container", { name: "Box", parent_container_id: 999999 })).body.result.isError).toBe(true)
	const milk = (await tool(token, "create_inventory_item", { name: "Milk", quantity: 2, unit: "l", container_id: shelf.id, expires_at: "2026-10-05T00:00:00Z" })).body.result.structuredContent
	expect(milk).toMatchObject({ name: "Milk", quantity: 2, unit: "l", container_id: shelf.id, consumed_at: null })
	const eggs = (await tool(token, "create_inventory_item", { name: "Eggs", quantity: 6 })).body.result.structuredContent
	expect(eggs).toMatchObject({ unit: "pcs", container_id: null })
	for (const args of [{ name: " " }, { name: "Milk", quantity: 0 }, { name: "Milk", container_id: 999999 }, { name: "Milk", product_id: 999999 }, { name: "Milk", receipt_item_id: 999999 }, { name: "Milk", expires_at: "soon" }]) expect((await tool(token, "create_inventory_item", args)).body.result.isError).toBe(true)
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM inventory_items").get())).toEqual({ count: 2 })
	const firstPage = (await tool(token, "list_inventory_items", { limit: 1 })).body.result.structuredContent
	expect(firstPage.items.map((item: any) => item.name)).toEqual(["Eggs"])
	expect((await tool(token, "list_inventory_items", { before_id: firstPage.next_before_id })).body.result.structuredContent.items.map((item: any) => item.name)).toEqual(["Milk"])
	expect((await tool(token, "list_inventory_items", { container_id: shelf.id })).body.result.structuredContent.items.map((item: any) => item.id)).toEqual([milk.id])
	expect((await tool(token, "list_inventory_items", { container_id: null })).body.result.structuredContent.items.map((item: any) => item.id)).toEqual([eggs.id])
	expect((await tool(token, "consume_inventory_item", { item_id: eggs.id, quantity: 2 })).body.result.structuredContent).toMatchObject({ quantity: 4, consumed_at: null })
	expect((await tool(token, "consume_inventory_item", { item_id: eggs.id, quantity: 4 })).body.result.structuredContent.consumed_at).not.toBeNull()
	expect((await tool(token, "consume_inventory_item", { item_id: eggs.id })).body.result.isError).toBe(true)
	expect((await tool(token, "list_inventory_items", { status: "consumed" })).body.result.structuredContent.items.map((item: any) => item.id)).toEqual([eggs.id])
	expect((await tool(token, "list_inventory_items", { query: "Mil" })).body.result.structuredContent.items).toHaveLength(1)
	expect((await tool(token, "update_inventory_item", { item_id: milk.id, changes: { container_id: fridge.id, notes: "Opened" } })).body.result.structuredContent).toMatchObject({ container_id: fridge.id, notes: "Opened" })
	expect((await tool(token, "update_inventory_item", { item_id: milk.id, changes: {} })).body.result.isError).toBe(true)
	expect((await tool(token, "get_inventory_container", { container_id: fridge.id })).body.result.structuredContent.child_containers.map((child: any) => child.id)).toEqual([shelf.id])
	expect((await tool(token, "list_inventory_containers", { parent_container_id: null })).body.result.structuredContent.containers).toMatchObject([{ id: fridge.id, available_item_count: 1, child_container_count: 1 }])
	expect((await tool(token, "delete_inventory_container", { container_id: fridge.id })).body.result.structuredContent.success).toBe(true)
	expect((await tool(token, "get_inventory_item", { item_id: milk.id })).body.result.structuredContent.container_id).toBeNull()
	expect((await tool(token, "delete_inventory_item", { item_id: milk.id })).body.result.structuredContent.success).toBe(true)
	expect((await tool(token, "get_inventory_item", { item_id: milk.id })).body.result.isError).toBe(true)
}, 20000)

test("concurrent inventory consumption preserves quantities and rejects double consumption", async () => {
	server = await TestServer.start()
	const { access_token: token } = await connect("inventory:read inventory:write")
	const item = (await tool(token, "create_inventory_item", { name: "Eggs", quantity: 6 })).body.result.structuredContent
	const partial = await Promise.all([tool(token, "consume_inventory_item", { item_id: item.id, quantity: 2 }), tool(token, "consume_inventory_item", { item_id: item.id, quantity: 2 })])
	for (const result of partial) expect(result.body.result.isError).not.toBe(true)
	expect((await tool(token, "get_inventory_item", { item_id: item.id })).body.result.structuredContent).toMatchObject({ quantity: 2, consumed_at: null })
	const final = await Promise.all([tool(token, "consume_inventory_item", { item_id: item.id, quantity: 2 }), tool(token, "consume_inventory_item", { item_id: item.id, quantity: 2 })])
	expect(final.filter(result => result.body.result.isError === true)).toHaveLength(1)
	expect(final.find(result => result.body.result.isError === true)!.body.result.content[0].text).toBe("Inventory item is already consumed")
	expect((await tool(token, "get_inventory_item", { item_id: item.id })).body.result.structuredContent.consumed_at).not.toBeNull()
}, 20000)

test("inventory MCP writes require the inventory write scope", async () => {
	server = await TestServer.start()
	const { access_token: token } = await connect("inventory:read")
	expect((await tool(token, "list_inventory_items")).body.result.structuredContent.items).toEqual([])
	for (const [name, args] of [["create_inventory_item", { name: "Milk" }], ["update_inventory_item", { item_id: 1, changes: { name: "No" } }], ["consume_inventory_item", { item_id: 1 }], ["delete_inventory_item", { item_id: 1 }], ["create_inventory_container", { name: "Fridge" }], ["update_inventory_container", { container_id: 1, changes: { name: "No" } }], ["delete_inventory_container", { container_id: 1 }]] as const) expect((await tool(token, name, args)).response.status).toBe(403)
	const { access_token: other } = await connect("receipts:read")
	expect((await tool(other, "list_inventory_items")).response.status).toBe(403)
}, 20000)

test("inventory MCP links references, filters, removes images and handles edge cases", async () => {
	server = await TestServer.start()
	const { access_token: token } = await connect("inventory:read inventory:write receipts:read receipts:write products:read products:write")
	const tools = (await rpc(token, "tools/list", {})).body.result.tools as any[]
	const annotations = (name: string) => tools.find(item => item.name === name)!.annotations
	for (const name of ["list_inventory_items", "get_inventory_item", "list_inventory_containers", "get_inventory_container"]) expect(annotations(name)).toMatchObject({ readOnlyHint: true, destructiveHint: false })
	for (const name of ["create_inventory_item", "update_inventory_item", "consume_inventory_item", "create_inventory_container", "update_inventory_container"]) expect(annotations(name)).toMatchObject({ readOnlyHint: false, destructiveHint: false })
	for (const name of ["delete_inventory_item", "delete_inventory_container"]) expect(annotations(name)).toMatchObject({ readOnlyHint: false, destructiveHint: true })
	await tool(token, "create_receipt", receiptInput())
	const refs = sql(db => {
		const now = "2026-09-30T00:00:00Z"
		const ingredientId = Number(db.query("INSERT INTO ingredients (name, created_at, updated_at) VALUES (?, ?, ?)").run("Flour", now, now).lastInsertRowid)
		const otherIngredientId = Number(db.query("INSERT INTO ingredients (name, created_at, updated_at) VALUES (?, ?, ?)").run("Sugar", now, now).lastInsertRowid)
		const productId = Number(db.query("INSERT INTO products (ingredient_id, name, category, is_perishable, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)").run(ingredientId, "Wheat flour", "food", 0, now, now).lastInsertRowid)
		const receiptItemId = (db.query("SELECT id FROM receipt_items").get() as { id: number }).id
		return { ingredientId, otherIngredientId, productId, receiptItemId }
	})
	const flour = (await tool(token, "create_inventory_item", { name: "Flour", quantity: 1, unit: "kg", ingredient_id: refs.ingredientId, product_id: refs.productId, receipt_item_id: refs.receiptItemId, purchased_at: "2026-09-26T12:30:00+03:00", expires_at: "2027-01-01T00:00:00Z" })).body.result.structuredContent
	expect(flour).toMatchObject({ ingredient_id: refs.ingredientId, product_id: refs.productId, receipt_item_id: refs.receiptItemId, purchased_at: "2026-09-26T12:30:00+03:00", expires_at: "2027-01-01T00:00:00Z", product: { id: refs.productId }, ingredient: { id: refs.ingredientId } })
	const sugar = (await tool(token, "create_inventory_item", { name: "Sugar", ingredient_id: refs.otherIngredientId })).body.result.structuredContent
	expect((await tool(token, "create_inventory_item", { name: "Mismatch", ingredient_id: refs.otherIngredientId, product_id: refs.productId })).body.result.isError).toBe(true)
	expect((await tool(token, "update_inventory_item", { item_id: flour.id, changes: { ingredient_id: refs.otherIngredientId } })).body.result.isError).toBe(true)
	expect((await tool(token, "get_inventory_item", { item_id: flour.id })).body.result.structuredContent).toMatchObject({ ingredient_id: refs.ingredientId, product_id: refs.productId })
	expect((await tool(token, "list_inventory_items", { product_id: refs.productId })).body.result.structuredContent.items.map((item: any) => item.id)).toEqual([flour.id])
	expect((await tool(token, "list_inventory_items", { ingredient_id: refs.otherIngredientId })).body.result.structuredContent.items.map((item: any) => item.id)).toEqual([sugar.id])
	expect((await tool(token, "list_inventory_items", { status: "all" })).body.result.structuredContent.items).toHaveLength(2)
	expect((await tool(token, "update_inventory_item", { item_id: flour.id, changes: { expires_at: "2027-02-01T00:00:00+02:00", consumed_at: null } })).body.result.structuredContent.expires_at).toBe("2027-02-01T00:00:00+02:00")
	const errorText = async (name: string, args: unknown) => (await tool(token, name, args)).body.result.content[0].text
	expect(await errorText("update_inventory_item", { item_id: flour.id, changes: { container_id: 999999 } })).toBe("Inventory container not found")
	expect(await errorText("update_inventory_item", { item_id: flour.id, changes: { receipt_item_id: 999999 } })).toBe("Receipt line not found")
	expect(await errorText("create_inventory_item", { name: "Milk", container_id: 999999 })).toBe("Inventory container not found")
	expect(await errorText("create_inventory_item", { name: "Milk", receipt_item_id: 999999 })).toBe("Receipt line not found")
	expect(await errorText("create_inventory_container", { name: "Box", parent_container_id: 999999 })).toBe("Inventory container not found")
	expect((await tool(token, "update_inventory_item", { item_id: flour.id, changes: { unknown: 1 } })).body.result.isError).toBe(true)
	expect((await tool(token, "consume_inventory_item", { item_id: sugar.id, quantity: 5 })).body.result.structuredContent).toMatchObject({ quantity: 1 })
	expect((await tool(token, "get_inventory_item", { item_id: sugar.id })).body.result.structuredContent.consumed_at).not.toBeNull()
	expect(await errorText("consume_inventory_item", { item_id: sugar.id })).toBe("Inventory item is already consumed")
	expect((await tool(token, "consume_inventory_item", { item_id: flour.id, quantity: 0 })).body.result.isError).toBe(true)
	const form = new FormData()
	form.append("file", new File([png], "flour.png", { type: "image/png" }))
	const upload = await fetch(`${server.baseUrl}/api/inventory-items/${flour.id}/pictures`, { method: "POST", headers: { Cookie: server.sessionCookie }, body: form })
	expect(upload.status).toBe(201)
	const stored = sql(db => db.query("SELECT path FROM files").get() as { path: string })
	expect(existsSync(join(server.filesPath, stored.path))).toBe(true)
	expect((await tool(token, "get_inventory_item", { item_id: flour.id })).body.result.structuredContent.inventory_item_images).toHaveLength(1)
	expect((await tool(token, "delete_inventory_item", { item_id: flour.id })).body.result.structuredContent.success).toBe(true)
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM files").get())).toEqual({ count: 0 })
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM inventory_item_images").get())).toEqual({ count: 0 })
	expect(existsSync(join(server.filesPath, stored.path))).toBe(false)
	expect((await tool(token, "list_receipts")).body.result.structuredContent.receipts).toHaveLength(1)
	for (const { name, args } of [
		{ name: "get_inventory_item", args: { item_id: 999999 } },
		{ name: "update_inventory_item", args: { item_id: 999999, changes: { name: "No" } } },
		{ name: "consume_inventory_item", args: { item_id: 999999 } },
		{ name: "delete_inventory_item", args: { item_id: 999999 } },
		{ name: "get_inventory_container", args: { container_id: 999999 } },
		{ name: "update_inventory_container", args: { container_id: 999999, changes: { name: "No" } } },
		{ name: "delete_inventory_container", args: { container_id: 999999 } },
		{ name: "create_inventory_container", args: { name: " " } },
		{ name: "list_inventory_items", args: { limit: 101 } },
		{ name: "list_inventory_items", args: { status: "eaten" } }
	]) expect((await tool(token, name, args)).body.result.isError).toBe(true)
	const box = (await tool(token, "create_inventory_container", { name: "Box" })).body.result.structuredContent
	expect((await tool(token, "update_inventory_container", { container_id: box.id, changes: { parent_container_id: box.id } })).body.result.isError).toBe(true)
	expect((await tool(token, "update_inventory_container", { container_id: box.id, changes: { parent_container_id: 999999 } })).body.result.isError).toBe(true)
	expect((await tool(token, "update_inventory_container", { container_id: box.id, changes: {} })).body.result.isError).toBe(true)
	expect((await tool(token, "update_inventory_container", { container_id: box.id, changes: { name: "Big box", notes: "Garage" } })).body.result.structuredContent).toMatchObject({ name: "Big box", notes: "Garage", parent_container_id: null })
	const firstPage = (await tool(token, "list_inventory_containers", { limit: 1, query: "box" })).body.result.structuredContent
	expect(firstPage).toMatchObject({ containers: [{ id: box.id, available_item_count: 0 }], next_before_id: null })
}, 20000)

test("receipt totals use currency rounding and preserve the printed total", () => {
	expect(receiptTotals("EUR", 0.3, [{ quantity: 1, unit_price: 0.1, line_total: null }, { quantity: 1, unit_price: 0.2, line_total: null }]).difference).toBe(0)
	expect(receiptTotals("EUR", 5, [{ quantity: 1, unit_price: 4, line_total: null }])).toMatchObject({ reported_total: 5, calculated_total: 4, difference: 1 })
	expect(receiptTotals("JPY", 10, [{ quantity: 1, unit_price: 10.2, line_total: null }]).difference).toBe(0)
	expect(receiptTotals("EUR", 5, [{ quantity: 1, unit_price: null, line_total: null }]).calculated_total).toBeNull()
})

test("connection permissions can be changed on the fly without reconnecting", async () => {
	server = await TestServer.start()
	const connection = await connect("receipts:read products:read")
	expect((await tool(connection.access_token, "create_receipt", receiptInput())).response.status).toBe(403)
	const grantId = (sql(db => db.query("SELECT grant_id FROM oauth_tokens WHERE hash = ?").get(hash(connection.access_token))) as { grant_id: string }).grant_id
	const expanded = await server.call<{ scope: string }>(`/api/auth/connections/${grantId}`, { method: "PATCH", body: { scope: "receipts:read receipts:write products:read products:write" } })
	expect(expanded.response.status).toBe(200)
	expect(expanded.body.scope).toBe("receipts:read receipts:write products:read products:write")
	expect((await tool(connection.access_token, "create_receipt", receiptInput())).body.result.isError).not.toBe(true)
	expect((await server.call(`/api/auth/connections/${grantId}`, { method: "PATCH", body: { scope: "evil:scope" } })).response.status).toBe(400)
	expect((await server.call(`/api/auth/connections/${grantId}`, { method: "PATCH", body: { scope: "" } })).response.status).toBe(400)
	expect((await server.call(`/api/auth/connections/missing`, { method: "PATCH", body: { scope: "receipts:read" } })).response.status).toBe(404)
	const shrunk = await server.call<{ scope: string }>(`/api/auth/connections/${grantId}`, { method: "PATCH", body: { scope: "receipts:read" } })
	expect(shrunk.response.status).toBe(200)
	expect((await tool(connection.access_token, "create_receipt", receiptInput())).response.status).toBe(403)
	expect((await tool(connection.access_token, "list_receipts")).response.status).toBe(200)
}, 20000)

test("simultaneous retries commit a single receipt and product", async () => {
	server = await TestServer.start()
	const connection = await connect()
	const input = receiptInput("concurrent-import")
	const results = await Promise.all([tool(connection.access_token, "create_receipt", input), tool(connection.access_token, "create_receipt", input)])
	for (const result of results) expect(result.body.result.isError).not.toBe(true)
	expect(results[0]!.body.result.structuredContent.id).toBe(results[1]!.body.result.structuredContent.id)
	expect(sql(db => db.query("SELECT count(*) AS n FROM receipts").get())).toEqual({ n: 1 })
	expect(sql(db => db.query("SELECT count(*) AS n FROM products").get())).toEqual({ n: 1 })
}, 20000)

test("deleting an account revokes its tokens and leaves abandoned image uploads available for cleanup", async () => {
	server = await TestServer.start()
	const user = await server.call<{ id: number }>("/api/users", { method: "POST", body: { name: "Uploader", username: "uploader", password: "uploader-password" } })
	const login = await server.call("/api/auth/login", { method: "POST", body: { username: "uploader", password: "uploader-password" } })
	const connection = await connect(undefined, login.response.headers.get("set-cookie")!.split(";")[0]!)
	const upload = (await tool(connection.access_token, "prepare_receipt_image_upload", { filename: "receipt.png", content_type: "image/png" })).body.result.structuredContent
	await fetch(upload.upload_url, { method: "PUT", body: png })
	const path = sql(db => db.query("SELECT path FROM mcp_uploads WHERE id = ?").get(upload.image_id)) as { path: string }
	expect((await server.call(`/api/users/${user.body.id}`, { method: "DELETE" })).response.status).toBe(204)
	expect((await tool(connection.access_token, "list_receipts")).response.status).toBe(401)
	expect(sql(db => db.query("SELECT grant_id FROM mcp_uploads WHERE id = ?").get(upload.image_id))).toEqual({ grant_id: null })
	sql(db => db.query("UPDATE mcp_uploads SET expires_at = '2000-01-01T00:00:00Z' WHERE id = ?").run(upload.image_id))
	const admin = await connect()
	await tool(admin.access_token, "prepare_receipt_image_upload", { filename: "next.png", content_type: "image/png" })
	expect(existsSync(join(server.filesPath, path.path))).toBe(false)
}, 20000)

test("create_product MCP tool discovers metadata, creates products, validates input and handles duplicate barcodes", async () => {
	server = await TestServer.start()
	const { access_token: token } = await connect("products:read products:write inventory:write shopping_lists:read shopping_lists:write")
	const sdk = new Client({ name: "test", version: "1" })
	let basicId = 0
	try {
		await sdk.connect(new StreamableHTTPClientTransport(new URL(`${server.baseUrl}/mcp`), { requestInit: { headers: { Authorization: `Bearer ${token}` } } }))
		const { tools } = await sdk.listTools()
		const resourceMetadata = await (await fetch(`${server.baseUrl}/.well-known/oauth-protected-resource/mcp`)).json() as { scopes_supported: string[] }
		const advertisedScopes = new Set(tools.flatMap(item => ((item._meta as { securitySchemes?: Array<{ scopes?: string[] }> } | undefined)?.securitySchemes ?? []).flatMap(scheme => scheme.scopes ?? [])))
		for (const scope of resourceMetadata.scopes_supported) expect(advertisedScopes.has(scope)).toBe(true)
		const createProductTool = tools.find(item => item.name === "create_product")
		expect(createProductTool).toBeDefined()
		expect(createProductTool!.annotations).toMatchObject({ readOnlyHint: false, destructiveHint: false, openWorldHint: false })
		expect((createProductTool!._meta as any)?.securitySchemes).toEqual([{ type: "oauth2", scopes: ["products:write"] }])
		expect(createProductTool!.inputSchema).toMatchObject({ required: ["name", "category", "is_perishable"], additionalProperties: false })
		const basic = await sdk.callTool({ name: "create_product", arguments: { name: "  Whole Milk  ", category: "  Dairy  ", barcode: null, default_unit: null, is_perishable: true, ingredient_id: null } })
		expect(basic.isError).not.toBe(true)
		expect(basic.structuredContent).toMatchObject({ name: "Whole Milk", category: "Dairy", barcode: null, default_unit: null, is_perishable: true, ingredient_id: null, ingredient: null })
		basicId = (basic.structuredContent as { id: number }).id
	} finally {
		await sdk.close()
	}
	const ingredientId = sql(db => {
		const now = "2026-10-01T00:00:00Z"
		return Number(db.query("INSERT INTO ingredients (name, default_unit, created_at, updated_at) VALUES (?, ?, ?, ?)").run("Oats", "g", now, now).lastInsertRowid)
	})
	const detailed = await tool(token, "create_product", { name: "Rolled Oats", category: "Grains", barcode: "  6414893400012  ", default_unit: "g", is_perishable: false, ingredient_id: ingredientId })
	expect(detailed.body.result.isError).not.toBe(true)
	const detailedId = detailed.body.result.structuredContent.id as number
	expect(detailed.body.result.structuredContent).toMatchObject({ name: "Rolled Oats", category: "Grains", barcode: "6414893400012", default_unit: "g", is_perishable: false, ingredient_id: ingredientId, ingredient: { id: ingredientId, name: "Oats", default_unit: "g" } })
	expect((await tool(token, "search_products", { query: "Whole" })).body.result.structuredContent.products).toMatchObject([{ id: basicId, name: "Whole Milk" }])
	expect((await tool(token, "search_products", { barcode: "6414893400012" })).body.result.structuredContent.products).toMatchObject([{ id: detailedId, name: "Rolled Oats" }])
	const receiptOnly = await connect("receipts:read receipts:write products:read")
	const receipt = await tool(receiptOnly.access_token, "create_receipt", { store_name: "Corner Market", purchased_at: "2026-10-01T12:00:00Z", currency: "EUR", total_amount: 3.5, idempotency_key: "use-created-product", lines: [{ product_id: detailedId, quantity: 1, unit: "g", unit_price: 3.5, line_total: 3.5 }] })
	expect(receipt.body.result.isError).not.toBe(true)
	expect(receipt.body.result.structuredContent.receipt_items[0].product_id).toBe(detailedId)
	const appended = await tool(receiptOnly.access_token, "add_receipt_lines", { receipt_id: receipt.body.result.structuredContent.id, idempotency_key: "append-created-product", lines: [{ product_id: basicId, quantity: 1, unit: "l", unit_price: 1.5, line_total: 1.5 }] })
	expect(appended.body.result.isError).not.toBe(true)
	expect(appended.body.result.structuredContent.receipt_items.map((line: any) => line.product_id)).toEqual([detailedId, basicId])
	const inventoryItem = await tool(token, "create_inventory_item", { name: "Rolled Oats", quantity: 500, unit: "g", product_id: detailedId, ingredient_id: ingredientId })
	expect(inventoryItem.body.result.isError).not.toBe(true)
	expect(inventoryItem.body.result.structuredContent.product_id).toBe(detailedId)
	const listId = (await tool(token, "create_shopping_list", { name: "Groceries" })).body.result.structuredContent.id
	const listItem = await tool(token, "create_shopping_list_item", { list_id: listId, name: "Whole Milk", product_id: basicId })
	expect(listItem.body.result.isError).not.toBe(true)
	expect(listItem.body.result.structuredContent.product_id).toBe(basicId)
	const duplicate = await tool(token, "create_product", { name: "Duplicate Oats", category: "Grains", barcode: "  6414893400012  ", is_perishable: false })
	expect(duplicate.body.result.isError).toBe(true)
	expect(duplicate.body.result.content[0].text).toBe("A product with this barcode already exists. Search products and use its product_id.")
	for (const args of [
		{ name: "Bad ref", category: "Food", is_perishable: false, ingredient_id: 999999 },
		{ name: "Bad ref", category: "Food", is_perishable: false, ingredient_id: 0 },
		{ name: "   ", category: "Food", is_perishable: false },
		{ name: "Bread", category: "   ", is_perishable: false },
		{ name: "Bread", category: "Bakery", barcode: "", is_perishable: false },
		{ name: "Bread", category: "Bakery", barcode: "   ", is_perishable: false },
		{ name: "Bread", category: "Bakery", default_unit: "", is_perishable: false },
		{ name: "Bread", category: "Bakery", default_unit: "   ", is_perishable: false },
		{ name: "Bread", category: "Bakery" },
		{ name: "Bread", category: "Bakery", is_perishable: false, extra: true },
	]) expect((await tool(token, "create_product", args)).body.result.isError).toBe(true)
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM products").get())).toEqual({ count: 2 })
}, 30000)

test("products:write enforces OAuth scope, returns step-up challenge and updates live on grant edit", async () => {
	server = await TestServer.start()
	const readOnly = await connect("products:read")
	const receiptWriter = await connect("receipts:read receipts:write products:read")
	for (const token of [readOnly.access_token, receiptWriter.access_token]) {
		const denied = await tool(token, "create_product", { name: "Butter", category: "Dairy", is_perishable: true })
		expect(denied.response.status).toBe(403)
		expect(denied.body).toEqual({ error: "insufficient_scope", scope: "products:write" })
		expect(denied.response.headers.get("www-authenticate")).toContain('error="insufficient_scope"')
		expect(denied.response.headers.get("www-authenticate")).toContain('scope="products:write"')
	}
	const upload = (await tool(receiptWriter.access_token, "prepare_receipt_image_upload", { filename: "receipt.png", content_type: "image/png" })).body.result.structuredContent
	expect((await fetch(upload.upload_url, { method: "PUT", body: png })).status).toBe(200)
	const inlineCreate = { ...receiptInput("step-up-create-receipt"), image_id: upload.image_id }
	const inlineDenied = await tool(receiptWriter.access_token, "create_receipt", inlineCreate)
	expect(inlineDenied.response.status).toBe(200)
	expect(inlineDenied.body.result.isError).toBe(true)
	expect(inlineDenied.body.result._meta?.["mcp/www_authenticate"]?.[0]).toContain('error="insufficient_scope"')
	expect(inlineDenied.body.result._meta?.["mcp/www_authenticate"]?.[0]).toContain('scope="products:write"')
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM receipts").get())).toEqual({ count: 0 })
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM products").get())).toEqual({ count: 0 })
	expect(sql(db => db.query("SELECT consumed FROM mcp_uploads WHERE id = ?").get(upload.image_id))).toEqual({ consumed: 0 })
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM mcp_imports").get())).toEqual({ count: 0 })
	const baselineProductId = sql(db => {
		const now = "2026-10-01T00:00:00Z"
		return Number(db.query("INSERT INTO products (name, category, is_perishable, created_at, updated_at) VALUES (?, ?, ?, ?, ?)").run("Bread", "Bakery", 1, now, now).lastInsertRowid)
	})
	const baselineReceipt = (await tool(receiptWriter.access_token, "create_receipt", { store_name: "Baseline", purchased_at: "2026-10-01T10:00:00Z", currency: "EUR", total_amount: 2, idempotency_key: "baseline-receipt", lines: [{ product_id: baselineProductId, quantity: 1, unit: "pcs", unit_price: 2, line_total: 2 }] })).body.result.structuredContent
	const inlineAppend = { receipt_id: baselineReceipt.id, idempotency_key: "step-up-add-lines", lines: [{ new_product: { name: "Yogurt", category: "Dairy", is_perishable: true }, quantity: 1, unit: "pcs", unit_price: 2, line_total: 2 }] }
	const appendDenied = await tool(receiptWriter.access_token, "add_receipt_lines", inlineAppend)
	expect(appendDenied.response.status).toBe(200)
	expect(appendDenied.body.result.isError).toBe(true)
	expect(appendDenied.body.result._meta?.["mcp/www_authenticate"]?.[0]).toContain('error="insufficient_scope"')
	expect(appendDenied.body.result._meta?.["mcp/www_authenticate"]?.[0]).toContain('scope="products:write"')
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM receipt_items WHERE receipt_id = ?").get(baselineReceipt.id))).toEqual({ count: 1 })
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM products").get())).toEqual({ count: 1 })
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM mcp_imports WHERE key = ?").get("step-up-add-lines"))).toEqual({ count: 0 })
	const grantId = (sql(db => db.query("SELECT grant_id FROM oauth_tokens WHERE hash = ?").get(hash(receiptWriter.access_token))) as { grant_id: string }).grant_id
	const expanded = await server.call<{ scope: string }>(`/api/auth/connections/${grantId}`, { method: "PATCH", body: { scope: "receipts:read receipts:write products:read products:write" } })
	expect(expanded.response.status).toBe(200)
	expect((await tool(receiptWriter.access_token, "get_account")).body.result.structuredContent.scopes).toContain("products:write")
	const retriedCreate = await tool(receiptWriter.access_token, "create_receipt", inlineCreate)
	expect(retriedCreate.body.result.isError).not.toBe(true)
	expect(retriedCreate.body.result.structuredContent.picture_file_id).not.toBeNull()
	expect(retriedCreate.body.result.structuredContent.receipt_items).toHaveLength(1)
	const retriedAppend = await tool(receiptWriter.access_token, "add_receipt_lines", inlineAppend)
	expect(retriedAppend.body.result.isError).not.toBe(true)
	expect(retriedAppend.body.result.structuredContent.receipt_items).toHaveLength(2)
	const created = await tool(receiptWriter.access_token, "create_product", { name: "Butter", category: "Dairy", is_perishable: true })
	expect(created.response.status).toBe(200)
	expect(created.body.result.isError).not.toBe(true)
	expect(created.body.result.structuredContent.name).toBe("Butter")
	for (const badScope of ["inventory:write", ""]) {
		expect((await postForm("/oauth/token", { grant_type: "refresh_token", refresh_token: receiptWriter.refresh_token, client_id: receiptWriter.client_id, resource: `${server.baseUrl}/mcp`, scope: badScope })).status).toBe(400)
	}
	const refreshed = await postForm("/oauth/token", { grant_type: "refresh_token", refresh_token: receiptWriter.refresh_token, client_id: receiptWriter.client_id, resource: `${server.baseUrl}/mcp`, scope: "products:read receipts:read receipts:write" })
	expect(refreshed.status).toBe(200)
	const nextTokens = await refreshed.json() as { access_token: string; refresh_token: string; scope: string }
	expect(nextTokens.scope.split(" ")).toContain("products:write")
	const shrunk = await server.call<{ scope: string }>(`/api/auth/connections/${grantId}`, { method: "PATCH", body: { scope: "receipts:read receipts:write products:read" } })
	expect(shrunk.response.status).toBe(200)
	const revoked = await tool(nextTokens.access_token, "create_product", { name: "Cheese", category: "Dairy", is_perishable: true })
	expect(revoked.response.status).toBe(403)
	expect(revoked.body).toEqual({ error: "insufficient_scope", scope: "products:write" })
	expect((await postForm("/oauth/token", { grant_type: "refresh_token", refresh_token: nextTokens.refresh_token, client_id: receiptWriter.client_id, resource: `${server.baseUrl}/mcp`, scope: "products:write" })).status).toBe(400)
}, 30000)

test("todo MCP tools discover metadata, manage lists and todos, filter due dates and match REST state", async () => {
	server = await TestServer.start()
	const { access_token: token } = await connect("todos:read todos:write")
	const sdk = new Client({ name: "test", version: "1" })
	const readTools = ["list_todo_lists", "get_todo_list", "list_todos", "get_todo", "list_todo_list_members"]
	const writeTools = ["create_todo_list", "rename_todo_list", "set_todo_list_visibility", "create_todo", "update_todo", "share_todo_list", "set_todo_list_member_role"]
	const destructiveTools = ["delete_todo_list", "delete_todo", "remove_todo_list_member"]
	let homeId = 0
	let workId = 0
	let payBillsId = 0
	try {
		await sdk.connect(new StreamableHTTPClientTransport(new URL(`${server.baseUrl}/mcp`), { requestInit: { headers: { Authorization: `Bearer ${token}` } } }))
		const { tools } = await sdk.listTools()
		const byName = (name: string) => tools.find(item => item.name === name)!
		for (const name of readTools) {
			expect(byName(name)).toBeDefined()
			expect(byName(name).annotations).toMatchObject({ readOnlyHint: true, destructiveHint: false, openWorldHint: false })
			expect((byName(name)._meta as any)?.securitySchemes).toEqual([{ type: "oauth2", scopes: ["todos:read"] }])
		}
		for (const name of writeTools) {
			expect(byName(name)).toBeDefined()
			expect(byName(name).annotations).toMatchObject({ readOnlyHint: false, destructiveHint: false, openWorldHint: false })
			expect((byName(name)._meta as any)?.securitySchemes).toEqual([{ type: "oauth2", scopes: ["todos:write"] }])
		}
		for (const name of destructiveTools) {
			expect(byName(name)).toBeDefined()
			expect(byName(name).annotations).toMatchObject({ readOnlyHint: false, destructiveHint: true, openWorldHint: false })
			expect((byName(name)._meta as any)?.securitySchemes).toEqual([{ type: "oauth2", scopes: ["todos:write"] }])
		}
		const home = await sdk.callTool({ name: "create_todo_list", arguments: { name: "Home" } })
		expect(home.isError).not.toBe(true)
		expect(home.structuredContent).toMatchObject({ name: "Home", role: "editor", hidden: false })
		homeId = (home.structuredContent as { id: number }).id
		const work = await sdk.callTool({ name: "create_todo_list", arguments: { name: "Work" } })
		expect(work.isError).not.toBe(true)
		workId = (work.structuredContent as { id: number }).id
		const payBills = await sdk.callTool({ name: "create_todo", arguments: { list_id: homeId, title: "  Pay bills  ", notes: "Electricity", due_at: "2026-12-21T12:00:00+03:00" } })
		expect(payBills.isError).not.toBe(true)
		expect(payBills.structuredContent).toMatchObject({ todo_list_id: homeId, title: "Pay bills", notes: "Electricity", status: "open", due_at: "2026-12-21T12:00:00+03:00", completed_at: null })
		payBillsId = (payBills.structuredContent as { id: number }).id
	} finally {
		await sdk.close()
	}
	const listPage1 = (await tool(token, "list_todo_lists", { limit: 1 })).body.result.structuredContent
	expect(listPage1.todo_lists).toMatchObject([{ id: workId, name: "Work", role: "editor", hidden: false }])
	expect(listPage1.next_before_id).toBe(workId)
	const listPage2 = (await tool(token, "list_todo_lists", { limit: 1, before_id: listPage1.next_before_id })).body.result.structuredContent
	expect(listPage2.todo_lists).toMatchObject([{ id: homeId, name: "Home", role: "editor", hidden: false }])
	expect(listPage2.next_before_id).toBeNull()
	expect((await tool(token, "get_todo_list", { list_id: homeId })).body.result.structuredContent).toMatchObject({ id: homeId, name: "Home", role: "editor", hidden: false, members: [{ role: "editor" }] })
	const buyMilk = (await tool(token, "create_todo", { list_id: homeId, title: "Buy milk" })).body.result.structuredContent
	const sendReport = (await tool(token, "create_todo", { list_id: workId, title: "Send report", due_at: "2026-12-21T10:00:00Z" })).body.result.structuredContent
	const sameDue = (await tool(token, "create_todo", { list_id: workId, title: "Equal instant", due_at: "2026-12-21T09:00:00Z" })).body.result.structuredContent
	const doneTodo = (await tool(token, "create_todo", { list_id: workId, title: "Already done", status: "done", completed_at: "2026-12-19T07:00:00Z" })).body.result.structuredContent
	expect(doneTodo).toMatchObject({ status: "done", completed_at: "2026-12-19T07:00:00Z" })
	expect((await tool(token, "list_todos")).body.result.structuredContent.todos.map((item: any) => item.id)).toEqual([sameDue.id, sendReport.id, buyMilk.id, payBillsId])
	const homePage1 = (await tool(token, "list_todos", { list_id: homeId, limit: 1 })).body.result.structuredContent
	expect(homePage1.todos.map((item: any) => item.id)).toEqual([buyMilk.id])
	expect(homePage1.next_before_id).toBe(buyMilk.id)
	expect((await tool(token, "list_todos", { list_id: homeId, limit: 1, before_id: homePage1.next_before_id })).body.result.structuredContent).toMatchObject({ todos: [{ id: payBillsId }], next_before_id: null })
	expect((await tool(token, "list_todos", { status: "done" })).body.result.structuredContent.todos.map((item: any) => item.id)).toEqual([doneTodo.id])
	expect((await tool(token, "list_todos", { query: "milk" })).body.result.structuredContent.todos.map((item: any) => item.id)).toEqual([buyMilk.id])
	sql(db => {
		const now = "2026-12-20T00:00:00Z"
		const insert = db.query("INSERT INTO todos (todo_list_id, title, status, due_at, created_at, updated_at) VALUES (?, ?, 1, '2027-01-01T00:00:00Z', ?, ?)")
		for (let i = 0; i < 60; i++) insert.run(workId, `Noise ${i}`, now, now)
	})
	const duePage1 = (await tool(token, "list_todos", { due_after: "2026-12-21T09:00:00Z", due_before: "2026-12-21T09:00:00Z", limit: 1 })).body.result.structuredContent
	expect(duePage1.todos.map((item: any) => item.id)).toEqual([sameDue.id])
	expect(duePage1.next_before_id).toBe(sameDue.id)
	expect((await tool(token, "list_todos", { due_after: "2026-12-21T09:00:00Z", due_before: "2026-12-21T09:00:00Z", limit: 1, before_id: duePage1.next_before_id })).body.result.structuredContent).toMatchObject({ todos: [{ id: payBillsId }], next_before_id: null })
	expect((await tool(token, "list_todos", { due_after: "2026-12-21T09:30:00Z", due_before: "2026-12-21T12:00:00Z" })).body.result.structuredContent.todos.map((item: any) => item.id)).toEqual([sendReport.id])
	sql(db => db.query("DELETE FROM todos WHERE title LIKE 'Noise %'").run())
	expect((await tool(token, "get_todo", { todo_id: payBillsId })).body.result.structuredContent).toMatchObject({ id: payBillsId, title: "Pay bills", notes: "Electricity", status: "open" })
	const completed = (await tool(token, "update_todo", { todo_id: payBillsId, changes: { title: "Pay electric bill", notes: "Paid online", due_at: "2026-12-22T09:00:00Z", status: "done" } })).body.result.structuredContent
	expect(completed).toMatchObject({ title: "Pay electric bill", notes: "Paid online", due_at: "2026-12-22T09:00:00Z", status: "done" })
	expect(completed.completed_at).not.toBeNull()
	const repeatedDone = (await tool(token, "update_todo", { todo_id: payBillsId, changes: { title: "Pay electric bill again", status: "done" } })).body.result.structuredContent
	expect(repeatedDone).toMatchObject({ title: "Pay electric bill again", status: "done", completed_at: completed.completed_at })
	const cleared = (await tool(token, "update_todo", { todo_id: payBillsId, changes: { notes: null, due_at: null } })).body.result.structuredContent
	expect(cleared).toMatchObject({ notes: null, due_at: null, status: "done", completed_at: completed.completed_at })
	const archived = (await tool(token, "update_todo", { todo_id: payBillsId, changes: { status: "archived" } })).body.result.structuredContent
	expect(archived).toMatchObject({ status: "archived", completed_at: completed.completed_at })
	expect((await tool(token, "list_todos", { status: "archived" })).body.result.structuredContent.todos.map((item: any) => item.id)).toEqual([payBillsId])
	expect((await tool(token, "list_todos", { status: "all" })).body.result.structuredContent.todos).toHaveLength(5)
	const reopened = (await tool(token, "update_todo", { todo_id: payBillsId, changes: { status: "open" } })).body.result.structuredContent
	expect(reopened).toMatchObject({ status: "open", completed_at: null })
	const explicitDone = (await tool(token, "update_todo", { todo_id: payBillsId, changes: { status: "done", completed_at: "2026-12-20T08:00:00Z" } })).body.result.structuredContent
	expect(explicitDone).toMatchObject({ status: "done", completed_at: "2026-12-20T08:00:00Z" })
	const restLists = await server.call<Array<{ id: number; name: string }>>("/api/todo-lists")
	expect(restLists.response.status).toBe(200)
	expect(restLists.body.map(item => item.name)).toEqual(["Home", "Work"])
	const restTodos = await server.call<Array<{ id: number; status: number; completed_at: string | null }>>("/api/todos")
	expect(restTodos.response.status).toBe(200)
	expect(restTodos.body.find(item => item.id === payBillsId)).toMatchObject({ status: 2, completed_at: "2026-12-20T08:00:00Z" })
	expect((await tool(token, "rename_todo_list", { list_id: homeId, name: "Household" })).body.result.structuredContent.name).toBe("Household")
	expect((await tool(token, "delete_todo", { todo_id: buyMilk.id })).body.result.structuredContent.success).toBe(true)
	expect((await tool(token, "get_todo", { todo_id: buyMilk.id })).body.result.isError).toBe(true)
	await server.call("/api/users", { method: "POST", body: { name: "Cascade", username: "cascade", password: "cascade-password" } })
	expect((await tool(token, "share_todo_list", { list_id: workId, username: "cascade", role: "viewer" })).body.result.structuredContent.members).toHaveLength(2)
	expect((await tool(token, "delete_todo_list", { list_id: workId })).body.result.structuredContent.success).toBe(true)
	expect((await tool(token, "get_todo_list", { list_id: workId })).body.result.isError).toBe(true)
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM todos WHERE todo_list_id = ?").get(workId))).toEqual({ count: 0 })
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM todo_list_members WHERE todo_list_id = ?").get(workId))).toEqual({ count: 0 })
}, 30000)

test("todo list MCP visibility persists per member, supports filtering and requires write scope", async () => {
	server = await TestServer.start()
	const owner = await connect("todos:read todos:write")
	const token = owner.access_token
	const created = (await tool(token, "create_todo_list", { name: "Shared" })).body.result.structuredContent
	const listId = created.id
	expect(created.hidden).toBe(false)
	const visibleId = (await tool(token, "create_todo_list", { name: "Visible" })).body.result.structuredContent.id
	const archiveId = (await tool(token, "create_todo_list", { name: "Archived" })).body.result.structuredContent.id
	const todoId = (await tool(token, "create_todo", { list_id: listId, title: "Milk" })).body.result.structuredContent.id
	const guestUser = await server.call<{ id: number }>("/api/users", { method: "POST", body: { name: "Guest", username: "guest", password: "guest" } })
	expect(guestUser.response.status).toBe(201)
	const login = await server.call("/api/auth/login", { method: "POST", body: { username: "guest", password: "guest" } })
	const cookie = login.response.headers.get("set-cookie")!.split(";")[0]!
	const guest = await connect("todos:read todos:write", cookie)
	const readOnly = await connect("todos:read", cookie)
	const visibility = (accessToken: string, id: number, hidden: boolean) => tool(accessToken, "set_todo_list_visibility", { list_id: id, hidden })
	expect((await visibility(guest.access_token, listId, true)).body.result.isError).toBe(true)
	expect((await visibility(token, 999999, true)).body.result.isError).toBe(true)
	await tool(token, "share_todo_list", { list_id: listId, username: "guest", role: "viewer" })
	const deniedReadOnly = await visibility(readOnly.access_token, listId, true)
	expect(deniedReadOnly.response.status).toBe(403)
	expect(deniedReadOnly.body).toEqual({ error: "insufficient_scope", scope: "todos:write" })
	for (const args of [{ list_id: listId }, { list_id: listId, hidden: "true" }, { list_id: listId, hidden: null }, { list_id: listId, hidden: true, user_id: guestUser.body.id }]) {
		expect((await tool(guest.access_token, "set_todo_list_visibility", args)).body.result.isError).toBe(true)
	}
	expect((await tool(guest.access_token, "get_todo_list", { list_id: listId })).body.result.structuredContent.hidden).toBe(false)
	expect((await visibility(guest.access_token, listId, true)).body.result.structuredContent).toMatchObject({ id: listId, hidden: true, role: "viewer" })
	expect((await tool(guest.access_token, "list_todo_lists", { hidden: true })).body.result.structuredContent.todo_lists).toMatchObject([{ id: listId, hidden: true }])
	expect((await tool(guest.access_token, "list_todo_lists", { hidden: false })).body.result.structuredContent.todo_lists).toEqual([])
	expect((await tool(guest.access_token, "get_todo_list", { list_id: listId })).body.result.structuredContent.hidden).toBe(true)
	expect((await tool(token, "get_todo_list", { list_id: listId })).body.result.structuredContent.hidden).toBe(false)
	expect((await server.call<{ hidden: boolean }>(`/api/todo-lists/${listId}`, { headers: { Cookie: cookie } })).body.hidden).toBe(true)
	expect((await tool(guest.access_token, "get_todo", { todo_id: todoId })).body.result.structuredContent.title).toBe("Milk")
	expect((await visibility(token, listId, true)).body.result.structuredContent.hidden).toBe(true)
	expect((await visibility(token, archiveId, true)).body.result.structuredContent.hidden).toBe(true)
	expect((await tool(token, "list_todo_lists", { hidden: false })).body.result.structuredContent.todo_lists.map((list: any) => list.id)).toEqual([visibleId])
	const firstPage = (await tool(token, "list_todo_lists", { hidden: true, limit: 1 })).body.result.structuredContent
	expect(firstPage.todo_lists.map((list: any) => list.id)).toEqual([archiveId])
	expect(firstPage.next_before_id).toBe(archiveId)
	const secondPage = (await tool(token, "list_todo_lists", { hidden: true, limit: 1, before_id: firstPage.next_before_id })).body.result.structuredContent
	expect(secondPage.todo_lists.map((list: any) => list.id)).toEqual([listId])
	expect(secondPage.next_before_id).toBeNull()
	expect((await visibility(guest.access_token, listId, false)).body.result.structuredContent.hidden).toBe(false)
	expect((await tool(token, "get_todo_list", { list_id: listId })).body.result.structuredContent.hidden).toBe(true)
	expect((await tool(token, "get_todo_list", { list_id: listId })).body.result.structuredContent.members.every((member: any) => !("hidden" in member))).toBe(true)
}, 30000)

test("todo MCP enforces privacy, viewer vs editor roles, sharing, OAuth scopes and live grant edits", async () => {
	server = await TestServer.start()
	const owner = await connect("todos:read todos:write")
	const ownerId = (await tool(owner.access_token, "get_account")).body.result.structuredContent.user.id
	const sharedId = (await tool(owner.access_token, "create_todo_list", { name: "Shared" })).body.result.structuredContent.id
	const privateId = (await tool(owner.access_token, "create_todo_list", { name: "Private" })).body.result.structuredContent.id
	const sharedTodoId = (await tool(owner.access_token, "create_todo", { list_id: sharedId, title: "Eggs" })).body.result.structuredContent.id
	const privateTodoId = (await tool(owner.access_token, "create_todo", { list_id: privateId, title: "Secret" })).body.result.structuredContent.id
	const createdUser = await server.call<{ id: number }>("/api/users", { method: "POST", body: { name: "Guest", username: "guest", password: "guest" } })
	expect(createdUser.response.status).toBe(201)
	const guestId = createdUser.body.id
	const login = await server.call("/api/auth/login", { method: "POST", body: { username: "guest", password: "guest" } })
	const cookie = login.response.headers.get("set-cookie")!.split(";")[0]!
	const guest = await connect("todos:read todos:write", cookie)
	const readOnly = await connect("todos:read", cookie)
	const unrelated = await connect("receipts:read", cookie)
	const reads = [
		{ name: "list_todo_lists", args: {} },
		{ name: "get_todo_list", args: { list_id: sharedId } },
		{ name: "list_todos", args: {} },
		{ name: "get_todo", args: { todo_id: sharedTodoId } },
		{ name: "list_todo_list_members", args: { list_id: sharedId } },
	]
	for (const { name, args } of reads) {
		const denied = await tool(unrelated.access_token, name, args)
		expect(denied.response.status).toBe(403)
		expect(denied.body).toEqual({ error: "insufficient_scope", scope: "todos:read" })
	}
	const writes = [
		{ name: "create_todo_list", args: { name: "No" } },
		{ name: "rename_todo_list", args: { list_id: sharedId, name: "Changed" } },
		{ name: "set_todo_list_visibility", args: { list_id: sharedId, hidden: true } },
		{ name: "delete_todo_list", args: { list_id: sharedId } },
		{ name: "create_todo", args: { list_id: sharedId, title: "Bread" } },
		{ name: "update_todo", args: { todo_id: sharedTodoId, changes: { title: "Changed" } } },
		{ name: "delete_todo", args: { todo_id: sharedTodoId } },
		{ name: "share_todo_list", args: { list_id: sharedId, username: "test", role: "editor" } },
		{ name: "set_todo_list_member_role", args: { list_id: sharedId, user_id: ownerId, role: "viewer" } },
		{ name: "remove_todo_list_member", args: { list_id: sharedId, user_id: ownerId } },
	]
	for (const { name, args } of writes) {
		const denied = await tool(readOnly.access_token, name, args)
		expect(denied.response.status).toBe(403)
		expect(denied.body).toEqual({ error: "insufficient_scope", scope: "todos:write" })
	}
	expect((await tool(guest.access_token, "list_todo_lists")).body.result.structuredContent.todo_lists).toEqual([])
	expect((await tool(guest.access_token, "list_todos")).body.result.structuredContent.todos).toEqual([])
	for (const { name, args } of [
		{ name: "get_todo_list", args: { list_id: sharedId } },
		{ name: "get_todo", args: { todo_id: sharedTodoId } },
		{ name: "list_todo_list_members", args: { list_id: sharedId } },
		{ name: "list_todos", args: { list_id: sharedId } },
		{ name: "create_todo", args: { list_id: sharedId, title: "No" } },
		{ name: "update_todo", args: { todo_id: sharedTodoId, changes: { title: "No" } } },
		{ name: "delete_todo", args: { todo_id: sharedTodoId } },
		{ name: "rename_todo_list", args: { list_id: sharedId, name: "No" } },
		{ name: "delete_todo_list", args: { list_id: sharedId } },
	]) expect((await tool(guest.access_token, name, args)).body.result.isError).toBe(true)
	expect((await tool(owner.access_token, "share_todo_list", { list_id: sharedId, username: "guest", role: "viewer" })).body.result.structuredContent.members).toHaveLength(2)
	expect((await tool(guest.access_token, "list_todo_lists")).body.result.structuredContent.todo_lists).toMatchObject([{ id: sharedId, role: "viewer" }])
	expect((await tool(guest.access_token, "get_todo_list", { list_id: sharedId })).body.result.structuredContent.role).toBe("viewer")
	expect((await tool(guest.access_token, "list_todos")).body.result.structuredContent.todos.map((item: any) => item.id)).toEqual([sharedTodoId])
	expect((await tool(guest.access_token, "get_todo", { todo_id: sharedTodoId })).body.result.structuredContent.title).toBe("Eggs")
	expect((await tool(guest.access_token, "list_todo_list_members", { list_id: sharedId })).body.result.structuredContent.members).toHaveLength(2)
	expect((await tool(guest.access_token, "get_todo_list", { list_id: privateId })).body.result.isError).toBe(true)
	for (const [name, privateArgs, missingArgs] of [
		["get_todo", { todo_id: privateTodoId }, { todo_id: 999999 }],
		["update_todo", { todo_id: privateTodoId, changes: { title: "No" } }, { todo_id: 999999, changes: { title: "No" } }],
		["delete_todo", { todo_id: privateTodoId }, { todo_id: 999999 }],
	] as const) {
		const inaccessible = await tool(guest.access_token, name, privateArgs)
		const missing = await tool(guest.access_token, name, missingArgs)
		expect(inaccessible.body.result.isError).toBe(true)
		expect(missing.body.result.isError).toBe(true)
		expect(inaccessible.body.result.content[0].text).toBe("Todo not found")
		expect(missing.body.result.content[0].text).toBe("Todo not found")
	}
	for (const { name, args } of writes.filter(entry => !["create_todo_list", "set_todo_list_visibility"].includes(entry.name))) {
		const denied = await tool(guest.access_token, name, args)
		expect(denied.response.status).toBe(200)
		expect(denied.body.result.isError).toBe(true)
		expect(denied.body.result.content[0].text).toBe("Editor access required")
	}
	expect((await tool(owner.access_token, "get_todo", { todo_id: sharedTodoId })).body.result.structuredContent).toMatchObject({ title: "Eggs", status: "open" })
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM todos WHERE todo_list_id = ?").get(sharedId))).toEqual({ count: 1 })
	expect((await tool(owner.access_token, "set_todo_list_member_role", { list_id: sharedId, user_id: guestId, role: "editor" })).body.result.structuredContent.members).toMatchObject([{ role: "editor" }, { role: "editor" }])
	const added = (await tool(guest.access_token, "create_todo", { list_id: sharedId, title: "Allowed" })).body.result.structuredContent
	expect(added.title).toBe("Allowed")
	expect((await tool(guest.access_token, "update_todo", { todo_id: added.id, changes: { status: "done" } })).body.result.structuredContent.status).toBe("done")
	expect((await tool(owner.access_token, "set_todo_list_member_role", { list_id: sharedId, user_id: ownerId, role: "viewer" })).body.result.isError).toBe(true)
	expect((await tool(owner.access_token, "remove_todo_list_member", { list_id: sharedId, user_id: ownerId })).body.result.isError).toBe(true)
	expect((await tool(owner.access_token, "remove_todo_list_member", { list_id: sharedId, user_id: guestId })).body.result.structuredContent.success).toBe(true)
	expect((await tool(guest.access_token, "list_todo_lists")).body.result.structuredContent.todo_lists).toEqual([])
	const grantId = (sql(db => db.query("SELECT grant_id FROM oauth_tokens WHERE hash = ?").get(hash(unrelated.access_token))) as { grant_id: string }).grant_id
	const expanded = await server.call<{ scope: string }>(`/api/auth/connections/${grantId}`, { method: "PATCH", headers: { Cookie: cookie }, body: { scope: "receipts:read todos:read todos:write" } })
	expect(expanded.response.status).toBe(200)
	expect((await tool(unrelated.access_token, "list_todo_lists")).body.result.structuredContent.todo_lists).toEqual([])
	expect((await tool(unrelated.access_token, "create_todo_list", { name: "Expanded" })).body.result.structuredContent.name).toBe("Expanded")
}, 30000)

test("todo MCP rejects invalid inputs, duplicate sharing and missing resources without mutating data", async () => {
	server = await TestServer.start()
	const { access_token: token } = await connect("todos:read todos:write")
	const ownerId = (await tool(token, "get_account")).body.result.structuredContent.user.id
	const listId = (await tool(token, "create_todo_list", { name: "Shared" })).body.result.structuredContent.id
	const created = await server.call<{ id: number }>("/api/users", { method: "POST", body: { name: "Guest", username: "guest", password: "guest" } })
	expect(created.response.status).toBe(201)
	for (const args of [{ name: "   " }, { name: "Valid", extra: true }]) expect((await tool(token, "create_todo_list", args)).body.result.isError).toBe(true)
	for (const args of [
		{ list_id: listId, title: "   " },
		{ list_id: listId, title: "Bad due", due_at: "tomorrow" },
		{ list_id: listId, title: "Bad status", status: "pending" },
		{ list_id: 999999, title: "Missing list" },
	]) expect((await tool(token, "create_todo", args)).body.result.isError).toBe(true)
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM todos").get())).toEqual({ count: 0 })
	const todoId = (await tool(token, "create_todo", { list_id: listId, title: "Keep me" })).body.result.structuredContent.id
	for (const changes of [{}, { title: "   " }, { status: "cancelled" }, { due_at: "bad" }, { extra: true }]) {
		expect((await tool(token, "update_todo", { todo_id: todoId, changes })).body.result.isError).toBe(true)
	}
	expect((await tool(token, "get_todo", { todo_id: todoId })).body.result.structuredContent).toMatchObject({ title: "Keep me", status: "open", due_at: null })
	for (const args of [{ limit: 101 }, { status: "cancelled" }, { due_after: "bad" }, { list_id: 999999 }]) expect((await tool(token, "list_todos", args)).body.result.isError).toBe(true)
	expect((await tool(token, "list_todo_lists", { hidden: "true" })).body.result.isError).toBe(true)
	expect((await tool(token, "share_todo_list", { list_id: listId, username: "guest", role: "viewer" })).body.result.structuredContent.members).toHaveLength(2)
	for (const args of [
		{ list_id: listId, username: "guest", role: "editor" },
		{ list_id: listId, username: "missing", role: "viewer" },
		{ list_id: listId, username: "test", role: "invalid" },
	]) expect((await tool(token, "share_todo_list", args)).body.result.isError).toBe(true)
	for (const args of [
		{ list_id: listId, user_id: ownerId, role: "viewer" },
		{ list_id: listId, user_id: 999999, role: "editor" },
		{ list_id: listId, user_id: created.body.id, role: "invalid" },
	]) expect((await tool(token, "set_todo_list_member_role", args)).body.result.isError).toBe(true)
	expect((await tool(token, "remove_todo_list_member", { list_id: listId, user_id: 999999 })).body.result.isError).toBe(true)
	for (const { name, args } of [
		{ name: "get_todo_list", args: { list_id: 999999 } },
		{ name: "rename_todo_list", args: { list_id: 999999, name: "No" } },
		{ name: "delete_todo_list", args: { list_id: 999999 } },
		{ name: "list_todo_list_members", args: { list_id: 999999 } },
		{ name: "get_todo", args: { todo_id: 999999 } },
		{ name: "update_todo", args: { todo_id: 999999, changes: { title: "No" } } },
		{ name: "delete_todo", args: { todo_id: 999999 } },
	]) expect((await tool(token, name, args)).body.result.isError).toBe(true)
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM todo_lists").get())).toEqual({ count: 2 })
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM todos").get())).toEqual({ count: 1 })
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM todo_list_members WHERE todo_list_id = ?").get(listId))).toEqual({ count: 2 })
}, 30000)

test("todo MCP write-only grants hide unread data and concurrent membership changes stay safe", async () => {
	server = await TestServer.start()
	const owner = await connect("todos:read todos:write")
	const ownerId = (await tool(owner.access_token, "get_account")).body.result.structuredContent.user.id
	const listId = (await tool(owner.access_token, "create_todo_list", { name: "Secret List" })).body.result.structuredContent.id
	const todo = (await tool(owner.access_token, "create_todo", { list_id: listId, title: "Secret title", notes: "Secret notes", due_at: "2026-12-25T10:00:00Z", status: "done", completed_at: "2026-12-20T07:00:00Z" })).body.result.structuredContent
	const users: Record<string, { id: number; cookie: string }> = {}
	for (const username of ["guest", "editor2", "bob", "charlie"]) {
		const created = await server.call<{ id: number }>("/api/users", { method: "POST", body: { name: username, username, password: `${username}-password` } })
		expect(created.response.status).toBe(201)
		const login = await server.call("/api/auth/login", { method: "POST", body: { username, password: `${username}-password` } })
		users[username] = { id: created.body.id, cookie: login.response.headers.get("set-cookie")!.split(";")[0]! }
	}
	await tool(owner.access_token, "share_todo_list", { list_id: listId, username: "guest", role: "viewer" })
	await tool(owner.access_token, "share_todo_list", { list_id: listId, username: "editor2", role: "editor" })
	const guestWriteOnly = await connect("todos:write", users.guest!.cookie)
	const editorWriteOnly = await connect("todos:write", users.editor2!.cookie)
	for (const token of [guestWriteOnly.access_token, editorWriteOnly.access_token]) {
		for (const [name, args] of [
			["list_todo_lists", {}],
			["get_todo_list", { list_id: listId }],
			["list_todos", {}],
			["get_todo", { todo_id: todo.id }],
			["list_todo_list_members", { list_id: listId }],
		] as const) {
			const denied = await tool(token, name, args)
			expect(denied.response.status).toBe(403)
			expect(denied.body).toEqual({ error: "insufficient_scope", scope: "todos:read" })
		}
	}
	const hidden = (await tool(guestWriteOnly.access_token, "set_todo_list_visibility", { list_id: listId, hidden: true })).body.result.structuredContent
	expect(hidden).toEqual({ id: listId, role: "viewer", hidden: true })
	const renamed = (await tool(editorWriteOnly.access_token, "rename_todo_list", { list_id: listId, name: "Renamed Secret" })).body.result.structuredContent
	expect(renamed).toMatchObject({ id: listId, name: "Renamed Secret" })
	expect("members" in renamed).toBe(false)
	const repeatedDone = (await tool(editorWriteOnly.access_token, "update_todo", { todo_id: todo.id, changes: { status: "done" } })).body.result.structuredContent
	expect(Object.keys(repeatedDone).sort()).toEqual(["id", "status", "updated_at"])
	expect(repeatedDone).toMatchObject({ id: todo.id, status: "done" })
	const openTodo = (await tool(owner.access_token, "create_todo", { list_id: listId, title: "Open secret", status: "open" })).body.result.structuredContent
	const alreadyOpenTodo = (await tool(owner.access_token, "create_todo", { list_id: listId, title: "Already open", status: "open" })).body.result.structuredContent
	const transitionedDone = (await tool(editorWriteOnly.access_token, "update_todo", { todo_id: openTodo.id, changes: { status: "done" } })).body.result.structuredContent
	expect(Object.keys(transitionedDone).sort()).toEqual(["id", "status", "updated_at"])
	expect(transitionedDone).toMatchObject({ id: openTodo.id, status: "done" })
	for (const id of [openTodo.id, alreadyOpenTodo.id]) {
		const reopenedWriteOnly = (await tool(editorWriteOnly.access_token, "update_todo", { todo_id: id, changes: { status: "open" } })).body.result.structuredContent
		expect(Object.keys(reopenedWriteOnly).sort()).toEqual(["id", "status", "updated_at"])
		expect(reopenedWriteOnly).toMatchObject({ id, status: "open" })
	}
	const explicitWriteOnly = (await tool(editorWriteOnly.access_token, "update_todo", { todo_id: openTodo.id, changes: { status: "done", completed_at: "2026-12-20T09:00:00Z" } })).body.result.structuredContent
	expect(explicitWriteOnly).toMatchObject({ id: openTodo.id, status: "done", completed_at: "2026-12-20T09:00:00Z" })
	const archived = (await tool(editorWriteOnly.access_token, "update_todo", { todo_id: todo.id, changes: { status: "archived" } })).body.result.structuredContent
	expect(Object.keys(archived).sort()).toEqual(["id", "status", "updated_at"])
	expect(archived).toMatchObject({ id: todo.id, status: "archived" })
	const sharedBob = (await tool(editorWriteOnly.access_token, "share_todo_list", { list_id: listId, username: "bob", role: "viewer" })).body.result.structuredContent
	expect(sharedBob).toEqual({ list_id: listId, user_id: users.bob!.id, role: "viewer" })
	const promotedBob = (await tool(editorWriteOnly.access_token, "set_todo_list_member_role", { list_id: listId, user_id: users.bob!.id, role: "editor" })).body.result.structuredContent
	expect(promotedBob).toEqual({ list_id: listId, user_id: users.bob!.id, role: "editor" })
	expect((await tool(owner.access_token, "get_todo", { todo_id: todo.id })).body.result.structuredContent).toMatchObject({ title: "Secret title", notes: "Secret notes", due_at: "2026-12-25T10:00:00Z", status: "archived", completed_at: "2026-12-20T07:00:00Z" })
	const concurrentShares = await Promise.all([
		tool(owner.access_token, "share_todo_list", { list_id: listId, username: "charlie", role: "viewer" }),
		tool(owner.access_token, "share_todo_list", { list_id: listId, username: "charlie", role: "viewer" }),
	])
	expect(concurrentShares.filter(result => result.body.result.isError !== true)).toHaveLength(1)
	expect(concurrentShares.find(result => result.body.result.isError === true)!.body.result.content[0].text).toBe("User already has access")
	const demoteListId = (await tool(owner.access_token, "create_todo_list", { name: "Mutual Demote" })).body.result.structuredContent.id
	await tool(owner.access_token, "share_todo_list", { list_id: demoteListId, username: "editor2", role: "editor" })
	const mutualDemote = await Promise.all([
		tool(owner.access_token, "set_todo_list_member_role", { list_id: demoteListId, user_id: users.editor2!.id, role: "viewer" }),
		tool(editorWriteOnly.access_token, "set_todo_list_member_role", { list_id: demoteListId, user_id: ownerId, role: "viewer" }),
	])
	expect(mutualDemote.filter(result => result.body.result.isError !== true)).toHaveLength(1)
	expect(mutualDemote.filter(result => result.body.result.isError === true)).toHaveLength(1)
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM todo_list_members WHERE todo_list_id = ? AND role = 2").get(demoteListId))).toEqual({ count: 1 })
	const removeListId = (await tool(owner.access_token, "create_todo_list", { name: "Mutual Remove" })).body.result.structuredContent.id
	await tool(owner.access_token, "share_todo_list", { list_id: removeListId, username: "editor2", role: "editor" })
	const mutualRemove = await Promise.all([
		tool(owner.access_token, "remove_todo_list_member", { list_id: removeListId, user_id: users.editor2!.id }),
		tool(editorWriteOnly.access_token, "remove_todo_list_member", { list_id: removeListId, user_id: ownerId }),
	])
	expect(mutualRemove.filter(result => result.body.result.isError !== true)).toHaveLength(1)
	expect(mutualRemove.filter(result => result.body.result.isError === true)).toHaveLength(1)
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM todo_list_members WHERE todo_list_id = ? AND role = 2").get(removeListId))).toEqual({ count: 1 })
	const mixedListId = (await tool(owner.access_token, "create_todo_list", { name: "Mixed Remove" })).body.result.structuredContent.id
	await tool(owner.access_token, "share_todo_list", { list_id: mixedListId, username: "editor2", role: "editor" })
	const [restRemove, mcpRemove] = await Promise.all([
		server.call(`/api/todo-lists/${mixedListId}/members/${users.editor2!.id}`, { method: "DELETE" }),
		tool(editorWriteOnly.access_token, "remove_todo_list_member", { list_id: mixedListId, user_id: ownerId }),
	])
	const restOk = restRemove.response.status === 204
	const mcpOk = mcpRemove.body.result.isError !== true
	expect(Number(restOk) + Number(mcpOk)).toBe(1)
	if (!restOk) expect([403, 404, 409]).toContain(restRemove.response.status)
	expect(sql(db => db.query("SELECT COUNT(*) AS count FROM todo_list_members WHERE todo_list_id = ? AND role = 2").get(mixedListId))).toEqual({ count: 1 })
}, 30000)
