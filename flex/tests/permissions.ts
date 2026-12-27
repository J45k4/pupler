import { afterEach, beforeEach, expect, test } from "bun:test"
import { mcpTestHelpers } from "../../test/support/mcp"
import { TestServer } from "../../test/support/test-server"

let server: TestServer
const { approve, client, connect, pendingAuthorization, postForm, rpc, tool } = mcpTestHelpers(() => server)
beforeEach(async () => { server = await TestServer.start() })
afterEach(async () => { await server?.close() })

// Keep the expected permissions independent of the catalog consumed by the
// server. A tool accidentally moving to a weaker scheme should fail this test.
const groups = {
	"receipts:read": "list_receipts get_receipt get_receipt_image",
	"receipts:write": "create_receipt update_receipt add_receipt_lines update_receipt_line delete_receipt_line delete_receipt prepare_receipt_image_upload get_uploaded_receipt_image replace_receipt_image remove_receipt_image",
	"products:read": "search_products list_receipt_groups",
	"products:write": "create_product",
	"inventory:read": "list_inventory_items get_inventory_item list_inventory_containers get_inventory_container",
	"inventory:write": "create_inventory_item update_inventory_item consume_inventory_item delete_inventory_item create_inventory_container update_inventory_container delete_inventory_container",
	"shopping_lists:read": "list_shopping_lists get_shopping_list list_shopping_list_items get_shopping_list_item list_shopping_list_members",
	"shopping_lists:write": "create_shopping_list set_shopping_list_visibility rename_shopping_list delete_shopping_list create_shopping_list_item update_shopping_list_item remove_shopping_list_item restore_shopping_list_item share_shopping_list set_shopping_list_member_role remove_shopping_list_member",
	"todos:read": "list_todo_lists get_todo_list list_todos get_todo list_todo_list_members",
	"todos:write": "create_todo_list rename_todo_list set_todo_list_visibility delete_todo_list create_todo update_todo delete_todo share_todo_list set_todo_list_member_role remove_todo_list_member",
	"time:read": "get_running_timer list_time_entries get_time_entry list_time_quick_actions suggest_time_descriptions get_time_report get_daily_time_report compare_time_periods find_time_gaps find_time_overlaps",
	"time:write": "start_timer stop_timer switch_timer restart_timer split_time_entry merge_time_entries bulk_update_time_entries create_time_entry update_time_entry delete_time_entry star_time_quick_action unstar_time_quick_action",
	"projects:read": "list_projects get_project preview_project_merge",
	"projects:write": "create_project update_project archive_project restore_project delete_project merge_projects",
	"clients:read": "list_clients get_client",
	"clients:write": "create_client update_client archive_client restore_client delete_client merge_clients",
}
const scopes = [...Object.keys(groups), "time:read_all", "time:write_all"]
const requirements = new Map<string, string[]>([["get_account", []]])
for (const [scope, names] of Object.entries(groups)) {
	for (const name of names.split(" ")) requirements.set(name, [scope])
}
requirements.get("merge_clients")!.push("projects:write")
requirements.get("preview_project_merge")!.push("time:read")
requirements.get("merge_projects")!.push("time:write")

const grants = async (cookie = server.sessionCookie) => {
	const { response, body } = await server.call<{ id: string; scope: string }[]>("/api/auth/connections", { headers: { Cookie: cookie } })
	expect(response.status).toBe(200)
	return body
}

type Tool = { name: string; inputSchema: { properties: Record<string, unknown> }; _meta: { securitySchemes: { scopes: string[] }[] } }
type Audience = { user_id?: number | null; all_users?: boolean }
test("all MCP tool gates agree with the policy for single permissions, complements and every time audience", async () => {
	const metadata = await fetch(server.baseUrl + "/.well-known/oauth-authorization-server")
	expect((await metadata.json() as { scopes_supported: string[] }).scopes_supported).toEqual(scopes)
	const { access_token } = await connect(scopes.join(" "))
	const connection = (await grants())[0]!
	const tools: Tool[] = (await rpc(access_token, "tools/list", {})).body.result.tools
	expect(tools.map(t => t.name).sort()).toEqual([...requirements.keys()].sort())
	const probes: { name: string; args: Audience; required: string[] }[] = []
	for (const { name, inputSchema, _meta } of tools) {
		const required = requirements.get(name)!
		expect(_meta.securitySchemes[0]!.scopes, name).toEqual(required)
		const audiences: Audience[] = [{}]
		if ("user_id" in inputSchema.properties) audiences.push({ user_id: 1 }, { user_id: 2 }, { user_id: null })
		if ("all_users" in inputSchema.properties) audiences.push({ all_users: true })
		for (const args of audiences) probes.push({ name, args, required })
	}

	// An unknown field stops *permitted* calls before any operation runs.
	// The separate functional suites exercise the successful tool calls.
	const selections = [scopes, ...scopes.map(s => [s]), ...scopes.map(s => scopes.filter(other => other !== s))]
	for (const allowed of selections) {
		const edited = await server.call("/api/auth/connections/" + connection.id, { method: "PATCH", body: { scope: allowed.join(" ") } })
		expect(edited.response.status).toBe(200)
		expect((await tool(access_token, "get_account")).body.result.structuredContent.scopes).toEqual(allowed)
		for (const { name, args, required } of probes) {
			const team = args.all_users || ("user_id" in args && args.user_id !== 1)
			const missing = required.map(s => team && s.startsWith("time:") ? s + "_all" : s)
				.find(s => !allowed.includes(s) && !(s.startsWith("time:") && allowed.includes(s + "_all")))
			const context = JSON.stringify({ name, args, allowed })
			const { response, body } = await tool(access_token, name, { permission_probe: true, ...args })
			expect(response.status, context).toBe(missing ? 403 : 200)
			if (missing) {
				expect(body, context).toEqual({ error: "insufficient_scope", scope: missing })
				expect(response.headers.get("www-authenticate"), context).toContain('scope="' + missing + '"')
			} else {
				expect(body.result?.isError, context).toBe(true)
				expect(body.result.content[0].text, context).toContain("permission_probe")
			}
		}
	}
}, 90000)

type Pending = Awaited<ReturnType<typeof pendingAuthorization>>
const exchangeFor = (pending: Pending, approval: Response) => ({
	grant_type: "authorization_code",
	code: new URL(approval.headers.get("location")!).searchParams.get("code")!,
	code_verifier: pending.verifier,
	client_id: pending.client_id,
	redirect_uri: pending.redirect_uri,
	resource: pending.resource,
})
const expectGrantError = async (values: Record<string, string>, error = "invalid_grant") => {
	const response = await postForm("/oauth/token", values)
	expect(response.status).toBe(400)
	expect(await response.json()).toMatchObject({ error })
}

test("consent is bound to the latest form, session and origin and accepts only exact offered words", async () => {
	const pending = await pendingAuthorization("products:read receipts:write time:read")
	const form = { request: pending.request, csrf: pending.csrf, decision: "allow", scope: pending.scope }
	const login = await server.call("/api/auth/login", { method: "POST", body: { username: "test", password: "test-password" } })
	const second = login.response.headers.get("set-cookie")!.split(";")[0]!
	expect(second).not.toBe(pending.cookie)
	expect((await approve({ ...pending, cookie: second })).status).toBe(400)
	expect((await postForm("/oauth/authorize", form, { Cookie: pending.cookie })).status).toBe(403)
	expect((await postForm("/oauth/authorize", form, { Cookie: pending.cookie, Origin: "https://other.invalid" })).status).toBe(403)
	expect((await postForm("/oauth/authorize", form, { Origin: server.baseUrl })).status).toBe(401)
	const duplicate = new URLSearchParams(form)
	duplicate.append("decision", "deny")
	expect((await fetch(server.baseUrl + "/oauth/authorize", {
		method: "POST", redirect: "manual", headers: { Cookie: pending.cookie, Origin: server.baseUrl }, body: duplicate,
	})).status).toBe(400)
	for (const scope of ["", " ", "products:rea", "Products:read", "products:read\ttime:read", "time:read_all", "products:read products:write"]) {
		const response = await approve(pending, "allow", scope)
		expect(response.status, scope).toBe(400)
		expect(await response.json()).toMatchObject({ error: "invalid_scope" })
	}
	const prompt = await fetch(server.baseUrl + "/oauth/authorize?request=" + pending.request, { headers: { Cookie: second, Accept: "application/json" } })
	const { csrf } = await prompt.json() as { csrf: string }
	expect(csrf).not.toBe(pending.csrf)
	expect((await approve(pending)).status).toBe(400)
	expect((await approve({ ...pending, csrf })).status).toBe(400)
	expect(await grants()).toHaveLength(0)
	const current = { ...pending, csrf, cookie: second }
	const responses = await Promise.all([1, 2].map(() => approve(current, "allow", "time:read  products:read time:read")))
	expect(responses.map(r => r.status).sort()).toEqual([303, 400])
	expect((await grants()).map(g => g.scope)).toEqual(["time:read products:read"])
	const token = await postForm("/oauth/token", exchangeFor(current, responses.find(r => r.status === 303)!))
	expect(token.status).toBe(200)
	expect(await token.json()).toMatchObject({ scope: "time:read products:read" })
})

test("only one bound code exchange succeeds and a racing refresh revokes the whole token family", async () => {
	const pending = await pendingAuthorization("receipts:write")
	const other = await client()
	const exchange = exchangeFor(pending, await approve(pending))
	for (const changed of [{ client_id: other.client_id }, { resource: pending.resource + "/" }, { redirect_uri: pending.redirect_uri + "?x=1" }, { code_verifier: "a".repeat(43) }, { code: "" }]) {
		await expectGrantError({ ...exchange, ...changed })
	}
	const responses = await Promise.all(Array.from({ length: 4 }, () => postForm("/oauth/token", exchange)))
	expect(responses.map(r => r.status).sort()).toEqual([200, 400, 400, 400])
	type Tokens = { access_token: string; refresh_token: string }
	const first = await responses.find(r => r.ok)!.json() as Tokens
	const refresh = { grant_type: "refresh_token", client_id: pending.client_id, refresh_token: first.refresh_token }
	const ping = async (token: string) => (await rpc(token, "ping", {})).response.status
	expect((await postForm("/oauth/revoke", { token: first.access_token, client_id: other.client_id })).status).toBe(200)
	await expectGrantError({ ...refresh, refresh_token: first.access_token })
	await expectGrantError({ ...refresh, client_id: other.client_id })
	await expectGrantError({ ...refresh, resource: pending.resource + "/" })
	await expectGrantError({ ...refresh, scope: "receipts:write products:read" }, "invalid_scope")
	expect(await ping(first.access_token)).toBe(200)
	const rotated = await postForm("/oauth/token", refresh)
	expect(rotated.status).toBe(200)
	const next = await rotated.json() as Tokens
	// An unrelated client or audience cannot trigger replay revocation.
	await expectGrantError({ ...refresh, client_id: other.client_id })
	await expectGrantError({ ...refresh, resource: server.baseUrl + "/api" })
	expect(await ping(next.access_token)).toBe(200)
	const pendingImage = await tool(next.access_token, "prepare_receipt_image_upload", { filename: "pending.png", content_type: "image/png" })
	const url = pendingImage.body.result.structuredContent.upload_url
	const race = await Promise.all([1, 2].map(() => postForm("/oauth/token", { ...refresh, refresh_token: next.refresh_token })))
	expect(race.map(r => r.status).sort()).toEqual([200, 400])
	const last = await race.find(r => r.ok)!.json() as Tokens
	for (const tokens of [first, next, last]) {
		expect(await ping(tokens.access_token)).toBe(401)
		await expectGrantError({ ...refresh, refresh_token: tokens.refresh_token })
	}
	expect((await fetch(url, { method: "PUT", body: Bun.file("src/web/favicon.png") })).status).toBe(401)
	expect(await grants()).toHaveLength(0)
})

test("a connection requires the owning browser session and revocation also blocks an outstanding code", async () => {
	const user = { username: "owner", password: "other-password" }
	expect((await server.call("/api/users", { method: "POST", body: { name: "Owner", ...user } })).response.status).toBe(201)
	const login = await server.call("/api/auth/login", { method: "POST", body: user })
	const cookie = login.response.headers.get("set-cookie")!.split(";")[0]!
	const pending = await pendingAuthorization("todos:read", cookie)
	const exchange = exchangeFor(pending, await approve(pending))
	const path = "/api/auth/connections/" + (await grants(cookie))[0]!.id
	const key = await server.call<{ key: string }>("/api/auth/api-keys", { method: "POST", headers: { Cookie: cookie }, body: { name: "API only" } })
	const api = { Cookie: cookie, Authorization: "Bearer " + key.body.key }
	expect(await grants()).toHaveLength(0)
	expect((await server.call("/api/auth/connections", { headers: api })).response.status).toBe(403)
	for (const method of ["PUT", "PATCH", "DELETE"]) {
		const options = { method, body: { scope: "todos:write" } }
		expect((await server.call(path, options)).response.status).toBe(404)
		expect((await server.call(path, { ...options, headers: api })).response.status).toBe(403)
	}
	for (const scope of ["todos:read time:read_all", "time:write_all", "todos:read extra", "todos:read\ntodos:write"]) {
		const response = await server.call(path, { method: "PATCH", body: { scope }, headers: { Cookie: cookie } })
		expect(response.response.status, scope).toBe(400)
	}
	expect((await grants(cookie)).map(g => g.scope)).toEqual(["todos:read"])
	expect((await server.call(path, { method: "DELETE", headers: { Cookie: cookie } })).response.status).toBe(204)
	await expectGrantError(exchange)
	expect((await server.call(path, { method: "PATCH", headers: { Cookie: cookie }, body: { scope: "todos:read" } })).response.status).toBe(404)
	expect(await grants(cookie)).toHaveLength(0)
})

test("an administrator's API key and MCP bearer cannot inherit a browser session on account or administration routes", async () => {
	const { access_token } = await connect(scopes.join(" "))
	const key = await server.call<{ key: string }>("/api/auth/api-keys", { method: "POST", body: { name: "Automation" } })
	expect(key.response.status).toBe(201)
	const api = { Authorization: "Bearer " + key.body.key }
	const mcp = { Authorization: "Bearer " + access_token }
	// TestServer also sends the signed-in administrator cookie. Explicit
	// bearer credentials must take precedence, including on rejected requests.
	expect((await server.call("/api/products", { headers: api })).response.status).toBe(200)
	expect((await rpc(key.body.key, "ping", {})).response.status).toBe(401)
	for (const section of ["users", "jobs", "external-integrations", "import-schedules", "update", "auth/connections", "auth/api-keys", "auth/passkeys"]) {
		const path = "/api/" + section
		expect((await server.call(path)).response.status, path).toBe(200)
		expect((await server.call(path, { headers: api })).response.status, path).toBe(403)
		expect((await server.call(path, { headers: mcp })).response.status, path).toBe(401)
	}
	for (const section of ["users", "users/1/invite", "auth/password", "auth/api-keys", "auth/passkeys/options"]) {
		const path = "/api/" + section
		expect((await server.call(path, { headers: api, method: "POST", body: {} })).response.status, path).toBe(403)
	}
	expect((await grants()).map(g => g.scope)).toEqual([scopes.join(" ")])
})
