import { afterEach, beforeEach, expect, test } from "bun:test"
import { Client } from "@modelcontextprotocol/sdk/client/index.js"
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js"
import { mcpTestHelpers } from "../../test/support/mcp"
import { TestServer } from "../../test/support/test-server"

let server: TestServer
const { connect, postForm, tool } = mcpTestHelpers(() => server)
const todos = "todos:read todos:write"
beforeEach(async () => { server = await TestServer.start() })
afterEach(async () => { await server?.close() })

async function call(token: string, name: string, args = {}) {
	const { response, body } = await tool(token, name, args)
	if (!response.ok || !body.result?.structuredContent) throw new Error(`${name} failed with ${JSON.stringify(body)}`)
	return body.result.structuredContent
}

async function rejected(token: string, name: string, args: object) {
	const { response, body } = await tool(token, name, args)
	expect(response.status, name).toBe(200)
	expect(body.result?.isError, name).toBe(true)
	return body.result
}

async function rest(path: string, data?: Record<string, unknown>, method = data ? "POST" : "GET") {
	const { response, body } = await server.call<any>("/api/" + path, { method, body: data })
	expect(response.ok, path + " " + JSON.stringify(body)).toBe(true)
	return body
}

async function guest() {
	const login = { username: "guest", password: "example-password" }
	const { id } = await rest("users", { ...login, name: "Guest" })
	const { response } = await server.call("/api/auth/login", { method: "POST", body: login })
	const cookie = response.headers.get("set-cookie")!.split(";")[0]!
	return { id, cookie, token: (await connect(todos, cookie)).access_token }
}

test("inventory consumption and restoration conserve the last millionth of stock", async () => {
	const { access_token: token } = await connect("inventory:read inventory:write")
	const { id: item_id } = await call(token, "create_inventory_item", { name: "Flour", quantity: 1.000001, unit: "kg" })
	const consume = (quantity?: number) => call(token, "consume_inventory_item", { item_id, quantity })
	const restore = (changes: object) => call(token, "update_inventory_item", { item_id, changes })
	expect(await consume(1)).toMatchObject({ quantity: 0.000001, consumed_at: null })
	expect(await restore({ quantity: 1.000001 })).toMatchObject({ quantity: 1.000001, consumed_at: null })
	for (const quantity of [undefined, 1.000001, 1000000]) {
		const row = await consume(quantity)
		expect(row).toMatchObject({ quantity: 1.000001, consumed_at: expect.any(String) })
		await rejected(token, "consume_inventory_item", { item_id, quantity: 0.000001 })
		expect(await restore({ consumed_at: null })).toMatchObject({ quantity: 1.000001, consumed_at: null })
	}
	await rejected(token, "consume_inventory_item", { item_id, quantity: 0.0000001 })
	expect(await call(token, "get_inventory_item", { item_id })).toMatchObject({ quantity: 1.000001, consumed_at: null })
})

test("MCP receipt amounts match exact integer products without overflow or intermediate rounding", async () => {
	const { access_token: token } = await connect("receipts:read receipts:write products:read products:write")
	const { id: product_id } = await call(token, "create_product", { name: "Flour", category: "Food", is_perishable: false })
	const receipt = { store_name: "Market", purchased_at: "2026-10-01T10:00:00Z", total_amount: null }
	for (const [currency, digits] of [["JPY", 0], ["EUR", 2], ["KWD", 3], ["CLF", 4]] as const) {
		const divisor = 10n ** BigInt(12 - digits)
		const cases = [
			[419000, 2446300], [1000, -4999700], [1000000, 1004988], [1, 1000000000000000],
			[1000000000000, -9007199254], [23456789123, 223456789123], [1000000, Number(divisor / 2000000n)],
		] as const
		const lines = cases.map(([q, p]) => ({ product_id, unit: "kg", quantity: q / 1e6, unit_price: p / 1e6 }))
		const expected = cases.reduce((sum, [q, p]) => {
			const product = BigInt(q) * BigInt(Math.abs(p))
			const amount = product / divisor + (product % divisor * 2n >= divisor ? 1n : 0n)
			return sum + (p < 0 ? -amount : amount)
		}, 0n)
		const result = await call(token, "create_receipt", { ...receipt, currency, lines, idempotency_key: crypto.randomUUID() })
		expect(result.totals.calculated_total).toBe(Number(expected) / 10 ** digits)
	}
	const lines = [{ product_id, unit: "kg", quantity: 1000000, unit_price: 1000000000 }]
	await rejected(token, "create_receipt", { ...receipt, currency: "EUR", lines, idempotency_key: crypto.randomUUID() })
	expect((await call(token, "list_receipts")).receipts).toHaveLength(4)
})

test("spending, averages and product costs round only after multiplying, converting and grouping", async () => {
	const { access_token: token } = await connect("receipts:read receipts:write products:read products:write")
	const { id: product_id } = await rest("products", { name: "Flour", category: "Food", is_perishable: false })
	const purchase = (currency: string, lines: { quantity: number, unit_price: number, line_total?: number }[]) =>
		call(token, "create_receipt", {
			store_name: "Market", purchased_at: "2026-10-01T10:00:00Z", total_amount: null, currency,
			idempotency_key: crypto.randomUUID(), lines: lines.map(line => ({ product_id, unit: "kg", ...line })),
		})
	const totals = async (expected: number) => {
		const report = await rest("spending?range=all&to=2026-10-01T12:00:00Z")
		expect(report.categories[0].total).toBe(expected)
		expect(report.currency_totals).toEqual([{ currency: "EUR", total: expected }])
		expect(report.daily_average_totals[0]).toMatchObject({ day_count: 1, total: expected })
		expect(report.current_month_totals[0].total).toBe(expected)
		const [product] = await rest("product-stats")
		expect(product.total_costs).toEqual(report.currency_totals)
		expect(product.total_cost_sort).toBe(expected)
		return report.categories[0].items.map((item: { amount: number }) => item.amount)
	}
	const line = { quantity: 0.419, unit_price: 2.4463 }
	expect((await purchase("EUR", [line])).totals.calculated_total).toBe(1.02)
	expect(await totals(1.02)).toEqual([1.02])
	await purchase("EUR", [{ ...line, unit_price: -line.unit_price }])
	await totals(0)
	// Each line displays as zero, but their exact sum is 0.0099994.
	const small = { quantity: 0.001, unit_price: 4.9997 }
	expect((await purchase("EUR", [small, small])).totals.calculated_total).toBe(0)
	await totals(0.01)
	// A printed total overrides the quantity times price.
	expect((await purchase("EUR", [{ ...line, line_total: -0.01 }])).totals.calculated_total).toBe(-0.01)
	await totals(0)
	// Subtracting 0.01 left -0.0000006. USD conversion adds 0.194999136965 EUR.
	await purchase("USD", [{ quantity: 0.419, unit_price: 0.5305 }])
	expect(await totals(0.19)).toContain(0.19)
})

test("MCP product creation works across receipts, inventory and shopping, including duplicate and invalid inputs", async () => {
	const { access_token: token } = await connect("products:read products:write inventory:write shopping_lists:write")
	const ingredient = await rest("ingredients", { name: "Oats", default_unit: "g" })
	const input = { name: "  Rolled Oats ", barcode: "  6414893400012 ", default_unit: "g", category: " Grains ", is_perishable: false, ingredient_id: ingredient.id }
	const sdk = new Client({ name: "Product E2E", version: "1" })
	let product_id: number
	try {
		await sdk.connect(new StreamableHTTPClientTransport(new URL(server.baseUrl + "/mcp"), { requestInit: { headers: { Authorization: "Bearer " + token } } }))
		const product = await sdk.callTool({ name: "create_product", arguments: input })
		expect(product.structuredContent).toMatchObject({
			name: "Rolled Oats", barcode: "6414893400012", category: "Grains", is_perishable: false, ingredient_id: ingredient.id,
			ingredient: { id: ingredient.id, name: "Oats", default_unit: "g" },
		})
		product_id = (product.structuredContent as { id: number }).id
	} finally { await sdk.close() }
	expect((await call(token, "search_products", { barcode: input.barcode.trim() })).products).toMatchObject([{ id: product_id }])
	expect((await rejected(token, "create_product", input)).content[0].text).toContain("barcode already exists")
	for (const bad of [{ name: " " }, { category: "" }, { ingredient_id: 9999 }, { ingredient_id: 0 }, { is_perishable: 1 }, { extra: 1 }]) {
		await rejected(token, "create_product", { ...input, barcode: null, ...bad })
	}
	expect(await rest("products")).toHaveLength(1)
	const product = await call(token, "create_product", { name: "Milk", category: "Dairy", is_perishable: true })
	expect(product).toMatchObject({ barcode: null, default_unit: null, ingredient_id: null, ingredient: null })
	const receiptToken = (await connect("receipts:read receipts:write")).access_token
	const receipt = await call(receiptToken, "create_receipt", {
		store_name: "Market", purchased_at: "2026-10-01T10:00:00Z", currency: "EUR", total_amount: 2,
		idempotency_key: "reuse", lines: [{ product_id, quantity: 1, unit: "g", unit_price: 2 }],
	})
	expect(receipt.receipt_items[0].product_id).toBe(product_id)
	expect(await call(token, "create_inventory_item", { name: "Oats", product_id, ingredient_id: ingredient.id, quantity: 500, unit: "g" })).toMatchObject({ product_id })
	const list_id = (await call(token, "create_shopping_list", { name: "Groceries" })).id
	expect(await call(token, "create_shopping_list_item", { list_id, name: "Milk", product_id: product.id })).toMatchObject({ product_id: product.id })
})

test("missing product permission challenges, rolls back image and line imports, and responds to a live grant edit", async () => {
	const auth = await connect("receipts:read receipts:write products:read")
	const token = auth.access_token
	const product = { name: "Milk", category: "Dairy", is_perishable: true }
	const denied = await tool(token, "create_product", product)
	expect(denied.response.status).toBe(403)
	expect(denied.response.headers.get("www-authenticate")).toContain('scope="products:write"')
	const upload = await call(token, "prepare_receipt_image_upload", { filename: "milk.png", content_type: "image/png" })
	const image = await Bun.file("src/web/favicon.png").arrayBuffer()
	expect((await fetch(upload.upload_url, { method: "PUT", body: image })).status).toBe(200)
	const lines = [{ new_product: product, quantity: 1, unit: "L", unit_price: 2 }]
	const input = { store_name: "Market", purchased_at: "2026-10-01T10:00:00Z", currency: "EUR", total_amount: 2, idempotency_key: "step-up", image_id: upload.image_id, lines }
	const challenge = await rejected(token, "create_receipt", input)
	expect(challenge._meta["mcp/www_authenticate"][0]).toContain('scope="products:write"')
	expect(await rest("products")).toHaveLength(0)
	expect(await rest("receipts")).toHaveLength(0)
	const [grant] = await rest("auth/connections")
	const permissions = (scope: string) => rest("auth/connections/" + grant.id, { scope }, "PATCH")
	await permissions(grant.scope + " products:write")
	const receipt = await call(token, "create_receipt", input)
	expect(await call(token, "create_receipt", input)).toEqual(receipt)
	await permissions(grant.scope)
	const append = { receipt_id: receipt.id, idempotency_key: "append", lines }
	const refused = await rejected(token, "add_receipt_lines", append)
	expect(refused._meta["mcp/www_authenticate"][0]).toContain('scope="products:write"')
	expect((await call(token, "get_receipt", { receipt_id: receipt.id })).receipt_items).toHaveLength(1)
	await permissions(grant.scope + " products:write")
	expect((await call(token, "add_receipt_lines", append)).receipt_items).toHaveLength(2)
	const refresh = (scope: string) => postForm("/oauth/token", { grant_type: "refresh_token", client_id: auth.client_id, refresh_token: auth.refresh_token, scope })
	for (const scope of ["", "inventory:write"]) expect((await refresh(scope)).status).toBe(400)
	const response = await refresh(grant.scope)
	expect(response.status).toBe(200)
	expect((await response.json() as { scope: string }).scope).toContain("products:write")
})

test("MCP todos page across lists, filter due instants with offsets, preserve completion history and agree with REST", async () => {
	const { access_token: token } = await connect(todos)
	const home = await call(token, "create_todo_list", { name: "Home" })
	expect(home).toMatchObject({ role: "editor", hidden: false })
	const { id: list_id } = await call(token, "create_todo_list", { name: "Work" })
	const page = await call(token, "list_todo_lists", { limit: 1 })
	expect(page).toMatchObject({ next_before_id: list_id, todo_lists: [{ id: list_id, role: "editor", hidden: false }] })
	expect(await call(token, "list_todo_lists", { before_id: page.next_before_id })).toMatchObject({ next_before_id: null, todo_lists: [{ id: home.id }] })
	const due_at = "2026-12-21T12:00:00+03:00"
	const saved = await call(token, "create_todo", { list_id, title: "  Pay bills ", notes: "Electricity", due_at })
	const todo_id = saved.id
	expect(saved).toMatchObject({ title: "Pay bills", notes: "Electricity", due_at, status: "open", completed_at: null })
	await call(token, "create_todo", { list_id, title: "Buy milk" })
	await call(token, "create_todo", { list_id: home.id, title: "Home task" })
	const later = await call(token, "create_todo", { list_id, title: "Second", due_at: "2026-12-21T10:00:00Z" })
	for (let i = 0; i < 53; i++) await call(token, "create_todo", { list_id, title: "Later " + i, due_at: "2026-12-21T10:00:00-03:00" })
	const bounds = { list_id, due_after: "2026-12-21T09:00:00Z", due_before: "2026-12-21T10:00:00Z", limit: 1 }
	const first = await call(token, "list_todos", bounds)
	expect(first).toMatchObject({ todos: [{ id: later.id }], next_before_id: later.id })
	expect(await call(token, "list_todos", { ...bounds, before_id: first.next_before_id })).toMatchObject({ todos: [{ id: todo_id }], next_before_id: null })
	expect((await call(token, "list_todos", { query: "bill" })).todos).toEqual([saved])
	const change = (changes: object) => call(token, "update_todo", { todo_id, changes })
	const completed = await change({ status: "done" })
	expect(completed.completed_at).toBeTruthy()
	expect((await call(token, "list_todos", { query: "bill" })).todos).toHaveLength(0)
	expect((await call(token, "list_todos", { status: "done" })).todos).toEqual([completed])
	expect(await change({ status: "done", notes: null, due_at: null })).toMatchObject({ notes: null, due_at: null, completed_at: completed.completed_at })
	expect(await change({ status: "archived" })).toMatchObject({ completed_at: completed.completed_at })
	expect((await call(token, "list_todos", { status: "archived" })).todos).toMatchObject([{ id: todo_id }])
	expect(await change({ status: "open" })).toMatchObject({ completed_at: null })
	const explicit = "2026-12-20T08:00:00Z"
	expect(await change({ status: "done", completed_at: explicit })).toMatchObject({ completed_at: explicit })
	expect(await rest("todos/" + todo_id)).toMatchObject({ status: 2, completed_at: explicit })
	expect(await change({ status: "done", completed_at: null })).toMatchObject({ completed_at: null })
	expect(await call(token, "rename_todo_list", { list_id, name: "Office" })).toMatchObject({ name: "Office" })
	expect(await call(token, "delete_todo", { todo_id })).toEqual({ success: true })
	await rejected(token, "get_todo", { todo_id })
	expect(await call(token, "delete_todo_list", { list_id })).toEqual({ success: true })
	await rejected(token, "list_todos", { list_id })
	expect((await call(token, "list_todos", { status: "all" })).todos).toMatchObject([{ title: "Home task" }])
	expect((await server.call("/api/todos/" + later.id)).response.status).toBe(404)
}, 30000)

test("MCP todo membership, private lists, visibility, live grants and write-only results stay separate", async () => {
	const { access_token: token } = await connect(todos)
	const { id: list_id } = await call(token, "create_todo_list", { name: "Private" })
	const { id: todo_id } = await call(token, "create_todo", { list_id, title: "Secret", notes: "Sensitive" })
	const { id: user_id, cookie, token: other } = await guest()
	const { access_token: writer } = await connect("todos:write", cookie)
	const { access_token: reader } = await connect("todos:read")
	for (const [name, args] of [
		["get_todo_list", { list_id }], ["list_todo_list_members", { list_id }], ["list_todos", { list_id }], ["get_todo", { todo_id }],
	] as const) {
		await rejected(other, name, args)
		expect((await tool(writer, name, args)).body).toEqual({ error: "insufficient_scope", scope: "todos:read" })
	}
	expect((await call(other, "list_todo_lists")).todo_lists).toEqual([])
	expect((await call(other, "list_todos")).todos).toEqual([])
	const shared = await call(token, "share_todo_list", { list_id, username: "guest", role: "viewer" })
	expect(shared.members).toMatchObject([{ role: "editor" }, { user_id, role: "viewer", user: { username: "guest" } }])
	expect((await call(other, "get_todo", { todo_id })).title).toBe("Secret")
	expect((await tool(reader, "set_todo_list_visibility", { list_id, hidden: true })).body.scope).toBe("todos:write")
	expect(await call(writer, "set_todo_list_visibility", { list_id, hidden: true })).toEqual({ id: list_id, hidden: true, role: "viewer" })
	expect((await call(other, "list_todo_lists", { hidden: true })).todo_lists).toMatchObject([{ id: list_id }])
	expect((await call(other, "list_todo_lists", { hidden: false })).todo_lists).toEqual([])
	expect((await call(token, "get_todo_list", { list_id })).hidden).toBe(false)
	const { members } = await call(other, "list_todo_list_members", { list_id })
	expect(members).toEqual(shared.members)
	expect(members[1]).not.toHaveProperty("hidden")
	expect(members[1].user).not.toHaveProperty("password_hash")
	for (const [name, args] of [
		["rename_todo_list", { list_id, name: "Oops" }], ["delete_todo_list", { list_id }], ["create_todo", { list_id, title: "No" }],
		["delete_todo", { todo_id }], ["update_todo", { todo_id, changes: { title: "No" } }],
		["remove_todo_list_member", { list_id, user_id: 1 }], ["set_todo_list_member_role", { list_id, user_id: 1, role: "viewer" }],
	] as const) await rejected(other, name, args)
	await call(token, "set_todo_list_member_role", { list_id, user_id, role: "editor" })
	expect(await call(writer, "rename_todo_list", { list_id, name: "Shared" })).toEqual({ id: list_id, name: "Shared", updated_at: expect.any(String) })
	for (const status of ["done", "done", "open", "open"]) {
		expect(await call(writer, "update_todo", { todo_id, changes: { status } })).toEqual({ id: todo_id, status, updated_at: expect.any(String) })
	}
	const grant = (await rest("auth/connections")).find((row: { scope: string }) => row.scope === "todos:read")
	await rest("auth/connections/" + grant.id, { scope: todos }, "PATCH")
	expect(await call(reader, "remove_todo_list_member", { list_id, user_id })).toEqual({ success: true })
	await rejected(other, "get_todo", { todo_id })
	await rejected(writer, "delete_todo", { todo_id })
	expect(await call(token, "get_todo", { todo_id })).toMatchObject({ title: "Secret", notes: "Sensitive" })
})

test("MCP rejects malformed todos, duplicate sharing, self edits and racing removal of the last editor", async () => {
	const { access_token: token } = await connect(todos)
	const { access_token: writer } = await connect("todos:write")
	const { id: user_id, token: other } = await guest()
	const { id: list_id } = await call(token, "create_todo_list", { name: "Team" })
	const { id: todo_id } = await call(token, "create_todo", { list_id, title: "Keep" })
	for (const bad of [{ title: "  " }, { status: "pending" }, { due_at: "2026-02-29T11:00:00Z" }, { due_at: "2026-01-01T00:00+02:00" }, { title: "Ok", extra: true }]) {
		await rejected(token, "create_todo", { list_id, title: "Test", ...bad })
		await rejected(token, "update_todo", { todo_id, changes: bad })
	}
	await rejected(token, "update_todo", { todo_id, changes: {} })
	for (const args of [{ limit: 0 }, { limit: 101 }, { status: "bad" }, { due_after: "tomorrow" }, { list_id: 999 }]) await rejected(token, "list_todos", args)
	expect((await call(token, "list_todos")).todos).toMatchObject([{ title: "Keep" }])
	for (const [a, b] of [["remove", "remove"], ["set", "set"], ["remove", "set"]]) {
		const { id } = await call(token, "create_todo_list", { name: "Race" })
		const share = { list_id: id, username: "guest", role: "editor" }
		expect(await call(writer, "share_todo_list", share)).toEqual({ list_id: id, user_id, role: "editor" })
		await rejected(token, "share_todo_list", share)
		await rejected(other, "remove_todo_list_member", { list_id: id, user_id })
		const edit = (bearer: string, operation: string, target: number) => operation === "set"
			? tool(bearer, "set_todo_list_member_role", { list_id: id, user_id: target, role: "viewer" })
			: tool(bearer, "remove_todo_list_member", { list_id: id, user_id: target })
		const results = await Promise.all([edit(token, a!, user_id), edit(other, b!, 1)])
		expect(results.filter(({ body }) => body.result.isError)).toHaveLength(1)
		const winner = results[0]!.body.result.isError ? other : token
		const list = await call(winner, "list_todo_list_members", { list_id: id })
		expect(list.members.filter((member: { role: string }) => member.role === "editor")).toHaveLength(1)
	}
})
