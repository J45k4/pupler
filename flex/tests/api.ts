import { afterEach, expect, test } from "bun:test"
import { Client } from "@modelcontextprotocol/sdk/client/index.js"
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js"
import { IDBFactory } from "fake-indexeddb"
import { createSyncStore } from "../../flexscript/libs/monolith/sync-store.js"
import { deviceModel, acknowledge, attempt, calendarBounds, deviceReport, enqueue, fromFields, nextChange, newState, viewOf } from "../web/device-model.js"
import { calendarLanes, selectedRange } from "../web/calendar.js"
import { createCipheriv, createHash, generateKeyPairSync, randomBytes, sign } from "node:crypto"
import { isoCBOR } from "@simplewebauthn/server/helpers"
import { Database } from "bun:sqlite"
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, symlinkSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { migrateDatabase } from "../../src/migrations"

let server: ReturnType<typeof Bun.spawn> | undefined
let base = ""
let root = ""
let owner = ""
const credentials = { username: "test", name: "Test", password: "A test password!" }

async function stop() {
	if (server) {
		server.kill()
		await server.exited
		server = undefined
	}
}

afterEach(async () => {
	await stop()
	if (root) rmSync(root, { recursive: true, force: true })
	root = ""
	owner = ""
})

function temporary() {
	root = mkdtempSync(join(tmpdir(), "pupler-native-"))
	return join(root, "pupler.flexdb")
}

async function start(path = temporary(), env: Record<string, string> = {}, port = "") {
	if (!port) {
		const probe = Bun.serve({ hostname: "127.0.0.1", port: 0, routes: { "/": new Response("ok") } })
		port = String(probe.port)
		await probe.stop(true)
	}
	base = "http://127.0.0.1:" + port
	// Exercise the packaged server from an empty directory on every test.
	server = Bun.spawn([join(import.meta.dir, "../../dist/pupler-flex"), port, path], {
		cwd: root, stdout: "ignore", stderr: "inherit",
		env: { ...process.env, PUBLIC_ORIGIN: undefined, TRUSTED_PROXY_IPS: undefined, PUPLER_ENCRYPTION_KEY: "", PUPLER_FLEX_JOBS: "", PUPLER_DISABLE_JOB_WORKER: "true", ...env },
	})
	for (let i = 0; i < 150; i++) {
		try {
			if ((await fetch(base + "/health")).ok) return path
		} catch {}
		if (server.exitCode !== null) throw new Error("Native server exited during startup")
		await Bun.sleep(20)
	}
	throw new Error("Native server did not start")
}

async function request(path: string, method = "GET", data?: object, cookie = owner, headers: Record<string, string> = {}) {
	const response = await fetch(base + "/api/" + path, {
		method, headers: { Cookie: cookie, "Content-Type": "application/json", ...headers },
		body: data ? JSON.stringify(data) : undefined,
	})
	const text = await response.text()
	return { status: response.status, cookie: response.headers.get("set-cookie")?.split(";")[0] ?? "", data: text ? JSON.parse(text) : null }
}

async function setup(env: Record<string, string> = {}) {
	const path = await start(temporary(), env)
	const result = await request("auth/setup", "POST", credentials)
	expect(result.status).toBe(201)
	expect(result.data.user.is_admin).toBe(true)
	owner = result.cookie
	return path
}

async function member() {
	const user = { ...credentials, username: "other", name: "Other" }
	expect((await request("users", "POST", user)).status).toBe(201)
	return (await request("auth/login", "POST", user, "")).cookie
}

test("first account, authorization, origin, tokens and session revocation", async () => {
	await setup()
	expect((await request("auth/setup", "POST", credentials, "")).status).toBe(409)
	expect((await request("auth/session", "GET", undefined, "")).status).toBe(401)
	expect((await request("groups", "POST", { name: "ignored" }, owner, { Origin: "https://other.invalid" })).status).toBe(403)
	expect((await request("groups")).data).toEqual([])
	expect((await request("users")).data[0]).not.toHaveProperty("password_hash")
	expect((await request("users/1", "PATCH", { password: "" })).status).toBe(400)
	const other = await member()
	expect((await request("users", "GET", undefined, other)).status).toBe(403)
	const result = await request("auth/api-keys", "POST", { name: "test" })
	expect(result.data.last_used_at).toBeNull()
	const bearer = { Authorization: "Bearer " + result.data.key }
	expect((await request("products", "GET", undefined, "", bearer)).status).toBe(200)
	expect((await request("auth/api-keys")).data[0].last_used_at).toBeString()
	expect((await request("auth/api-keys", "GET", undefined, "", bearer)).status).toBe(403)
	expect((await request("auth/api-keys")).data[0]).not.toHaveProperty("key_hash")
	expect((await request("auth/api-keys/" + result.data.id, "DELETE")).status).toBe(204)
	expect((await request("products", "GET", undefined, owner, bearer)).status).toBe(401)
	expect((await request("auth/logout", "POST", {})).status).toBe(204)
	expect((await request("auth/session")).status).toBe(401)
})

test("session cookies are unique and explicit authorization never falls back to a cookie", async () => {
	await setup()
	const session = async (cookies: string, authorization?: string) =>
		(await request("auth/session", "GET", undefined, cookies, authorization ? { Authorization: authorization } : {})).status
	expect(await session("other=1; " + owner + "; another=2")).toBe(200)
	expect(await session(owner + "; " + owner)).toBe(401)
	expect(await session(owner + "; pupler_flex_session=")).toBe(401)
	expect(await session("pupler_flex_session=wrong; " + owner)).toBe(401)
	expect(await session(owner, "Bearer invalid")).toBe(401)
	expect(await session(owner, "Basic abcd")).toBe(401)
	expect(await session(owner)).toBe(200)
})

test("registered routes enforce the current role and credential before decoding a body", async () => {
	await setup()
	const other = await member()
	const key = (await request("auth/api-keys", "POST", { name: "admin CLI" })).data.key
	const bearer = { Authorization: "Bearer " + key }
	const malformed = (path: string, method: string, cookie: string, headers = {}) =>
		request(path, method, {}, cookie, { "Content-Type": "text/plain", ...headers })

	// A browser cookie cannot upgrade an explicit API key to a browser session.
	for (const [path, method] of [
		["auth/api-keys", "POST"], ["auth/api-keys/1", "DELETE"], ["auth/password", "POST"],
		["auth/passkeys/options", "POST"], ["auth/connections/abc_123", "PATCH"],
		["users", "POST"], ["users/2", "PATCH"], ["users/2/invite", "POST"],
		["update", "POST"], ["external-integrations/clockify", "POST"], ["import-schedules/1/run", "POST"],
	] as const) {
		expect((await malformed(path, method, owner, bearer)).status, path).toBe(403)
		expect((await malformed(path, method, owner)).status, path).toBe(415)
	}
	expect((await request("offline/snapshot", "GET", undefined, owner, bearer)).status).toBe(403)
	expect((await request("products", "GET", undefined, owner, bearer)).status).toBe(200)
	expect((await request("jobs/events", "GET", undefined, other)).status).toBe(403)
	expect((await request("auth/connections", "GET", undefined, other)).status).toBe(200)
	expect((await request("users/1", "GET", undefined, other)).status).toBe(404)
	expect((await malformed("users", "POST", other)).status).toBe(403)
	expect((await request("users/2", "PATCH", { is_admin: true })).status).toBe(200)
	expect((await request("users/1", "GET", undefined, other)).status).toBe(200)
	expect((await request("users/2", "PATCH", { is_admin: false })).status).toBe(200)
	expect((await request("users", "GET", undefined, other)).status).toBe(403)
	expect((await request("users/1", "GET", undefined, other)).status).toBe(404)
	expect((await request("users")).data).toHaveLength(2)
})

test("only registered methods and complete paths reach the resource handler", async () => {
	await setup()
	const group = (await request("groups", "POST", { name: "Keep" })).data
	const path = "groups/" + group.id
	for (const invalid of [path + "/", path + "/extra", "groups//" + group.id, "groups/:id", "groups/%31", "groups/01", "groups/1/anything/2"]) {
		expect((await request(invalid, "DELETE")).status, invalid).toBe(404)
	}
	expect((await request(path, "POST", { name: "Changed" })).status).toBe(405)
	expect((await request(path, "HEAD")).status).toBe(200)
	expect((await request(path)).data.name).toBe("Keep")
	expect((await request("auth/invites/anything/new", "POST", {}, "")).status).toBe(404)
	expect((await request("auth/password", "POST", {}, "")).status).toBe(401)
})

test("native CLI uses the standalone server with a revocable API key and protects output files", async () => {
	await setup()
	const config = join(root, "config.json")
	const apiKey = (await request("auth/api-keys", "POST", { name: "CLI" })).data
	const cli = (...args: string[]) => Bun.spawnSync([join(import.meta.dir, "../../dist/pupler-cli-flex"), "--json", ...args], {
		cwd: root,
		env: { PUPLER_CONFIG_PATH: config, PUPLER_API_KEY: apiKey.key, HOME: root },
	})
	expect(cli("config", "set-url", base).exitCode).toBe(0)
	const saved = readFileSync(config, "utf8")
	for (const url of ["https://user:password@testing.invalid", "https://example.test/other", "http://localhost:90000", "https://example..test", "http://[::1].test"]) {
		expect(cli("config", "set-url", url).exitCode).toBe(1)
		expect(readFileSync(config, "utf8")).toBe(saved)
	}
	const product = cli("products", "create", "--name", "Juice", "--category", "Drinks", "--is-perishable", "false")
	expect(product.exitCode).toBe(0)
	const id = String(JSON.parse(product.stdout.toString()).id)
	const bytes = readFileSync("src/web/favicon.png")
	writeFileSync(join(root, "input.png"), bytes)
	expect(cli("products", "picture", "upload", id, "--file", "input.png").exitCode).toBe(0)
	const get = () => cli("products", "picture", "get", id, "--output", "output.png")
	expect(get().exitCode).toBe(0)
	expect(readFileSync(join(root, "output.png"))).toEqual(bytes)
	writeFileSync(join(root, "output.png"), "keep")
	expect(get().exitCode).toBe(1)
	expect(readFileSync(join(root, "output.png"), "utf8")).toBe("keep")
	expect((await request("auth/api-keys/" + apiKey.id, "DELETE")).status).toBe(204)
	const rejected = cli("products", "list")
	expect(rejected.exitCode).toBe(1)
	expect(rejected.stderr.toString()).not.toContain(apiKey.key)
	const unrelated = JSON.stringify({ custom: true })
	writeFileSync(config, unrelated)
	expect(cli("config", "clear-url").exitCode).toBe(1)
	expect(cli("config", "set-url", base).exitCode).toBe(1)
	expect(readFileSync(config, "utf8")).toBe(unrelated)
})

test("PUT replaces optional fields while PATCH preserves them and missing required values roll back", async () => {
	await setup()
	const created = (await request("products", "POST", {
		name: "Juice", category: "Drinks", barcode: "123", default_unit: "l", is_perishable: true,
	})).data
	const patched = await request("products/1", "PATCH", { name: "Orange juice" })
	expect(patched.data).toMatchObject({ name: "Orange juice", barcode: "123", default_unit: "l" })
	expect((await request("products/1", "PUT", { name: "Soda", category: "Drinks" })).status).toBe(400)
	expect((await request("products/1")).data).toEqual(patched.data)
	const replaced = await request("products/1", "PUT", { name: "Soda", category: "Drinks", is_perishable: false })
	expect(replaced.status).toBe(200)
	expect(replaced.data).toMatchObject({ name: "Soda", barcode: null, default_unit: null, is_perishable: false, created_at: created.created_at })
	await request("shopping-lists", "POST", { name: "Party" })
	await request("shopping-list-items", "POST", { shopping_list_id: 2, name: "Drink", quantity: 1, unit: "can", done: false, notes: "Cold", product_id: 1 })
	const values = { name: "Soda", quantity: 3, unit: "can", done: false }
	expect((await request("shopping-list-items/1", "PUT", { ...values, shopping_list_id: 1 })).status).toBe(400)
	expect((await request("shopping-list-items/1", "PUT", values)).data).toMatchObject({ ...values, shopping_list_id: 2, product_id: null, notes: null })
	const other = await member()
	const project_id = (await request("projects", "POST", { name: "Maps" })).data.id
	const started_at = "2026-03-10T09:00:00.000Z"
	const ended_at = "2026-03-10T10:00:00.000Z"
	const point = { project_id, started_at, ended_at }
	expect((await request("time-entries", "POST", point)).data.user_id).toBeNull()
	expect((await request("time-entries", "POST", { ...point, description: "Test" }, other)).data.user_id).toBe(2)
	expect((await request("time-entries/2", "PUT", point, other)).data).toMatchObject({ ...point, user_id: 2, description: null })
	expect((await request("time-entries/2", "PUT", { user_id: 1 }, other)).status).toBe(403)
})

test("catalog sorting orders names, active projects and decimal values", async () => {
	await setup()
	const colors = ["#ba5a31", "#2d7c6f", "#6f5aa8", "#b7791f", "#3f6f9f"]
	for (const name of ["Honey", "Apple", "Apple", "Ääni ⌚", "Bakery 🍞"]) {
		await request("products", "POST", { is_perishable: false, name, category: "Food" })
		const created = await request("projects", "POST", { name, archived_at: name === "Apple" ? "2026-01-02T00:00:00Z" : null })
		expect(created.data.color).toBe(colors[Array.from(name).reduce((sum, ch) => sum + ch.charCodeAt(0), 0) % colors.length])
	}
	const ids = async (path: string) => (await request(path)).data.map((r: { id: number }) => r.id)
	expect(await ids("products")).toEqual([2, 3, 5, 1, 4])
	expect(await ids("products?sort=id&offset=2&limit=2")).toEqual([3, 4])
	expect(await ids("projects")).toEqual([5, 1, 4, 2, 3])
	for (const total_amount of [10.5, 0, -4.25, 2.25, null]) {
		await request("receipts", "POST", { store_name: "Cafe", purchased_at: "2026-03-10T10:15:00Z", currency: "EUR", total_amount })
	}
	expect(await ids("receipts?sort=total_amount")).toEqual([5, 3, 2, 4, 1])
	expect(await ids("receipts?sort=total_amount&order=desc")).toEqual([1, 4, 2, 3, 5])
})

test("private lists, viewer and editor roles, hiding, soft removal and restoration", async () => {
	await setup()
	const other = await member()
	const input = { name: "Leipä 🍞", quantity: 1.25, unit: "kg", done: false }
	expect((await request("shopping-list-items", "POST", input)).data).toMatchObject(input)
	expect((await request("shopping-list-items", "GET", undefined, other)).data).toEqual([])
	expect((await request("shopping-list-items/1", "GET", undefined, other)).status).toBe(404)
	expect((await request("shopping-lists/1/members", "POST", { username: "other", role: "viewer" })).status).toBe(201)
	expect((await request("shopping-list-items/1", "PATCH", { done: true }, other)).status).toBe(403)
	expect((await request("shopping-lists/1", "PATCH", { hidden: true, name: "unauthorized" }, other)).status).toBe(403)
	expect((await request("shopping-lists/1", "GET", undefined, other)).data.hidden).toBe(false)
	expect((await request("shopping-lists/1", "PATCH", { hidden: true }, other)).data.hidden).toBe(true)
	expect((await request("shopping-lists/1")).data.hidden).toBe(false)
	await request("shopping-lists/1/members/2", "PATCH", { role: "editor" })
	expect((await request("shopping-list-items/1", "PATCH", { done: true }, other)).data.done).toBe(true)
	expect((await request("shopping-list-items/1", "PATCH", { removed: true })).data.done).toBe(false)
	expect((await request("shopping-list-items")).data).toEqual([])
	expect((await request("shopping-list-items?removed=true")).data).toHaveLength(1)
	expect((await request("shopping-list-items/1", "PATCH", { removed: false })).data.removed_at).toBeNull()
	expect((await request("shopping-lists/1/members/2", "DELETE")).status).toBe(204)
	expect((await request("shopping-list-items/1", "GET", undefined, other)).status).toBe(404)
	expect((await request("todos", "POST", { todo_list_id: 1, title: "Test" })).status).toBe(201)
	expect((await request("todos/1", "PATCH", { status: 2 })).data.completed_at).toBeTruthy()
	expect((await request("todos/1", "PATCH", { status: 1 })).data.completed_at).toBeNull()
	expect((await request("todos", "GET", undefined, other)).data).toEqual([])
})

test("timers enforce ownership and project assignment, switch atomically and survive restart", async () => {
	const path = await setup()
	const other = await member()
	await request("clients", "POST", { name: "Company" })
	await request("projects", "POST", { name: "Project", client_id: 1 })
	const started_at = "2026-03-10T09:00:00+02:00"
	const later = "2026-03-10T08:30:00.000Z"
	expect((await request("time-entries/start", "POST", { started_at })).data.started_at).toBe("2026-03-10T07:00:00.000Z")
	expect((await request("time-entries/1/stop", "POST", { ended_at: later })).status).toBe(400)
	expect((await request("time-entries/start", "POST", { started_at: later, project_id: 1 })).status).toBe(400)
	expect((await request("time-entries/1", "PATCH", { project_id: 1 }, other)).status).toBe(404)
	expect((await request("time-entries/start", "POST", { user_id: 1 }, other)).status).toBe(403)
	expect((await request("time-entries/1", "PATCH", { project_id: 1 })).status).toBe(200)
	expect((await request("time-entries/start", "POST", { started_at: later, project_id: 1 })).status).toBe(201)
	expect((await request("time-entries/1")).data.ended_at).toBe(later)
	await stop()
	await start(path)
	expect((await request("time-entries?running=true")).data.map((r: { id: number }) => r.id)).toEqual([2])
	expect((await request("time-entries/2/stop", "POST", { ended_at: "2026-03-10T09:00:00Z" })).status).toBe(200)
	expect((await request("time-entries?running=true")).data).toEqual([])
	expect((await request("time-entries", "GET", undefined, other)).data).toEqual([])
})

test("immediate timer stops still produce positive durations without rewriting supplied times", async () => {
	await setup()
	const project_id = (await request("projects", "POST", { name: "Quick" })).data.id
	for (let i = 0; i < 12; i++) {
		const row = (await request("time-entries/start", "POST", { project_id })).data
		const stop = await request("time-entries/" + row.id + "/stop", "POST", {})
		expect(stop.status).toBe(200)
		expect(Date.parse(stop.data.ended_at)).toBeGreaterThan(Date.parse(row.started_at))
	}
	const start = "2026-03-10T10:00:00Z"
	const manual = await request("time-entries", "POST", { project_id, started_at: start, ended_at: start })
	expect(manual.status).toBe(400)
})

test("SQLite migration preserves sparse IDs, sequence high water marks, credentials and relations", async () => {
	const target = temporary()
	const source = join(root, "legacy.sqlite")
	migrateDatabase(source)
	const sqlite = new Database(source)
	const now = "2026-04-04T20:22:23.123Z"
	sqlite.run("INSERT INTO users (id,name,username,password_hash,is_admin,created_at,updated_at) VALUES (9,?,?,?,1,?,?)", [credentials.name, credentials.username, await Bun.password.hash(credentials.password), now, now])
	sqlite.run("INSERT INTO clients VALUES (41,'Example','#abcdef',NULL,?,?)", [now, now])
	sqlite.run("INSERT INTO projects(id,name,client_id,color,created_at,updated_at) VALUES (77,'Migrated',41,'#fedcba',?,?)", [now, now])
	sqlite.run("UPDATE sqlite_sequence SET seq=123 WHERE name='projects'")
	sqlite.close()
	const original = readFileSync(source)
	const run = () => Bun.spawnSync(["dist/pupler-import", source, target])
	expect(run().exitCode).toBe(0)
	const destination = readFileSync(target)
	expect(run().exitCode).toBe(1)
	expect(readFileSync(target)).toEqual(destination)
	expect(readFileSync(source)).toEqual(original)
	await start(target)
	owner = (await request("auth/login", "POST", credentials, "")).cookie
	expect((await request("projects/77")).data.client.name).toBe("Example")
	expect((await request("projects", "POST", { name: "Next" })).data.id).toBe(124)
})

test("SQLite migration preserves signed instants, rejects invalid ones and permits edits across 1970", async () => {
	const target = temporary()
	const source = join(root, "timestamps.sqlite")
	migrateDatabase(source)
	const earliest = "0001-01-01T00:00:00.000Z"
	const latest = "9999-12-31T23:59:59.999Z"
	const before = "1969-12-31T23:59:58.000Z"
	const minusOne = "1969-12-31T23:59:59.999Z"
	const after = "1970-01-01T00:00:02.000Z"
	const sqlite = new Database(source)
	sqlite.run("INSERT INTO users (id,name,username,password_hash,is_admin,created_at,updated_at) VALUES (1,?,?,?,1,?,?)", [credentials.name, credentials.username, await Bun.password.hash(credentials.password), earliest, after])
	sqlite.run("INSERT INTO projects(id,name,color,created_at,updated_at) VALUES (1,'Epoch','#abcdef',?,?)", [minusOne, latest])
	sqlite.run("INSERT INTO time_entries(id,user_id,project_id,started_at,ended_at,created_at,updated_at) VALUES (1,1,1,?,?,?,?)", [before, after, before, minusOne])
	sqlite.close()
	const run = () => {
		const original = readFileSync(source)
		const result = Bun.spawnSync(["dist/pupler-import", source, target])
		expect(readFileSync(source)).toEqual(original)
		return result
	}
	const setStart = (value: string) => {
		const db = new Database(source)
		db.run("UPDATE time_entries SET started_at = ?", [value])
		db.close()
	}
	for (const bad of ["1969-02-29T00:00:00Z", "0001-01-01T00:00:00+00:01", "9999-12-31T23:59:59-00:01", "not a date"]) {
		setStart(bad)
		const result = run()
		expect(result.exitCode).toBe(1)
		expect(result.stderr.toString()).toContain("Invalid timestamp in started_at")
		expect(existsSync(target)).toBe(false)
	}
	setStart(before)
	expect(run().exitCode).toBe(0)
	await start(target)
	owner = (await request("auth/login", "POST", credentials, "")).cookie
	expect((await request("projects/1")).data).toMatchObject({ created_at: minusOne, updated_at: latest })
	expect((await request("time-entries/1")).data).toMatchObject({ started_at: before, ended_at: after, updated_at: minusOne })
	const report = await request("time-report?" + new URLSearchParams({ from: before, to: after }))
	expect(report.data.total_seconds).toBe(4)
	const edit = await request("time-entries/1", "PATCH", { description: "Imported" })
	expect(edit.status).toBe(200)
	expect(edit.data).toMatchObject({ started_at: before, ended_at: after, description: "Imported" })
	expect(Date.parse(edit.data.updated_at)).toBeGreaterThan(-1)
	await stop()
	await start(target)
	expect((await request("time-entries/1")).data).toMatchObject({ started_at: before, ended_at: after, description: "Imported" })
})

test("REST timers keep negative milliseconds distinct from invalid timestamps", async () => {
	await setup()
	const project_id = (await request("projects", "POST", { name: "Epoch" })).data.id
	const create = (started_at: string) => request("time-entries/start", "POST", { user_id: 1, project_id, started_at })
	const first = await create("1970-01-01T00:59:59.998+01:00")
	expect(first.status).toBe(201)
	expect(first.data.started_at).toBe(new Date(-2).toISOString())
	for (const bad of [new Date(-3).toISOString(), new Date(-2).toISOString(), "1969-11-31T00:00:00Z"]) {
		expect((await create(bad)).status).toBe(400)
	}
	const second = await create(new Date(-1).toISOString())
	expect(second.status).toBe(201)
	expect((await request("time-entries/1")).data.ended_at).toBe(new Date(-1).toISOString())
	const stopTimer = (ended_at: string) => request("time-entries/2/stop", "POST", { ended_at })
	expect((await stopTimer("bad time")).status).toBe(400)
	expect((await stopTimer(new Date(-1).toISOString())).status).toBe(400)
	expect((await stopTimer(new Date(0).toISOString())).status).toBe(200)
	expect((await request("time-report?range=all")).data.total_seconds).toBe(0.002)
})

test("import failure leaves no destination and does not change the source", () => {
	const target = temporary()
	const source = join(root, "invalid.sqlite")
	writeFileSync(source, "bad fixture")
	expect(Bun.spawnSync(["dist/pupler-import", source, target]).exitCode).toBe(1)
	expect(existsSync(target)).toBe(false)
	expect(readFileSync(source, "utf8")).toBe("bad fixture")
})

test("timer shortcuts combine private pins with frequent active projects and suggested descriptions", async () => {
	await setup()
	const other = await member()
	const project = (await request("projects", "POST", { name: "Active" })).data
	const archived = (await request("projects", "POST", { name: "Old" })).data
	const pin = (description: string, method = "PUT", cookie = owner, project_id: number | null = project.id) =>
		request("time-quick-actions", method, { project_id, description }, cookie)
	const add = async (description: string, day: number, project_id = project.id, cookie = owner) => {
		const date = "2026-03-" + String(day).padStart(2, "0")
		const result = await request("time-entries", "POST", {
			description, project_id, user_id: cookie === owner ? 1 : 2, started_at: date + "T10:00:00Z", ended_at: date + "T10:30:00Z",
		}, cookie)
		expect(result.status).toBe(201)
	}
	for (let i = 1; i < 13; i++) await add("Meeting " + i, i)
	await add("Meeting 1", 14)
	await add("  Ääni  ", 15)
	await add("ÄÄNI", 16)
	await add("Closed", 17, archived.id)
	await add("Private", 18, project.id, other)
	expect((await request("projects/" + archived.id, "PATCH", { archived_at: "2026-03-19T10:00:00Z" })).status).toBe(200)
	expect((await pin("Private", "PUT", other)).status).toBe(204)
	expect((await pin("Meeting 3")).status).toBe(204)
	expect((await pin("Personal", "PUT", owner, null)).status).toBe(204)
	const actions = async () => (await request("time-entries?view=timer&user_id=1")).data.quick_actions
	const rows = await actions()
	expect(rows).toHaveLength(8)
	expect(rows[0]).toMatchObject({ description: "Personal", starred: true, project_id: null })
	expect(rows[1]).toMatchObject({ description: "Meeting 3", starred: true, entry_count: 1, total_seconds: 1800 })
	expect(rows[2]).toMatchObject({ description: "Meeting 1", starred: false, entry_count: 2, total_seconds: 3600 })
	expect(rows[3].description).toBe("ÄÄNI")
	expect((await request("time-entries?view=timer", "GET", undefined, other)).data.quick_actions).toMatchObject([{ description: "Private", starred: true }])
	const descriptions = "time-entries?view=descriptions&user_id=1&project_id=" + project.id
	expect((await request(descriptions + "&q=" + encodeURIComponent("ää"))).data).toEqual([{ text: "ÄÄNI", count: 2, latest: "2026-03-16T10:00:00.000Z" }])
	expect((await request(descriptions)).data).toHaveLength(12)
	expect((await request(descriptions, "GET", undefined, other)).status).toBe(403)
	expect((await pin("Meeting 3", "DELETE")).status).toBe(204)
	for (let i = 1; i <= 8; i++) expect((await pin("Pin " + i)).status).toBe(204)
	expect((await actions()).map((row: { description: string }) => row.description)).toEqual([
		"Pin 8", "Pin 7", "Pin 6", "Pin 5", "Pin 4", "Pin 3", "Pin 2", "Pin 1", "Personal",
	])
})

test("spending uses the selected time zone only for that request", async () => {
	await setup({ TZ: "UTC" })
	const product_id = (await request("products", "POST", { is_perishable: false, name: "Coffee", category: "Drink" })).data.id
	const receipt_id = (await request("receipts", "POST", { store_name: "Cafe", purchased_at: "2026-01-31T23:30:00Z", currency: "EUR" })).data.id
	expect((await request("receipt-items", "POST", { receipt_id, product_id, quantity: 1, unit: "pcs", line_total: 10 })).status).toBe(201)
	const endpoint = "spending?range=all&to=2026-02-01T12:00:00Z"
	const local = (await request(endpoint, "GET", undefined, owner + "; pupler_flex_tz=Europe/Helsinki")).data
	expect(local.current_month_totals).toEqual([{ currency: "EUR", total: 10 }])
	expect(local.daily_average_totals[0].day_count).toBe(1)
	for (const suffix of ["", "; pupler_flex_tz=../../etc/passwd", "; pupler_flex_tz=UTC"]) {
		const utc = (await request(endpoint, "GET", undefined, owner + suffix)).data
		expect(utc.current_month_totals).toEqual([])
		expect(utc.daily_average_totals[0].day_count).toBe(2)
	}
})

test("offline report totals preserve a split across a day boundary down to the millisecond", () => {
	const from = Date.parse("2026-03-16T23:59:55.904Z")
	const midnight = from + 4096
	const to = midnight + 3968
	const entry = (id: number, start: number, end: number) => ({
		id, user_id: 1, project_id: 1, started_at: new Date(start).toISOString(), ended_at: new Date(end).toISOString(),
	})
	const report = (entries: ReturnType<typeof entry>[]) => deviceReport({
		user: { id: 1 }, projects: [{ id: 1, name: "Test", client_id: 1 }], clients: [{ id: 1, name: "Client" }],
		incomplete_before: null, entries,
	}, [from, midnight, to], to)
	const original = report([entry(1, from, to)])
	const split = report([entry(1, from, midnight), entry(2, midnight, to)])
	expect(split.total).toBe(original.total)
	expect(split.total).toBe(8.064)
	expect(split.projects[0]!.seconds).toBe(8.064)
	expect(split.clients[0]!.seconds).toBe(8.064)
	expect(split.days.map((day: { seconds: number }) => day.seconds)).toEqual([4.096, 3.968])
})

test("device report boundaries start on Monday and include leap days and year changes", () => {
	const week = calendarBounds(new Date(2027, 0, 3, 10), false)
	expect(week).toHaveLength(8)
	expect(week[0]).toBe(+new Date(2026, 11, 28))
	expect(week[7]).toBe(+new Date(2027, 0, 4))
	const february = calendarBounds(new Date(2028, 1, 21), true)
	expect(february).toHaveLength(30)
	expect(february[0]).toBe(+new Date(2028, 1, 1))
	expect(february[29]).toBe(+new Date(2028, 2, 1))
	const early = calendarBounds(new Date("0004-02-19T12:00:00"), true)
	expect(early).toHaveLength(30)
	expect(early[0]).toBe(Date.parse("0004-02-01T00:00:00"))
	expect(early[29]).toBe(Date.parse("0004-03-01T00:00:00"))
	const epoch = calendarBounds(new Date("1969-12-31T12:00:00"), false)
	expect(epoch[0]).toBe(Date.parse("1969-12-29T00:00:00"))
	expect(epoch[7]).toBe(Date.parse("1970-01-05T00:00:00"))
})

test("calendar ranges preserve distinct instants through both Helsinki clock changes", () => {
	const minute = 60_000
	for (const [from, to, hours] of [
		["2026-03-29T00:00:00+02:00", "2026-03-30T00:00:00+03:00", 23],
		["2026-10-25T00:00:00+03:00", "2026-10-26T00:00:00+02:00", 25],
	] as const) {
		const a = Date.parse(from)
		const b = Date.parse(to)
		expect(b - a).toBe(hours * 60 * minute)
		expect(selectedRange(a, b, b + minute, a - minute)).toEqual([a, b])
		expect(selectedRange(a, b, a + 241 * minute, a + 178 * minute)).toEqual([a + 180 * minute, a + 240 * minute])
		expect(selectedRange(a, b, b, b)).toEqual([b - 15 * minute, b])
	}
})

test("overlapping calendar intervals reuse released lanes and reset after a gap", () => {
	const intervals = [{ start: 5, end: 15 }, { start: 20, end: 21 }, { start: 0, end: 10 }, { start: 10, end: 16 }]
	expect(calendarLanes(intervals)).toEqual([
		{ start: 0, end: 10, lane: 0, count: 2 },
		{ start: 5, end: 15, lane: 1, count: 2 },
		{ start: 10, end: 16, lane: 0, count: 2 },
		{ start: 20, end: 21, lane: 0, count: 1 },
	])
})

test("time reports clip once per entry, group projects, and respect users and clock changes", async () => {
	await setup()
	const other = await member()
	const client = (await request("clients", "POST", { name: "Team" })).data
	for (const name of ["Alpha", "Beta"]) {
		expect((await request("projects", "POST", { name, client_id: client.id })).status).toBe(201)
	}
	for (const [project_id, started_at, ended_at] of [
		[1, "2026-10-24T20:00:00Z", "2026-10-25T02:00:00Z"],
		[2, "2026-10-25T19:00:00Z", "2026-10-25T22:30:00Z"],
		[1, "2026-10-25T22:30:00Z", "2026-10-26T01:00:00Z"],
	]) {
		expect((await request("time-entries", "POST", { user_id: 1, project_id, started_at, ended_at })).status).toBe(201)
	}
	const boundaries = ["2026-10-25T00:00:00+03:00", "2026-10-26T00:00:00+02:00", "2026-10-27T00:00:00+02:00"]
	const route = "time-report?view=days&boundaries=" + encodeURIComponent(JSON.stringify(boundaries))
	const report = (await request(route)).data
	expect(report[0].total_seconds).toBe(8 * 3600)
	expect(report[0].client_totals).toMatchObject([{ client_id: client.id, total_seconds: 28800, project_count: 2, entry_count: 2 }])
	expect(report[0].project_totals.map((p: any) => p.total_seconds)).toEqual([18000, 10800])
	expect(report[1].total_seconds).toBe(3 * 3600)
	const saved = newState((await request("offline/snapshot")).data)
	const bounds = boundaries.map(value => Date.parse(value))
	const local = (now = bounds[2]) => deviceReport(viewOf(saved), bounds, now)
	expect(saved.snapshot.incomplete_before).toBeNull()
	expect(local().complete).toBe(true)
	expect(local().days.map((day: { seconds: number }) => day.seconds)).toEqual(report.map((day: { total_seconds: number }) => day.total_seconds))
	expect(local().total).toBe(11 * 3600)
	expect(local().clients).toEqual([{ name: "Team", id: 1, seconds: 39600, count: 3 }])
	enqueue(saved, "/api/time-entries/1", "PATCH", { ended_at: "2026-10-25T01:00:00Z" })
	enqueue(saved, "/api/time-entries/3", "DELETE", {})
	enqueue(saved, "/api/time-entries/start", "POST", { project_id: 1 }, "2026-10-26T01:30:00Z")
	const changed = local(Date.parse("2026-10-26T02:00:00Z"))
	expect(changed.total).toBe(8 * 3600)
	expect(changed.days.map((row: { seconds: number }) => row.seconds)).toEqual([7 * 3600, 3600])
	expect(changed.projects).toEqual([{ name: "Alpha", id: 1, seconds: 16200, count: 2 }, { name: "Beta", id: 2, seconds: 12600, count: 1 }])
	saved.snapshot.incomplete_before = "2026-10-24T21:00:00Z"
	expect(local().complete).toBe(true)
	saved.snapshot.incomplete_before = "2026-10-24T21:00:01Z"
	expect(local().complete).toBe(false)
	saved.queue = []
	expect(local().total).toBe(11 * 3600)
	expect((await request("time-report?range=all")).data.total_seconds).toBe(12 * 3600)
	expect((await request("time-report?range=all", "GET", undefined, other)).data.total_seconds).toBe(0)
	expect((await request(route + "&user_id=1", "GET", undefined, other)).status).toBe(403)
	expect((await request("time-report?view=days&boundaries=" + encodeURIComponent(JSON.stringify([boundaries[0], boundaries[2]])))).status).toBe(400)
	expect((await request("time-report?range=all&from=" + boundaries[0])).status).toBe(400)
})

test("receipt search, combined filters, totals and stable pages agree across offsets, missing amounts and currencies", async () => {
	await setup()
	const group_id = (await request("groups", "POST", { name: "Home" })).data.id
	const purchased_at = "2026-03-10T01:00:00.123Z"
	for (const values of [
		{ store_name: "MÄKI", group_id: null, currency: "GBP", total_amount: null },
		{ store_name: "Mäki", group_id, currency: "USD", total_amount: 0 },
		{ store_name: "Mäki", group_id, currency: "EUR", total_amount: 1.15 },
		{ store_name: "Mäki", group_id, currency: "EUR", total_amount: null },
		{ store_name: "Other", group_id, currency: "EUR", total_amount: 8 },
		{ store_name: "Mäki", group_id, currency: "EUR", total_amount: 2.2, purchased_at: "2026-03-10T01:00:00.124Z" },
	]) {
		expect((await request("receipts", "POST", { purchased_at, ...values })).status).toBe(201)
	}
	const filters = new URLSearchParams({ q: " mäki ", before: "2026-03-10T03:00:00.124+02:00" })
	const totals = (await request("receipts?view=totals&" + filters)).data
	expect(totals).toEqual([
		{ group_id: null, currency: "GBP", total_amount: null, receipt_count: 1, unknown_count: 1 },
		{ group_id, currency: "EUR", total_amount: 1.15, receipt_count: 2, unknown_count: 1 },
		{ group_id, currency: "USD", total_amount: 0, receipt_count: 1, unknown_count: 0 },
	])
	filters.set("group_id", String(group_id))
	const page = "receipts?view=page&limit=2&" + filters
	const { receipts, next_cursor } = (await request(page)).data
	expect(receipts.map((row: { id: number }) => row.id)).toEqual([4, 3])
	expect(next_cursor).toBeString()
	const tail = (await request(page + "&cursor=" + next_cursor)).data
	expect(tail.receipts.map((row: { id: number }) => row.id)).toEqual([2])
	expect(tail.next_cursor).toBeNull()
	expect((await request("receipts?view=page&q=%235")).data.receipts[0].store_name).toBe("Other")
	for (const bad of ["group_id=0", "group_id=", "group_id=-1", "group_id=text", "cursor=", "before=bad", "limit=101", "q=" + "a".repeat(201)]) {
		expect((await request("receipts?view=page&" + bad)).status).toBe(400)
	}
})

test("linked purchases, spending totals, inventory usage and container cycles", async () => {
	await setup()
	const post = async (path: string, value: object) => {
		const response = await request(path, "POST", value)
		expect(response.status).toBe(201)
		return response.data.id
	}
	const ingredient_id = await post("ingredients", { name: "Rye" })
	const product_id = await post("products", { is_perishable: false, name: "Bread", category: "Food", ingredient_id, barcode: "123" })
	const soap = await post("products", { is_perishable: false, name: "Soap", category: "Supplies" })
	const purchase = (currency: string, purchased_at: string) => post("receipts", { store_name: "Store", purchased_at, currency })
	const receipt_id = await purchase("eur", "2026-03-01T10:00:00Z")
	const line = await post("receipt-items", { receipt_id, product_id, quantity: 1.5, unit: "kg", unit_price: 2.4 })
	await post("receipt-items", { receipt_id, product_id: soap, quantity: 5, unit: "pcs", unit_price: 0.1, line_total: 1.15 })
	const usd = await purchase("USD", "2026-03-02T10:00:00Z")
	await post("receipt-items", { receipt_id: usd, product_id, quantity: 0.75, unit: "kg", line_total: 10 })
	await post("receipt-items", { receipt_id: usd, product_id, quantity: 2, unit: "pcs" })
	const gbp = await purchase("GBP", "2026-02-10T10:00:00Z")
	await post("receipt-items", { receipt_id: gbp, product_id, quantity: 2, unit: "kg", line_total: 8 })
	const container_id = await post("inventory-containers", { name: "Kitchen" })
	const child = await post("inventory-containers", { name: "Shelf", parent_container_id: container_id })
	expect((await request("inventory-containers/" + container_id, "PATCH", { parent_container_id: child })).status).toBe(400)
	const item = { name: "Loaf", product_id, quantity: 1.5, unit: "kg", receipt_item_id: line, container_id }
	await post("inventory-items", item)
	await post("inventory-items", { ...item, quantity: 0.125, consumed_at: "2026-03-02T10:00:00Z" })
	expect((await request("inventory-items", "POST", { ...item, receipt_item_id: 9999 })).status).toBe(400)
	const summary = await request("spending?range=all&to=2026-03-02T12:00:00Z")
	expect(summary.data.item_count).toBe(5)
	expect(summary.data.missing_total_count).toBe(1)
	expect(summary.data.currency_totals).toEqual([{ currency: "EUR", total: 13.52 }, { currency: "GBP", total: 8 }])
	expect(summary.data.categories[0]).toMatchObject({ category: "Food", currency: "EUR", total: 12.37, item_count: 3 })
	expect(summary.data.categories[0].items.map((item: any) => item.amount)).toEqual([8.77, null, 3.6])
	expect(summary.data.current_month_totals).toEqual([{ currency: "EUR", total: 13.52 }])
	expect(summary.data.daily_average_totals[0]).toEqual({ currency: "EUR", total: 6.76, day_count: 2 })
	expect((await request("spending?range=all&days=1")).status).toBe(400)
	expect((await request("spending?to=2026-03-02T12:00:00Z&days=1")).data.item_count).toBe(2)
	const stats = (await request("product-stats")).data
	expect(stats[0]).toMatchObject({ product_name: "Bread", bought_count: 4, used_count: 1, total_cost_sort: 20.37 })
	expect(stats[0].bought_quantities).toEqual([{ unit: "kg", quantity: 4.25 }, { unit: "pcs", quantity: 2 }])
	expect(stats[0].used_quantities).toEqual([{ unit: "kg", quantity: 0.125 }])
	const cursor = (await request("receipts?view=page&limit=1")).data.next_cursor
	expect(JSON.parse(Buffer.from(cursor, "base64url").toString()).id).toBe(usd)
	expect((await request("receipts?view=page&limit=1&cursor=" + cursor)).data.receipts[0].id).toBe(receipt_id)
	expect((await request("receipts?view=page&cursor=oops")).status).toBe(400)
	expect((await request("receipts?view=totals")).data).toContainEqual({ group_id: null, currency: "GBP", unknown_count: 1, total_amount: null, receipt_count: 1 })
	expect((await request("products/" + product_id, "DELETE")).status).toBe(409)
	expect((await request("products/" + product_id)).data.ingredient.name).toBe("Rye")
})

test("recipe detail keeps ordered ingredients, product summaries, meal plans and shopping links consistent", async () => {
	const path = await setup()
	const add = async (path: string, value: object) => {
		const response = await request(path, "POST", value)
		expect(response.status).toBe(201)
		return response.data.id
	}
	const ingredient_id = await add("ingredients", { name: "Tomato", default_unit: "pcs" })
	const other = await add("ingredients", { name: "Onion" })
	const product_id = await add("products", { is_perishable: false, ingredient_id, name: "Cherry tomatoes", category: "Produce", default_unit: "g" })
	const link = await add("product-links", { product_id, label: "Store", url: "https://example.test/tomatoes" })
	expect((await request("product-links/" + link, "PATCH", { url: "javascript:alert(1)" })).status).toBe(400)
	const recipe_id = await add("recipes", { name: "Salad", servings: 2, instructions: "Toss", is_active: true })
	const salt = await add("recipe-ingredients", { recipe_id, name: "Salt", quantity: 0.5, unit: "tsp", is_optional: true })
	const tomato = await add("recipe-ingredients", { recipe_id, ingredient_id, product_id, name: "Tomato", quantity: 200, unit: "g", is_optional: false })
	expect((await request("recipe-ingredients/" + tomato, "PATCH", { ingredient_id: other })).status).toBe(400)
	const meal = { recipe_id, planned_date: "2026-03-02", meal_type: "dinner", servings: 2, status: "planned" }
	expect((await request("meal-plan-items", "POST", { ...meal, planned_date: "2026-02-29" })).status).toBe(400)
	const id = await add("meal-plan-items", meal)
	const item = await add("shopping-list-items", { name: "Tomato", quantity: 1, unit: "pack", done: false, ingredient_id, product_id, source_recipe_id: recipe_id })
	expect((await request("recipes/" + recipe_id, "DELETE")).status).toBe(409)
	await stop()
	await start(path)
	const recipe = (await request("recipes/" + recipe_id)).data
	expect(recipe.recipe_images).toEqual([])
	expect(recipe.ingredients).toHaveLength(2)
	expect(recipe.ingredients[0]).toMatchObject({ id: salt, quantity: 0.5, ingredient: null, product: null, is_optional: true })
	expect(recipe.ingredients[1]).toMatchObject({
		id: tomato, ingredient: { name: "Tomato", default_unit: "pcs" },
		product: { name: "Cherry tomatoes", default_unit: "g", ingredient_id, picture_file: null },
	})
	expect((await request("meal-plan-items?recipe_id=" + recipe_id)).data[0]).toMatchObject({ id, ...meal })
	expect((await request("shopping-list-items/" + item)).data.product).toEqual(recipe.ingredients[1].product)
	expect((await request("recipe-ingredients/" + salt, "DELETE")).status).toBe(204)
	expect((await request("recipe-ingredients/" + tomato, "DELETE")).status).toBe(204)
	expect((await request("meal-plan-items/" + id, "DELETE")).status).toBe(204)
	expect((await request("shopping-list-items/" + item, "PATCH", { source_recipe_id: null })).status).toBe(200)
	expect((await request("recipes/" + recipe_id, "DELETE")).status).toBe(204)
})

test("FlexDB images support replacement, rollback, scoped gallery links and restart", async () => {
	const path = await setup()
	const image = readFileSync("src/web/favicon.png")
	const large = Buffer.concat([image, Buffer.alloc(512 * 1024, 97)])
	const upload = async (target: string, ...files: File[]) => {
		const body = new FormData()
		for (const file of files) body.append("file", file)
		return fetch(base + "/api/" + target, { method: "POST", headers: { Cookie: owner }, body })
	}
	const file = new File([image], "kuva.png", { type: "image/png" })
	const replacement = new File([large], "large.png", { type: "image/png" })
	const invalid = new File(["rejected"], "script.svg", { type: "image/svg+xml" })
	const bytes = async (url: string) => {
		const response = await fetch(base + "/api/" + url, { headers: { Cookie: owner } })
		expect(response.status).toBe(200)
		expect(response.headers.get("content-type")).toBe("image/png")
		expect(response.headers.get("x-content-type-options")).toBe("nosniff")
		return Buffer.from(await response.arrayBuffer())
	}
	await request("products", "POST", { is_perishable: false, name: "Bread", category: "Food" })
	const picture = "products/1/picture"
	expect((await upload(picture, file)).status).toBe(200)
	expect((await request(picture, "GET", undefined, "")).status).toBe(401)
	expect((await upload(picture, invalid)).status).toBe(400)
	expect((await bytes(picture)).equals(image)).toBe(true)
	expect((await upload(picture, replacement)).status).toBe(200)
	expect((await request("products/1")).data.picture_file).not.toHaveProperty("path")
	for (const name of ["Breakfast", "Dinner"]) await request("recipes", "POST", { name, is_active: true })
	const gallery = "recipes/1/pictures"
	expect((await upload(gallery, file, invalid)).status).toBe(400)
	expect((await request(gallery)).data).toEqual([])
	expect((await upload(gallery, file, replacement)).status).toBe(201)
	expect((await request(gallery)).data).toHaveLength(2)
	expect((await request("recipes/2/pictures/1", "DELETE")).status).toBe(404)
	await stop()
	await start(path)
	expect((await bytes(picture)).equals(large)).toBe(true)
	expect((await bytes(gallery + "/1")).equals(image)).toBe(true)
	expect((await bytes(gallery + "/2")).equals(large)).toBe(true)
	expect((await request(picture, "DELETE")).status).toBe(204)
	expect((await request(picture)).status).toBe(404)
	expect((await request(gallery + "/2", "DELETE")).status).toBe(204)
	expect((await request("recipes/1")).data.recipe_images).toHaveLength(1)
	expect((await request("recipes/1", "DELETE")).status).toBe(204)
	expect((await request(gallery + "/1")).status).toBe(404)
})

test("saved history extends the device window only for opened, still-accessible rows", async () => {
	await setup()
	const other = await member()
	await request("projects", "POST", { name: "Study" })
	const epoch = Date.parse("2025-01-01T10:00:00Z")
	const entry = (i: number) => ({
		project_id: 1,
		started_at: new Date(epoch + i * 120000).toISOString(),
		ended_at: new Date(epoch + i * 120000 + 60000).toISOString(),
	})
	for (let i = 0; i < 502; i++) {
		const result = await request("time-entries", "POST", { ...entry(i), user_id: 1 })
		if (result.status !== 201) throw new Error(JSON.stringify(result))
	}
	await request("time-entries", "POST", entry(503), other)
	await request("shopping-lists/1/members", "POST", { username: "other", role: "viewer" })
	for (let i = 0; i < 251; i++) {
		const result = await request("shopping-list-items", "POST", { name: "Archived " + i, quantity: 1, unit: "pcs", done: false, removed: true })
		if (result.status !== 201) throw new Error(JSON.stringify(result))
	}
	const regular = (await request("offline/snapshot")).data
	expect(regular.entries).toHaveLength(500)
	expect(regular.items).toHaveLength(250)
	expect(regular.incomplete_before).toBe(entry(1).ended_at)
	const query = "offline/snapshot?entries=1,1,3,503,600&items=1,1,2"
	const opened = (await request(query)).data
	expect(opened.kept_entries).toEqual([1])
	expect(opened.kept_items).toEqual([1])
	expect(opened.entries).toHaveLength(501)
	expect(opened.items).toHaveLength(251)
	expect(opened.entries.at(-1)).toMatchObject({ id: 1, ...entry(0) })
	const shared = (await request(query, "GET", undefined, other)).data
	expect(shared.kept_items).toEqual([1])
	expect(shared.entries).toHaveLength(1)
	expect(shared.entries[0].id).toBe(503)
	await request("shopping-lists/1/members/2", "DELETE")
	expect((await request(query, "GET", undefined, other)).data.items).toEqual([])
	await request("time-entries/1", "DELETE")
	expect((await request(query)).data.kept_entries).toEqual([])
	for (const params of ["entries=1,-2", "items=0", "entries=abc", "entries=" + Array(101).fill(1).join(",")]) {
		expect((await request("offline/snapshot?" + params)).status).toBe(400)
	}
})

test("offline batches resolve local IDs, reject stale timers and replay safely", async () => {
	const path = await setup()
	const client_id = crypto.randomUUID()
	const sync_session = (await request("offline/sync")).data.sync_session
	const batch = (operations: object[], extra = {}) => request("offline/sync", "POST", { user_id: 1, sync_session, client_id, operations, ...extra })
	const list = { id: crypto.randomUUID(), path: "/api/shopping-lists", method: "POST", local_id: -1, body: { name: "Picnic" } }
	const item = { id: crypto.randomUUID(), path: "/api/shopping-list-items", method: "POST", local_id: -2, body: { name: "Apples", shopping_list_id: -1 } }
	const remove = { id: crypto.randomUUID(), path: "/api/shopping-list-items/-2", method: "DELETE", body: {} }
	const failed = { id: crypto.randomUUID(), path: "/api/users", method: "POST", body: { name: "blocked" } }
	const queued = [list, failed, item, remove]
	const first = await batch(queued)
	expect(first.status).toBe(200)
	expect(first.data.results.map((r: any) => r.status)).toEqual([200, 400, 200, 200])
	expect(first.data.results[2].result.shopping_list_id).toBe(2)
	expect(first.data.results[3].result.removed_at).toBeTruthy()
	expect((await batch(queued)).data).toEqual(first.data)
	expect((await request("shopping-list-items?removed=true")).data).toHaveLength(1)
	expect((await request("shopping-lists")).data).toHaveLength(2)
	expect((await batch([list], { client_id: crypto.randomUUID() })).data.results[0].status).toBe(409)
	expect((await batch([{ ...list, body: { name: "Other" } }])).data.results[0].status).toBe(409)
	expect((await batch([item], { user_id: 2 })).status).toBe(401)
	const project = (await request("projects", "POST", { name: "New" })).data
	const startTimer = { id: crypto.randomUUID(), path: "/api/time-entries/start", method: "POST", local_id: -3, body: { project_id: project.id, started_at: "2026-03-20T09:00:00Z" } }
	const stopTimer = { id: crypto.randomUUID(), path: "/api/time-entries/-3/stop", method: "POST", base_operation_id: startTimer.id, body: { ended_at: "2026-03-20T09:45:00Z" } }
	const timer = (await batch([startTimer])).data.results[0].result
	expect(timer.ended_at).toBeNull()
	expect((await batch([{ ...startTimer, id: crypto.randomUUID(), local_id: -4 }])).data.results[0].status).toBe(409)
	expect((await batch([{ ...stopTimer, base_operation_id: null, expected_updated_at: "2001-01-01T10:00:00Z" }])).data.results[0].status).toBe(409)
	expect((await batch([stopTimer])).data.results[0].status).toBe(200)
	expect((await request("time-entries/1")).data.ended_at).toBe("2026-03-20T09:45:00.000Z")
	await stop()
	await start(path)
	expect((await request("offline/sync")).data.sync_session).toBe(sync_session)
	expect((await batch(queued)).data).toEqual(first.data)
	expect((await batch([list], { sync_session: crypto.randomUUID() })).data.results[0].status).toBe(409)
	expect((await batch([{ ...list, body: { name: "Mismatch" } }])).data.results[0].status).toBe(409)
	expect((await request("shopping-lists")).data).toHaveLength(2)
})

test("a switch receipt versions both timers in a batch and rechecks access to the stopped one", async () => {
	await setup()
	const other = await member()
	const project_id = (await request("projects", "POST", { name: "Timers" })).data.id
	const client_id = crypto.randomUUID()
	const sync_session = (await deviceTransport("sync", undefined, other)).sync_session
	const batch = async (...operations: object[]) =>
		(await deviceTransport("sync", { user_id: 2, client_id, sync_session, operations }, other)).results
	const begin = (local_id: number, hour: number) => ({
		id: crypto.randomUUID(), path: "/api/time-entries/start", method: "POST", local_id,
		body: { project_id, started_at: "2026-03-20T" + hour + ":00:00Z" },
	})
	const a = begin(-1, 10)
	const b = { ...begin(-2, 11), expected_running_id: a.local_id, base_operation_id: a.id }
	const edit = { id: crypto.randomUUID(), path: "/api/time-entries/-1", method: "PATCH", body: { description: "Updated" }, base_operation_id: b.id }
	const finish = { id: crypto.randomUUID(), path: "/api/time-entries/-2/stop", method: "POST", body: { ended_at: "2026-03-20T12:00:00Z" }, base_operation_id: b.id }
	const results = await batch(a, b, edit, finish)
	expect(results.map((row: any) => row.status)).toEqual([200, 200, 200, 200])
	const stopped = results[1].result.stopped
	expect(stopped).toEqual({ id: results[0].result.id, previous_updated_at: results[0].result.updated_at, updated_at: expect.any(String) })
	expect(Date.parse(stopped.updated_at)).toBeGreaterThan(Date.parse(stopped.previous_updated_at))
	expect(Date.parse(results[2].result.updated_at)).toBeGreaterThan(Date.parse(stopped.updated_at))
	expect(results[2].result.description).toBe("Updated")
	expect(results[3].result.ended_at).toBe("2026-03-20T12:00:00.000Z")
	expect(await batch(a, b, edit, finish)).toEqual(results)
	const c = begin(-3, 13)
	const stale = { ...edit, id: crypto.randomUUID() }
	const unrelated = { ...edit, id: crypto.randomUUID(), path: "/api/time-entries/-3" }
	expect((await batch(c, stale, unrelated)).map((row: any) => row.status)).toEqual([200, 409, 409])
	expect((await request("time-entries/" + stopped.id, "PATCH", { user_id: 1 })).status).toBe(200)
	const replay = (await batch(b))[0]
	expect(replay.status).toBe(200)
	expect(replay.result.id).toBe(results[1].result.id)
	expect(replay.result.stopped).toBeNull()
	expect((await batch({ ...edit, id: crypto.randomUUID() }))[0].status).toBe(404)
})

test("offline delivery retries publish once across parallel requests, mixed batches and restart", async () => {
	const path = await setup()
	const client_id = crypto.randomUUID()
	const sync_session = (await request("offline/sync")).data.sync_session
	const batch = async (operations: object[]) => {
		const response = await request("offline/sync", "POST", { user_id: 1, sync_session, client_id, operations })
		expect(response.status).toBe(200)
		return response.data.results as { status: number, result?: { id: number } }[]
	}
	const add = (n: number) => ({
		id: crypto.randomUUID(), local_id: -n, path: "/api/shopping-list-items", method: "POST",
		body: { name: "Retry " + n, shopping_list_id: 1 },
	})
	const first = add(1)
	const replies = await Promise.all(Array.from({ length: 8 }, () => batch([first])))
	expect(replies[0]![0]!.status).toBe(200)
	for (const reply of replies) expect(reply).toEqual(replies[0]!)
	const final = add(49)
	const rejected = { ...final, body: { ...final.body, name: "" } }
	const between = Array.from({ length: 47 }, (_, i) => add(i + 2))
	const batchResult = await batch([first, ...between, rejected, first])
	expect(batchResult).toHaveLength(50)
	expect(batchResult[0]).toEqual(batchResult[49])
	expect(batchResult[48]!.status).toBe(400)
	expect(batchResult.filter(row => row.status === 200)).toHaveLength(49)
	const corrected = await batch([final, first, final])
	expect(corrected[0]!.status).toBe(200)
	expect(corrected[0]).toEqual(corrected[2])
	expect(corrected[1]).toEqual(batchResult[0])
	const conflicts = await batch([add(1), { ...first, body: { ...first.body, name: "Changed" } }])
	expect(conflicts.map(row => row.status)).toEqual([409, 409])
	expect(await batch(between.toReversed())).toEqual(batchResult.slice(1, 48).reverse())

	const ids = [...batchResult.slice(0, 48), corrected[0]!].map(row => row.result!.id).sort((a, b) => a - b)
	const stored = async () => (await request("shopping-list-items")).data.map((row: { id: number }) => row.id).sort((a: number, b: number) => a - b)
	expect(new Set(ids).size).toBe(49)
	expect(await stored()).toEqual(ids)
	await stop()
	await start(path)
	expect(await batch([first, final])).toEqual([batchResult[0]!, corrected[0]!])
	expect(await batch(between)).toEqual(batchResult.slice(1, 48))
	expect((await batch([add(1), { ...first, body: { ...first.body, name: "Changed" } }])).map(row => row.status)).toEqual([409, 409])
	expect(await stored()).toEqual(ids)
})

test("sync receipts, type-safe dependencies and versions survive a cold backup", async () => {
	const source = await setup()
	const client_id = crypto.randomUUID()
	const sync_session = (await request("offline/sync")).data.sync_session
	const snapshot = (await request("offline/snapshot")).data
	const batch = async (operations: object[], extra = {}) => {
		const response = await request("offline/sync", "POST", { account: snapshot.account, user_id: 1, sync_session, client_id, operations, ...extra })
		expect(response.status).toBe(200)
		return response.data.results
	}
	const create = { id: crypto.randomUUID(), local_id: -1, path: "/api/shopping-lists", method: "POST", body: { name: "Travel" } }
	const [list] = await batch([create])
	expect(list.status).toBe(200)
	const saved = join(root, "sync-backup.flexdb")
	await stop()
	const copy = Bun.spawnSync(["dist/pupler-flex", "--backup", source, saved], { timeout: 5000 })
	expect(copy.exitCode, copy.stderr.toString()).toBe(0)
	await start(saved)
	expect((await request("offline/sync")).data.sync_session).toBe(sync_session)
	expect(await batch([create])).toEqual([list])
	const item = { id: crypto.randomUUID(), local_id: -2, path: "/api/shopping-list-items", method: "POST", body: { name: "Tea", shopping_list_id: -1 } }
	const [added] = await batch([item])
	expect(added.result.shopping_list_id).toBe(list.result.id)
	const change = { id: crypto.randomUUID(), path: "/api/shopping-list-items/-2", method: "PATCH", body: { done: true } }
	const wrongType = { ...change, path: "/api/shopping-list-items/-1" }
	const wrongBase = { ...change, base_operation_id: create.id }
	const wrongField = { ...item, id: crypto.randomUUID(), local_id: -3, body: { name: "Missing", shopping_list_id: -2 } }
	const alias = { ...change, local_id: -4 }
	expect((await batch([wrongType, wrongBase, wrongField, alias])).map((r: any) => r.status)).toEqual([409, 409, 409, 400])
	expect((await batch([change], { client_id: crypto.randomUUID() }))[0].status).toBe(409)
	expect((await batch([change], { sync_session: crypto.randomUUID() }))[0].status).toBe(409)
	const [done] = await batch([{ ...change, base_operation_id: item.id }])
	expect(done.result.done).toBe(true)
	const edited = await request("shopping-list-items/" + added.result.id, "PATCH", { name: "Coffee" })
	expect(edited.status).toBe(200)
	const stale = { ...change, id: crypto.randomUUID(), body: { done: false }, expected_updated_at: "2001-01-01T10:00:00Z" }
	expect((await batch([stale]))[0].status).toBe(409)
	expect((await batch([{ ...stale, expected_updated_at: edited.data.updated_at }]))[0].status).toBe(200)
	expect(await batch([item])).toEqual([added])
	expect((await request("shopping-list-items")).data).toMatchObject([{ id: added.result.id, name: "Coffee", done: false }])
})

test("two writes based on one offline version cannot both win in the same millisecond", async () => {
	await setup()
	const sync_session = (await request("offline/sync")).data.sync_session
	const operations = Array.from({ length: 10 }, (_, n) => {
		const local_id = -n - 1
		const base = { id: crypto.randomUUID(), path: "/api/shopping-lists", method: "POST", local_id, body: { name: "Original " + n } }
		const rename = (name: string) => ({
			id: crypto.randomUUID(), path: base.path + "/" + local_id, method: "PATCH", base_operation_id: base.id, body: { name: name + n },
		})
		return [base, rename("First "), rename("Stale ")]
	}).flat()
	const reply = (await request("offline/sync", "POST", { user_id: 1, sync_session, client_id: crypto.randomUUID(), operations })).data
	for (let i = 0; i < reply.results.length; i += 3) {
		const [created, first, stale] = reply.results.slice(i, i + 3)
		expect([created.status, first.status, stale.status]).toEqual([200, 200, 409])
		expect(Date.parse(first.result.updated_at)).toBeGreaterThan(Date.parse(created.result.updated_at))
	}
	expect((await request("shopping-lists")).data.map((row: { name: string }) => row.name).filter((name: string) => name.startsWith("Stale"))).toEqual([])
})

test("a restart preserves replay permissions and never accepts a different account or client", async () => {
	const path = await setup()
	const other = await member()
	const account = (await request("offline/snapshot", "GET", undefined, other)).data.account
	const list = (await request("shopping-lists", "POST", { name: "Together" })).data
	expect((await request("shopping-lists/" + list.id + "/members", "POST", { username: "other", role: "editor" })).status).toBe(201)
	const op = {
		id: crypto.randomUUID(), path: "/api/shopping-list-items", method: "POST",
		body: { name: "Tea", shopping_list_id: list.id },
	}
	const payload = {
		user_id: 2, account, client_id: crypto.randomUUID(), operations: [op],
		sync_session: (await request("offline/sync", "GET", undefined, other)).data.sync_session,
	}
	const sync = (extra = {}, cookie = other) => request("offline/sync", "POST", { ...payload, ...extra }, cookie)
	const created = (await sync()).data
	expect(created.results[0].status).toBe(200)
	expect((await request("shopping-lists/" + list.id + "/members/2", "DELETE")).status).toBe(204)
	await stop()
	await start(path)
	const denied = (await sync()).data.results[0]
	expect(denied.status).toBe(404)
	expect(denied).not.toHaveProperty("result")
	expect((await sync({}, owner)).status).toBe(401)
	expect((await sync({ account: "" })).status).toBe(401)
	expect((await sync({ client_id: crypto.randomUUID() })).data.results[0].status).toBe(409)
	expect((await sync({ account: undefined, user_id: 1 }, owner)).data.results[0].status).toBe(409)
	expect((await request("shopping-lists/" + list.id + "/members", "POST", { username: "other", role: "viewer" })).status).toBe(201)
	expect((await sync()).data).toEqual(created)
	expect((await request("shopping-list-items")).data).toHaveLength(1)
})

test("offline retries recheck both time entry owners and preserve deletion acknowledgements", async () => {
	await setup()
	const other = await member()
	const project_id = (await request("projects", "POST", { name: "Shared project" })).data.id
	const client_id = crypto.randomUUID()
	const sync_session = (await request("offline/sync", "GET", undefined, other)).data.sync_session
	const sync = async (op: object) => {
		const payload = { user_id: 2, client_id, sync_session, operations: [op] }
		return (await request("offline/sync", "POST", payload, other)).data.results[0]
	}
	const create = (user_id: number) => ({
		id: crypto.randomUUID(), path: "/api/time-entries", method: "POST",
		body: { user_id, project_id, started_at: "2026-03-20T09:00:00Z", ended_at: "2026-03-20T10:00:00Z" },
	})
	const own = create(2)
	const first = await sync(own)
	expect(first.status).toBe(200)
	expect(await sync(own)).toEqual(first)
	const path = "time-entries/" + first.result.id
	expect((await request(path, "PATCH", { user_id: 1 })).status).toBe(200)
	expect((await sync(own)).status).toBe(404)

	expect((await request("users/2", "PATCH", { is_admin: true })).status).toBe(200)
	const team = create(1)
	const second = await sync(team)
	expect(second.status).toBe(200)
	const reassigned = "time-entries/" + second.result.id
	expect((await request(reassigned, "PATCH", { user_id: 2 })).status).toBe(200)
	expect((await request("users/2", "PATCH", { is_admin: false })).status).toBe(200)
	expect((await request(reassigned, "GET", undefined, other)).status).toBe(200)
	expect((await sync(team)).status).toBe(404)

	const remove = { id: crypto.randomUUID(), path: "/api/" + reassigned, method: "DELETE", body: {} }
	const receipt = await sync(remove)
	expect(receipt.result).toEqual({ deleted: true, id: second.result.id })
	expect(await sync(remove)).toEqual(receipt)
	expect((await request(reassigned)).status).toBe(404)
})

test("location points enforce creator permissions, track sequences and detach on deletion", async () => {
	await setup()
	const other = await member()
	const input = { name: "Walk", activity_type: "walking" }
	expect((await request("tracks", "POST", input)).status).toBe(201)
	const point = { track_id: 1, sequence: 2, latitude: 61.41111, longitude: 23.45, altitude: -1.2 }
	expect((await request("locations", "POST", point, other)).status).toBe(403)
	expect((await request("locations", "POST", { ...point, latitude: -91 })).status).toBe(400)
	expect((await request("location-points", "POST", point)).status).toBe(201)
	expect((await request("location-points", "POST", point)).status).toBe(409)
	expect((await request("location-points", "POST", { ...point, sequence: 0, latitude: 1e-7 })).status).toBe(201)
	const track = (await request("tracks/1")).data
	expect(track._count.points).toBe(2)
	expect(track.points.map((p: any) => p.sequence)).toEqual([0, 2])
	expect((await request("locations?kind=places")).data).toEqual([])
	expect((await request("locations?kind=places&track_id=1")).status).toBe(400)
	expect((await request("location-points/1", "PATCH", { notes: "test" }, other)).status).toBe(403)
	expect((await request("tracks/1", "DELETE", undefined, other)).status).toBe(403)
	expect((await request("tracks/1", "DELETE")).status).toBe(204)
	expect((await request("locations?kind=places")).data).toHaveLength(2)
})

function authenticator(algorithm = -7, site = base) {
	const { publicKey, privateKey } = algorithm === -8 ? generateKeyPairSync("ed25519") : algorithm === -257
		? generateKeyPairSync("rsa", { modulusLength: 2048 })
		: generateKeyPairSync("ec", { namedCurve: "prime256v1" })
	const raw = publicKey.export({ format: "jwk" })
	const cose = isoCBOR.encode(new Map<number, number | Uint8Array>(algorithm === -8 ? [
		[1, 1], [3, -8], [-1, 6], [-2, Buffer.from(raw.x!, "base64url")],
	] : algorithm === -257 ? [
		[1, 3], [3, -257], [-1, Buffer.from(raw.n!, "base64url")], [-2, Buffer.from(raw.e!, "base64url")],
	] : [
		[1, 2], [3, -7], [-1, 1], [-2, Buffer.from(raw.x!, "base64url")], [-3, Buffer.from(raw.y!, "base64url")],
	]))
	const credential = randomBytes(32)
	const id = credential.toString("base64url")
	const hash = (value: string | Buffer) => createHash("sha256").update(value).digest()
	const client = (type: string, challenge: string, origin: string) => Buffer.from(JSON.stringify({ type, challenge, origin, crossOrigin: false }))
	const rpID = hash(new URL(site).hostname)
	const create = (challenge: string, origin = site) => {
		const attested = Buffer.concat([rpID, Buffer.from([0x45]), Buffer.alloc(20), Buffer.from([0, credential.length]), credential, cose])
		const attestationObject = Buffer.from(isoCBOR.encode(new Map<string, string | Uint8Array | Map<string, never>>([["fmt", "none"], ["attStmt", new Map<string, never>()], ["authData", attested]]))).toString("base64url")
		return { response: { id, rawId: id, type: "public-key", response: { clientDataJSON: client("webauthn.create", challenge, origin).toString("base64url"), attestationObject, transports: ["internal"] } } }
	}
	const assertion = async (counter: number, valid = true) => {
		const { options, challenge_id } = (await request("auth/passkey/options", "POST", {}, "")).data
		const data = client("webauthn.get", options.challenge, site)
		const auth = Buffer.concat([rpID, Buffer.from([5, 0, 0, 0, counter])])
		const signature = sign(algorithm === -8 ? null : "sha256", Buffer.concat([auth, hash(data)]), privateKey)
		if (!valid) signature[0] = signature[0]! ^ 255
		return { challenge_id, response: { id, rawId: id, type: "public-key", response: { clientDataJSON: data.toString("base64url"), authenticatorData: auth.toString("base64url"), signature: signature.toString("base64url") } } }
	}
	return { create, assertion, id, key: Buffer.from(cose).toString("base64url") }
}

test("passkey enrollment, signed login, challenge use, counters and session revocation", async () => {
	await setup()
	const key = authenticator()
	const options = async () => (await request("auth/passkeys/options", "POST", {})).data
	const first = await options()
	expect(first.rp.id).toBe(new URL(base).hostname)
	expect((await request("auth/passkeys", "POST", key.create(first.challenge, "https://other.invalid"))).status).toBe(400)
	expect((await request("auth/passkeys", "POST", key.create(first.challenge))).status).toBe(400)
	const registration = await request("auth/passkeys", "POST", key.create((await options()).challenge))
	expect(registration.status).toBe(201)
	expect(registration.data.transports).toEqual(["internal"])
	expect((await request("auth/passkeys")).data[0]).not.toHaveProperty("public_key")
	const login = (data: object) => request("auth/passkey/verify", "POST", data, "")
	const proof = await key.assertion(1)
	const session = await login(proof)
	expect(session.status).toBe(200)
	expect((await login(proof)).status).toBe(400)
	expect((await login(await key.assertion(1))).status).toBe(401)
	expect((await login(await key.assertion(2, false))).status).toBe(401)
	expect((await login(await key.assertion(2))).status).toBe(200)
	expect((await request("auth/session", "GET", undefined, session.cookie)).status).toBe(200)
	expect((await request("auth/passkeys/1", "DELETE")).status).toBe(204)
	expect((await request("auth/session", "GET", undefined, session.cookie)).status).toBe(401)
	expect((await login(await key.assertion(3))).status).toBe(401)
})

test("single-use passkey invites, replacement and prevention of accidental lockout", async () => {
	await setup()
	await request("users", "POST", { name: "Guest", username: "guest" })
	const invite = async () => {
		const result = await request("users/2/invite", "POST", {})
		expect(result.status).toBe(201)
		return "auth/invites/" + new URL(result.data.url).pathname.split("/").at(-1)
	}
	const old = await invite()
	const path = await invite()
	expect((await request(old)).status).toBe(404)
	expect((await request(path, "GET", undefined, "")).data.user.name).toBe("Guest")
	const options = await request(path + "/options", "POST", {}, "")
	const key = authenticator()
	const signup = await request(path + "/verify", "POST", key.create(options.data.challenge), "")
	expect(signup.status).toBe(200)
	expect(signup.data.user.id).toBe(2)
	expect((await request(path)).status).toBe(404)
	expect((await request("users/1/invite", "POST", {}, signup.cookie)).status).toBe(403)
	expect((await request("auth/passkeys/1", "DELETE", undefined, signup.cookie)).status).toBe(409)
	expect((await request("users/2/passkeys/1", "DELETE")).status).toBe(204)
	expect((await request("auth/session", "GET", undefined, signup.cookie)).status).toBe(401)
})

const callback = "http://127.0.0.1:8080/return?keep=1"
const state = "test &tok=é+#%"

async function oauthPost(route: string, values: Record<string, string>, cookie = "", scopes: string[] = []) {
	const body = new URLSearchParams(values)
	for (const scope of scopes) body.append("scope", scope)
	return fetch(base + "/oauth/" + route, {
		method: "POST", redirect: "manual", body, headers: { Cookie: cookie, Origin: base },
	})
}

async function register(redirect_uri = callback, forward = "", grant_types?: string[]) {
	return fetch(base + "/oauth/register", {
		method: "POST", headers: { "Content-Type": "application/json", "X-Forwarded-For": forward },
		body: JSON.stringify({ client_name: "Test connector", redirect_uris: [redirect_uri], grant_types }),
	})
}

test("OAuth registration rate limits use only the trusted end of a configured proxy chain", async () => {
	const path = await setup()
	const registration = async (forward: string) => {
		const response = await register(callback, forward)
		await response.body?.cancel()
		return response.status
	}
	for (let n = 1; n <= 20; n++) expect(await registration("198.51.100." + n)).toBe(201)
	expect(await registration("203.0.113.1")).toBe(429)
	await stop()
	await start(path, { TRUSTED_PROXY_IPS: "127.0.0.1, 2001:db8::1" })
	for (let n = 0; n < 20; n++) expect(await registration("198.51.100.1, 2001:db8::1")).toBe(201)
	expect(await registration("203.0.113.1, 198.51.100.1, 2001:db8:0::1")).toBe(429)
	expect(await registration("198.51.100.2")).toBe(201)
	for (let n = 0; n < 20; n++) expect(await registration("malformed")).toBe(201)
	expect(await registration("198.51.100.2, invalid")).toBe(429)
	expect(await registration("198.51.100.2")).toBe(201)
	await stop()
	expect(Bun.spawnSync(["dist/pupler-flex", "5996", join(root, "bad.flexdb")], {
		env: { TRUSTED_PROXY_IPS: "127.0.0.1,example.invalid" },
	}).exitCode).toBe(1)
	expect(existsSync(join(root, "bad.flexdb"))).toBe(false)
})

async function connection(scope?: string, cookie = owner, code_verifier = randomBytes(32).toString("base64url"), grantTypes?: string[]) {
	const res = await register(callback, "", grantTypes)
	expect(res.status).toBe(201)
	const { client_id, grant_types } = await res.json()
	if (grantTypes) expect(grant_types).toEqual(grantTypes)
	const resource = base + "/mcp"
	const params = new URLSearchParams({
		client_id, resource, redirect_uri: callback, response_type: "code", state,
		code_challenge: createHash("sha256").update(code_verifier).digest("base64url"), code_challenge_method: "S256",
	})
	if (scope) params.set("scope", scope)
	const begin = await fetch(base + "/oauth/authorize?" + params, { redirect: "manual" })
	expect(begin.status).toBe(303)
	const location = base + begin.headers.get("location")
	const prompt = await fetch(location, { headers: { Cookie: cookie, Accept: "application/json" }, redirect: "manual" })
	expect(prompt.status).toBe(200)
	const consent = await prompt.json()
	expect(consent).toMatchObject({ redirect_uri: callback, client_name: "Test connector" })
	const approval = { request: consent.request, csrf: consent.csrf, decision: "allow" }
	const redeem = { client_id, code_verifier, resource, redirect_uri: callback, grant_type: "authorization_code" }
	return { approval, redeem, params, location, scopes: consent.scope.split(" ") as string[] }
}

async function connect(scope?: string, cookie = owner) {
	const { approval, redeem, scopes } = await connection(scope, cookie)
	const response = await oauthPost("authorize", approval, cookie, scopes)
	expect(response.status).toBe(303)
	const url = new URL(response.headers.get("location")!)
	expect(url.searchParams.get("state")).toBe(state)
	expect(url.searchParams.get("iss")).toBe(base)
	const result = await oauthPost("token", { ...redeem, code: url.searchParams.get("code")! })
	expect(result.status).toBe(200)
	return { ...await result.json(), client_id: redeem.client_id }
}

test("OAuth discovery, registered callbacks, explicit session-bound consent, PKCE and single-use codes", async () => {
	await setup()
	const other = await member()
	const metadata = await (await fetch(base + "/.well-known/oauth-authorization-server")).json()
	expect(metadata).toMatchObject({ issuer: base, code_challenge_methods_supported: ["S256"], registration_endpoint: base + "/oauth/register" })
	expect((await (await fetch(base + "/.well-known/oauth-protected-resource/mcp")).json()).resource).toBe(base + "/mcp")
	for (const uri of ["http://remote.invalid/path", "http://localhost@evil.invalid/path", "https://evil.invalid/foo#fragment", "https://example.org/cb?code=bad"]) {
		expect((await register(uri)).status).toBe(400)
	}
	const { params, approval, location, redeem } = await connection("products:read receipts:read receipts:write")
	expect((await fetch(location, { redirect: "manual" })).headers.get("location")).toBe("/login?connect=" + approval.request)
	for (const [k, v] of [["code_challenge_method", "plain"], ["resource", base + "/api"], ["redirect_uri", "https://unknown.invalid"], ["scope", "admin"]]) {
		const invalid = new URLSearchParams(params)
		invalid.set(k!, v!)
		expect((await fetch(base + "/oauth/authorize?" + invalid, { redirect: "manual" })).status).toBe(400)
	}
	const scopes = ["products:read", "receipts:read"]
	expect((await oauthPost("authorize", approval, other, scopes)).status).toBe(400)
	expect((await oauthPost("authorize", { ...approval, csrf: "bad" }, owner, scopes)).status).toBe(400)
	expect((await oauthPost("authorize", approval, owner, ["inventory:write"])).status).toBe(400)
	expect((await request("auth/connections")).data).toEqual([])
	const response = await oauthPost("authorize", approval, owner, scopes)
	expect(response.status).toBe(303)
	const url = new URL(response.headers.get("location")!)
	expect(url.searchParams.get("state")).toBe(state)
	expect(url.searchParams.get("keep")).toBe("1")
	expect((await oauthPost("authorize", approval, owner, scopes)).status).toBe(400)
	const exchange = { ...redeem, code: url.searchParams.get("code")! }
	expect((await oauthPost("token", { ...exchange, code_verifier: "v".repeat(43) })).status).toBe(400)
	const issued = await (await oauthPost("token", exchange)).json()
	expect(issued).toMatchObject({ expires_in: 900, token_type: "Bearer", scope: scopes.join(" ") })
	expect((await oauthPost("token", exchange)).status).toBe(400)
	expect((await request("products", "GET", undefined, owner, { Authorization: "Bearer " + issued.access_token })).status).toBe(401)
	const grants = (await request("auth/connections")).data
	expect(grants).toHaveLength(1)
	expect(grants[0]).toMatchObject({ client: { name: "Test connector" }, scope: scopes.join(" ") })
	const path = "auth/connections/" + grants[0].id
	expect((await request(path, "DELETE", undefined, other)).status).toBe(404)
	expect((await request(path, "PATCH", { scope: "receipts:read" })).status).toBe(200)
	const refresh = { grant_type: "refresh_token", client_id: redeem.client_id, refresh_token: issued.refresh_token }
	const rotated = await (await oauthPost("token", refresh)).json()
	expect(rotated.scope).toBe("receipts:read")
	expect(rotated.refresh_token).not.toBe(issued.refresh_token)
	expect((await oauthPost("token", refresh)).status).toBe(400)
	expect((await oauthPost("token", { ...refresh, refresh_token: rotated.refresh_token })).status).toBe(400)
	expect((await request("auth/connections")).data).toEqual([])
})

test("OAuth client grant types survive backup and restore, and code-only clients receive no refresh token", async () => {
	const path = await setup()
	const port = new URL(base).port
	for (const types of [[], ["refresh_token"], ["authorization_code", "client_credentials"]]) {
		expect((await register(callback, "", types)).status).toBe(400)
	}
	const pending = await connection("todos:read", owner, undefined, ["authorization_code"])
	const normal = await connection("todos:read", owner, undefined, ["refresh_token", "authorization_code"])
	await stop()
	const restored = join(root, "restored.flexdb")
	const backup = Bun.spawnSync(["dist/pupler-flex", "--backup", path, restored], { timeout: 5000 })
	expect(backup.exitCode, backup.stderr.toString()).toBe(0)
	await start(restored, {}, port)
	for (const { approval, redeem, scopes } of [pending, normal]) {
		const decision = await oauthPost("authorize", approval, owner, scopes)
		const code = new URL(decision.headers.get("location")!).searchParams.get("code")!
		const response = await oauthPost("token", { ...redeem, code })
		expect(response.status).toBe(200)
		const tokens = await response.json() as { access_token: string; refresh_token?: string }
		expect((await rpc(tokens.access_token, "ping")).response.status).toBe(200)
		const refresh = (token: string) => oauthPost("token", { grant_type: "refresh_token", client_id: redeem.client_id, refresh_token: token })
		if (redeem === pending.redeem) {
			expect(tokens.refresh_token).toBeUndefined()
			expect((await refresh(tokens.access_token)).status).toBe(400)
		} else {
			expect(tokens.refresh_token).toBeString()
			expect((await refresh(tokens.refresh_token!)).status).toBe(200)
		}
	}
})

test("PKCE validates the verifier length and alphabet even when its S256 challenge matches", async () => {
	await setup()
	for (const [verifier, valid] of [
		["v".repeat(42), false], ["v".repeat(43), true], ["v".repeat(124) + ".~-_", true], ["v".repeat(129), false],
		["v".repeat(42) + "=", false], ["+".repeat(43), false], ["v".repeat(21) + " " + "v".repeat(21), false], ["ä".repeat(43), false],
	] as const) {
		const { approval, redeem, scopes } = await connection("todos:read", owner, verifier)
		const redirect = await oauthPost("authorize", approval, owner, scopes)
		expect(redirect.status).toBe(303)
		const code = new URL(redirect.headers.get("location")!).searchParams.get("code")!
		const exchange = await oauthPost("token", { ...redeem, code })
		expect(exchange.status).toBe(valid ? 200 : 400)
		expect(await exchange.json()).toMatchObject(valid ? { token_type: "Bearer" } : { error: "invalid_grant" })
	}
})

test("native OAuth deadlines survive restarts, expire independently and never extend on refresh", async () => {
	const path = await setup()
	const port = new URL(base).port
	const fixture = join(root, "age-oauth")
	const compiled = Bun.spawnSync([process.env.FLEXSCRIPT_COMPILER || "./flexscript/build/flexscript", "flex/tests/age-oauth.flex", "-o", fixture], {
		env: { ...process.env, FLEXSCRIPT_LIB: join(import.meta.dir, "../../flexscript/libs") },
	})
	expect(compiled.exitCode, compiled.stderr.toString()).toBe(0)
	const copy = join(root, "oauth-test-copy.flexdb")
	type Deadline = { expires: number; issued: boolean; kind: string }
	const age = async (minutes: number) => {
		await stop()
		if (!existsSync(copy)) copyFileSync(path, copy)
		const changed = Bun.spawnSync([fixture, String(minutes)], { cwd: root })
		expect(changed.exitCode, changed.stderr.toString()).toBe(0)
		await start(copy, {}, port)
		return JSON.parse(changed.stdout.toString()) as { authorizations: Deadline[]; tokens: Deadline[]; uploads: Deadline[] }
	}

	const before = Date.now()
	const auth = await connect("receipts:write")
	const upload = await prepareImage(auth.access_token)
	const pending = await connection("products:read")
	const approved = await connection("products:read")
	const decision = await oauthPost("authorize", approved.approval, owner, approved.scopes)
	const code = new URL(decision.headers.get("location")!).searchParams.get("code")!
	const after = Date.now()
	const initial = await age(6)
	const deadline = (value: number, minutes: number) => {
		expect(value).toBeGreaterThanOrEqual(before + minutes * 60000)
		expect(value).toBeLessThanOrEqual(after + minutes * 60000)
	}
	expect(initial.authorizations).toHaveLength(3)
	for (const row of initial.authorizations) deadline(row.expires, row.issued ? 5 : 10)
	deadline(initial.uploads[0]!.expires, 15)
	deadline(initial.tokens.find(t => t.kind === "access")!.expires, 15)
	const absolute = initial.tokens.find(t => t.kind === "refresh")!.expires
	deadline(absolute, 30 * 24 * 60)
	expect((await oauthPost("token", { ...approved.redeem, code })).status).toBe(400)
	expect((await rpc(auth.access_token, "ping")).response.status).toBe(200)
	const prompt = await fetch(pending.location, { headers: { Cookie: owner, Accept: "application/json" } })
	expect(prompt.status).toBe(200)
	const consent = await prompt.json() as { csrf: string }
	const refresh = (refresh_token: string) => oauthPost("token", { grant_type: "refresh_token", client_id: auth.client_id, refresh_token })
	const rotated = await refresh(auth.refresh_token)
	expect(rotated.status).toBe(200)
	const next = await rotated.json() as { refresh_token: string; access_token: string }

	const middle = await age(5)
	expect(middle.tokens.filter(t => t.kind === "refresh").map(t => t.expires)).toEqual([absolute - 360000, absolute - 360000])
	expect((await oauthPost("authorize", { ...pending.approval, csrf: consent.csrf }, owner, pending.scopes)).status).toBe(400)
	expect((await rpc(auth.access_token, "ping")).response.status).toBe(200)
	await age(5)
	expect((await rpc(auth.access_token, "ping")).response.status).toBe(401)
	expect((await fetch(upload.upload_url, { method: "PUT", body: readFileSync("src/web/favicon.png") })).status).toBe(401)
	expect((await rpc(next.access_token, "ping")).response.status).toBe(200)
	await age(30 * 24 * 60)
	expect((await rpc(next.access_token, "ping")).response.status).toBe(401)
	expect((await refresh(next.refresh_token)).status).toBe(400)
	expect((await request("auth/connections")).status).toBe(200)
}, 30000)

test("OAuth cancellation consumes approval and revocation survives a restart", async () => {
	const path = await setup()
	const { approval, scopes } = await connection()
	const denied = await oauthPost("authorize", { ...approval, decision: "deny" }, owner)
	expect(new URL(denied.headers.get("location")!).searchParams.get("error")).toBe("access_denied")
	expect((await oauthPost("authorize", approval, owner, scopes)).status).toBe(400)
	expect((await request("auth/connections")).data).toEqual([])
	const { client_id, access_token } = await connect()
	expect((await oauthPost("revoke", { client_id, token: access_token })).status).toBe(200)
	await stop()
	await start(path)
	expect((await request("auth/connections")).data).toEqual([])
})

async function rpc(token: string, method: string, params = {}) {
	const response = await fetch(base + "/mcp", {
		method: "POST",
		headers: { Authorization: "Bearer " + token, "Content-Type": "application/json", Accept: "application/json, text/event-stream" },
		body: JSON.stringify({ jsonrpc: "2.0", id: 8, method, params }),
	})
	const body = await response.json() as any
	return { response, body, result: body.result }
}

async function tool(token: string, name: string, args = {}) {
	const { response, result, body } = await rpc(token, "tools/call", { name, arguments: args })
	if (!response.ok || !result || result.isError) throw new Error(name + " failed with " + JSON.stringify(body))
	return result.structuredContent ?? result.content[0]
}

async function rejected(token: string, name: string, args = {}) {
	const { response, result } = await rpc(token, "tools/call", { name, arguments: args })
	expect(response.status).toBe(200)
	expect(result.isError).toBe(true)
	return result.content[0].text
}

test("MCP SDK initialization, full tool catalog, authentication and live scope changes", async () => {
	await setup()
	const unauthenticated = await fetch(base + "/mcp", { headers: { Cookie: owner } })
	expect(unauthenticated.status).toBe(401)
	expect(unauthenticated.headers.get("www-authenticate")).toContain("oauth-protected-resource/mcp")
	const apiKey = (await request("auth/api-keys", "POST", { name: "test" })).data.key
	expect((await rpc(apiKey, "ping")).response.status).toBe(401)
	const { access_token, refresh_token } = await connect("receipts:read")
	expect((await rpc(refresh_token, "ping")).response.status).toBe(401)
	const sdk = new Client({ name: "test", version: "1" })
	try {
		await sdk.connect(new StreamableHTTPClientTransport(new URL(base + "/mcp"), { requestInit: { headers: { Authorization: "Bearer " + access_token } } }))
		const tools = (await sdk.listTools()).tools
		expect(tools).toHaveLength(98)
		const catalog = JSON.parse(readFileSync("flex/mcp/tools.json", "utf8"))
		expect((await rpc(access_token, "tools/list")).result.tools).toEqual(catalog)
		const scopes = new Set(tools.flatMap(t => (t._meta?.securitySchemes as { scopes: string[] }[]).flatMap(s => s.scopes)))
		const metadata = await (await fetch(base + "/.well-known/oauth-protected-resource/mcp")).json() as { scopes_supported: string[] }
		expect(scopes).toEqual(new Set(metadata.scopes_supported))
		expect(tools.find(t => t.name === "delete_receipt")?.annotations?.destructiveHint).toBe(true)
		const account = await sdk.callTool({ name: "get_account", arguments: {} })
		expect(account.structuredContent).toMatchObject({ user: { username: credentials.username }, scopes: ["receipts:read"] })
	} finally { await sdk.close() }
	const denied = await rpc(access_token, "tools/call", { name: "list_inventory_items", arguments: {} })
	expect(denied.response.status).toBe(403)
	expect(denied.body.scope).toBe("inventory:read")
	const grant = (await request("auth/connections")).data[0]
	expect(grant.last_used_at).toBeTruthy()
	await request("auth/connections/" + grant.id, "PATCH", { scope: "inventory:read" })
	expect((await tool(access_token, "list_inventory_items")).items).toEqual([])
	expect((await rpc(access_token, "tools/call", { name: "list_receipts" })).response.status).toBe(403)
	await rejected(access_token, "list_inventory_items", { limit: 101 })
	await request("auth/connections/" + grant.id, "DELETE")
	expect((await rpc(access_token, "ping")).response.status).toBe(401)
})

test("MCP list roles, per-member hiding, paging, soft removal and sharing lifecycle", async () => {
	await setup()
	const second = await member()
	const permissions = "shopping_lists:read shopping_lists:write"
	const { access_token: a } = await connect(permissions)
	const { access_token: b } = await connect(permissions, second)
	const list_id = (await tool(a, "create_shopping_list", { name: "Private" })).id
	expect((await tool(b, "list_shopping_lists")).shopping_lists).toEqual([])
	await rejected(b, "get_shopping_list", { list_id })
	const item_id = (await tool(a, "create_shopping_list_item", { list_id, name: "Apple" })).id
	await tool(a, "share_shopping_list", { list_id, username: "other", role: "viewer" })
	expect((await tool(b, "get_shopping_list", { list_id })).role).toBe("viewer")
	expect((await tool(b, "list_shopping_list_members", { list_id })).members).toHaveLength(2)
	await rejected(b, "rename_shopping_list", { list_id, name: "Forbidden" })
	await rejected(b, "update_shopping_list_item", { item_id, changes: { done: true } })
	expect((await tool(b, "set_shopping_list_visibility", { list_id, hidden: true })).hidden).toBe(true)
	expect((await tool(a, "get_shopping_list", { list_id })).hidden).toBe(false)
	await tool(a, "set_shopping_list_member_role", { list_id, user_id: 2, role: "editor" })
	expect((await tool(b, "rename_shopping_list", { list_id, name: "Shared" })).name).toBe("Shared")
	expect((await tool(b, "update_shopping_list_item", { item_id, changes: { done: true } })).done).toBe(true)
	expect((await tool(b, "remove_shopping_list_item", { item_id })).done).toBe(false)
	expect((await tool(a, "list_shopping_list_items", { list_id })).items).toEqual([])
	expect((await tool(a, "list_shopping_list_items", { list_id, removed: "removed" })).items).toHaveLength(1)
	await tool(a, "restore_shopping_list_item", { item_id })
	expect((await tool(b, "get_shopping_list_item", { item_id })).removed_at).toBeNull()
	const newer = await tool(b, "create_shopping_list_item", { list_id, name: "Pear" })
	const page = await tool(a, "list_shopping_list_items", { list_id, limit: 1 })
	expect(page.next_before_id).toBe(newer.id)
	expect((await tool(a, "list_shopping_list_items", { list_id, before_id: page.next_before_id })).items[0].id).toBe(item_id)
	await tool(a, "remove_shopping_list_member", { list_id, user_id: 2 })
	await rejected(b, "get_shopping_list_item", { item_id })
	expect((await tool(a, "delete_shopping_list", { list_id })).success).toBe(true)
})

test("list permissions follow the exact list and member across REST, MCP and offline changes", async () => {
	await setup()
	const other = await member()
	const { access_token } = await connect("shopping_lists:read shopping_lists:write", other)
	const list = async (label: string, role?: string) => {
		const id = (await request("shopping-lists", "POST", { name: label })).data.id
		const item = { name: label, quantity: 1, unit: "pcs", done: false, shopping_list_id: id }
		const item_id = (await request("shopping-list-items", "POST", item)).data.id
		if (role) expect((await request(`shopping-lists/${id}/members`, "POST", { username: "other", role })).status).toBe(201)
		return { id, item_id }
	}
	const editable = await list("Editable", "editor")
	const shared = await list("Shared", "viewer")
	const hidden = await list("Private")
	const read = (path: string) => request(path, "GET", undefined, other)
	const path = (id: number) => "shopping-list-items/" + id
	const snapshot = async () => (await read("offline/snapshot")).data.items.map((row: { id: number }) => row.id).sort((a: number, b: number) => a - b)
	const client_id = crypto.randomUUID()
	const sync_session = (await read("offline/sync")).data.sync_session
	const change = (item: number) => ({ id: crypto.randomUUID(), method: "PATCH", path: "/api/" + path(item), body: { done: true } })
	const sync = async (operations: object[]) => (await request("offline/sync", "POST", { user_id: 2, client_id, sync_session, operations }, other)).data.results
	expect(await snapshot()).toEqual([editable.item_id, shared.item_id])
	expect((await read(path(hidden.item_id))).status).toBe(404)
	expect((await tool(access_token, "get_shopping_list_item", { item_id: shared.item_id })).name).toBe("Shared")
	await rejected(access_token, "update_shopping_list_item", { item_id: shared.item_id, changes: { done: true } })
	const edits = [change(editable.item_id), change(shared.item_id), change(hidden.item_id)]
	expect((await sync(edits)).map((row: { status: number }) => row.status)).toEqual([200, 403, 404])
	expect((await sync([edits[0]!]))[0].result.id).toBe(editable.item_id)
	expect((await request(path(editable.item_id))).data.done).toBe(true)
	expect((await request(path(shared.item_id))).data.done).toBe(false)
	expect((await request(path(hidden.item_id))).data.done).toBe(false)
	expect((await request(`shopping-lists/${editable.id}/members/2`, "DELETE")).status).toBe(204)
	expect(await snapshot()).toEqual([shared.item_id])
	expect((await read(path(editable.item_id))).status).toBe(404)
	await rejected(access_token, "get_shopping_list_item", { item_id: editable.item_id })
	expect((await sync([change(editable.item_id)]))[0].status).toBe(404)
	const replay = (await sync([edits[0]!]))[0]
	expect(replay.status).toBe(404)
	expect(replay).not.toHaveProperty("result")
})

test("MCP inventory, partial and full consumption, nested containers, cycle prevention and detachment", async () => {
	await setup()
	const { access_token: token } = await connect("inventory:read inventory:write")
	const container_id = (await tool(token, "create_inventory_container", { name: "Kitchen" })).id
	const child = await tool(token, "create_inventory_container", { name: "Box", parent_container_id: container_id })
	await rejected(token, "update_inventory_container", { container_id, changes: { parent_container_id: child.id } })
	const item_id = (await tool(token, "create_inventory_item", { name: "Apples", quantity: 3, container_id })).id
	expect((await tool(token, "get_inventory_container", { container_id })).child_containers[0].id).toBe(child.id)
	expect((await tool(token, "list_inventory_containers", { parent_container_id: null })).containers).toMatchObject([{ available_item_count: 1, child_container_count: 1 }])
	expect((await tool(token, "update_inventory_item", { item_id, changes: { notes: "green" } })).notes).toBe("green")
	await rejected(token, "consume_inventory_item", { item_id, quantity: -1 })
	expect((await tool(token, "consume_inventory_item", { item_id, quantity: 1.25 })).quantity).toBe(1.75)
	expect((await tool(token, "consume_inventory_item", { item_id })).consumed_at).toBeTruthy()
	await rejected(token, "consume_inventory_item", { item_id })
	expect((await tool(token, "list_inventory_items")).items).toEqual([])
	expect((await tool(token, "list_inventory_items", { status: "consumed" })).items[0].id).toBe(item_id)
	await tool(token, "delete_inventory_container", { container_id })
	expect((await tool(token, "get_inventory_item", { item_id })).container_id).toBeNull()
	expect((await tool(token, "get_inventory_container", { container_id: child.id })).parent_container_id).toBeNull()
	expect((await tool(token, "delete_inventory_item", { item_id })).success).toBe(true)
})

const receiptInput = () => ({
	store_name: "Market", purchased_at: "2026-09-26T12:30:00+03:00", currency: "EUR", total_amount: 5.2,
	idempotency_key: crypto.randomUUID(),
	lines: [{ new_product: { name: "Milk", category: "Dairy", is_perishable: true, barcode: "123" }, quantity: 2, unit: "L", unit_price: 2.5 }],
})

async function prepareImage(token: string) {
	return tool(token, "prepare_receipt_image_upload", { filename: "original.png", content_type: "image/png" })
}

test("MCP receipt imports bind images to a grant, roll back and replay, and preserve inventory when deleted", async () => {
	await setup()
	const { access_token: token } = await connect()
	const { access_token: limited } = await connect("receipts:write receipts:read")
	const upload = await prepareImage(token)
	const png = readFileSync("src/web/favicon.png")
	const put = (url: string, body: Buffer<ArrayBuffer> | string) => fetch(url, { method: "PUT", body })
	expect((await put(upload.upload_url, "invalid bytes")).status).toBe(400)
	expect((await put(upload.upload_url, png)).status).toBe(200)
	expect((await put(upload.upload_url, png)).status).toBe(401)
	const image_id = upload.image_id
	await rejected(limited, "get_uploaded_receipt_image", { image_id })
	await rejected(limited, "create_receipt", receiptInput())
	const input = { ...receiptInput(), image_id }
	const bad = { ...input, lines: [...input.lines, { product_id: 999, quantity: 1, unit: "kg" }] }
	await rejected(token, "create_receipt", bad)
	expect((await request("products")).data).toEqual([])
	expect((await request("receipts")).data).toEqual([])
	expect(await tool(token, "get_uploaded_receipt_image", { image_id })).toMatchObject({ type: "image", data: png.toString("base64"), mimeType: "image/png" })
	const receipt = await tool(token, "create_receipt", input)
	expect(receipt.totals).toMatchObject({ calculated_total: 5, reported_total: 5.2, difference: 0.2 })
	expect(receipt.receipt_items[0].product.name).toBe("Milk")
	const receipt_id = receipt.id
	expect(await tool(token, "create_receipt", Object.fromEntries(Object.entries(input).reverse()))).toEqual(receipt)
	await rejected(token, "create_receipt", { ...input, currency: "USD" })
	await rejected(token, "get_uploaded_receipt_image", { image_id })
	const product_id = receipt.receipt_items[0].product.id
	expect((await tool(token, "search_products", { query: "milk", barcode: "123" })).products).toHaveLength(1)
	expect((await tool(token, "list_receipts", { store_name: "mark" })).receipts).toHaveLength(1)
	expect((await tool(token, "list_receipt_groups")).groups).toEqual([])
	expect((await tool(token, "get_receipt", { receipt_id })).receipt_items).toHaveLength(1)
	expect((await tool(token, "get_receipt_image", { receipt_id })).data).toBe(png.toString("base64"))
	const update = await tool(token, "update_receipt", { receipt_id, changes: { total_amount: 5 } })
	expect(update.totals.warnings).toEqual([])
	const extra = { receipt_id, idempotency_key: crypto.randomUUID(), lines: [{ product_id, quantity: 0.5, unit: "kg", line_total: -0.5 }] }
	const full = await tool(limited, "add_receipt_lines", extra)
	expect(full.totals.calculated_total).toBe(4.5)
	expect(await tool(limited, "add_receipt_lines", extra)).toEqual(full)
	const line_id = full.receipt_items[1].id
	await tool(token, "update_receipt_line", { line_id, changes: { line_total: null } })
	expect((await tool(token, "get_receipt", { receipt_id })).totals.calculated_total).toBeNull()
	const item = await tool(token, "create_inventory_item", { name: "Milk", product_id, receipt_item_id: line_id })
	await tool(token, "delete_receipt_line", { line_id })
	expect((await tool(token, "get_inventory_item", { item_id: item.id })).receipt_item_id).toBeNull()
	await tool(token, "update_inventory_item", { item_id: item.id, changes: { receipt_item_id: receipt.receipt_items[0].id } })
	const next = await prepareImage(token)
	expect((await put(next.upload_url, png)).status).toBe(200)
	expect((await tool(token, "replace_receipt_image", { receipt_id, image_id: next.image_id })).image_attached).toBe(true)
	expect((await tool(token, "remove_receipt_image", { receipt_id })).success).toBe(true)
	expect((await tool(token, "delete_receipt", { receipt_id })).success).toBe(true)
	expect((await tool(token, "get_inventory_item", { item_id: item.id })).receipt_item_id).toBeNull()
	expect((await request("receipt-items")).data).toEqual([])
})

test("MCP image transport handles the full 10 MiB without exceeding the JSON buffer and revocation invalidates links", async () => {
	await setup()
	const { access_token, client_id } = await connect()
	const upload = await prepareImage(access_token)
	const bytes = Buffer.alloc(10485760, 42)
	readFileSync("src/web/favicon.png").copy(bytes)
	expect((await fetch(upload.upload_url, { method: "PUT", body: Buffer.alloc(10485761) })).status).toBe(413)
	expect((await fetch(upload.upload_url, { method: "PUT", body: bytes })).status).toBe(200)
	const image = await tool(access_token, "get_uploaded_receipt_image", { image_id: upload.image_id })
	expect(Buffer.from(image.data, "base64").equals(bytes)).toBe(true)
	const pending = await prepareImage(access_token)
	await oauthPost("revoke", { client_id, token: access_token })
	expect((await fetch(pending.upload_url, { method: "PUT", body: bytes.subarray(0, 40) })).status).toBe(401)
}, 15000)

test("the packaged worker caches only public shell assets and never intercepts data requests", async () => {
	await start()
	const script = await fetch(base + "/service-worker.js")
	expect(script.status).toBe(200)
	const handlers = new Map<string, (event: any) => void>()
	const assets = new Set<string>()
	const removed: string[] = []
	const cache = {
		async addAll(requests: Request[]) {
			for (const request of requests) {
				const url = new URL(request.url)
				expect(url.origin).toBe(base)
				expect(request.redirect).toBe("error")
				expect(url.pathname.startsWith("/api/")).toBe(false)
				const response = await fetch(request)
				expect(response.status).toBe(200)
				await response.arrayBuffer()
				assets.add(url.pathname)
			}
		},
		match: (path: string) => assets.has(path) ? path : undefined,
	}
	let active = ""
	const worker = {
		location: new URL(base),
		addEventListener: (name: string, handler: (event: any) => void) => handlers.set(name, handler),
		skipWaiting() {},
		clients: { claim() {} },
		caches: {
			open: (key: string) => {
				active = key
				return cache
			},
			keys: () => [active, "pupler-flex-shell-old", "another-app-shell-test"],
			delete: (key: string) => { removed.push(key) },
		},
		fetch: async () => { throw new TypeError("Disconnected") },
	}
	// Execute the bundled classic worker in isolation with a transport fixture.
	// Bun 1.3.11 always reads Request.credentials as "include". Check the
	// construction options, then exercise the actual anonymous fetch.
	class ShellRequest extends Request {
		constructor(url: URL, options: RequestInit) {
			expect(options.credentials).toBe("omit")
			super(url, options)
		}
	}
	new Function("self", "Request", await script.text())(worker, ShellRequest)
	for (const name of ["install", "activate"]) {
		let pending: Promise<void> | undefined
		handlers.get(name)!({ waitUntil: (task: Promise<void>) => { pending = task } })
		await pending
	}
	expect(removed).toEqual(["pupler-flex-shell-old"])
	const dispatch = async (path: string, mode = "navigate", method = "GET") => {
		let value: Promise<string> | undefined
		const request = { url: new URL(path, base).href, mode, method }
		handlers.get("fetch")!({ request, respondWith: (response: Promise<string>) => { value = response } })
		return value
	}
	for (const file of ["sync", "sync-decisions", "sync-store"]) {
		const path = "/flexscript/libs/monolith/" + file + ".js"
		expect(await dispatch(path, "cors")).toBe(path)
	}
	expect(await dispatch("/time/weekly")).toBe("/offline")
	expect(await dispatch("/shoppinglist")).toBe("/offline")
	expect(await dispatch("/api/offline/snapshot")).toBeUndefined()
	expect(await dispatch("/api/offline/sync", "cors", "POST")).toBeUndefined()
	expect(await dispatch("/login")).toBeUndefined()
	expect(await dispatch("https://example.invalid/time")).toBeUndefined()
	expect(await dispatch("/device-model.js?private=1", "cors")).toBeUndefined()
})

function deviceStore(platform: { indexedDB: IDBFactory, navigator: { onLine: boolean } }, transport: (path: string, body?: any) => Promise<any>) {
	return createSyncStore({ name: "test-sync", model: deviceModel, request: transport, platform, interval: 0 })
}

async function deviceTransport(path: string, body?: object, cookie = owner) {
	const response = await request("offline/" + path, body ? "POST" : "GET", body, cookie)
	if (response.status !== 200) throw new Error("Sync request failed with " + response.status)
	return response.data
}

test("offline switching, editing the closed timer and stopping its successor drain on one device", async () => {
	await setup()
	const project_id = (await request("projects", "POST", { name: "Trial" })).data.id
	const first = { project_id, description: "A", started_at: "2026-03-20T10:00:00.000Z" }
	const second = { project_id, description: "B", started_at: "2026-03-20T11:00:00.000Z" }
	const end = "2026-03-20T12:00:00.000Z"
	const account = (await deviceTransport("snapshot")).account
	for (const alreadyRunning of [true, false]) {
		const platform = { indexedDB: new IDBFactory(), navigator: { onLine: true } }
		const statuses: number[] = []
		const device = deviceStore(platform, async (path, body) => {
			const response = await deviceTransport(path, body)
			if (body) statuses.push(response.results[0].status)
			return response
		})
		const running = alreadyRunning && (await request("time-entries/start", "POST", { ...first, user_id: 1 })).data
		await device.start(account, () => {})
		platform.navigator.onLine = false
		const a = alreadyRunning ? running.id : (await device.save("/api/time-entries/start", "POST", first)).local_id
		const b = await device.save("/api/time-entries/start", "POST", second)
		const entries = viewOf(await device.readState()).entries
		const previous = entries.find((row: any) => row.id === a)
		expect(previous.ended_at).toBe(second.started_at)
		await device.save("/api/time-entries/" + a, "PATCH", { ...first, ended_at: previous.ended_at, description: "Edited A" })
		await device.save("/api/time-entries/" + b.local_id + "/stop", "POST", { ended_at: end })
		platform.navigator.onLine = true
		await device.sync()
		const state = await device.readState()
		device.close()
		expect(statuses).toEqual(alreadyRunning ? [200, 200, 200] : [200, 200, 200, 200])
		expect(state.queue).toHaveLength(0)
		const rows = (await deviceTransport("snapshot")).entries
		expect(rows.some((row: any) => !row.ended_at)).toBe(false)
		expect(rows.filter((row: any) => row.description === "Edited A" && row.ended_at === second.started_at)).toHaveLength(alreadyRunning ? 1 : 2)
		expect(rows.filter((row: any) => row.description === "B" && row.ended_at === end)).toHaveLength(alreadyRunning ? 1 : 2)
		for (const row of rows) expect(state.snapshot.entries.find((r: any) => r.id === row.id)).toMatchObject(row)
	}
})

test("a lost switch response restores the stopped row's own version when the clock moves backwards", async () => {
	const target = temporary()
	const source = join(root, "future-version.sqlite")
	migrateDatabase(source)
	const sqlite = new Database(source)
	const startA = new Date(-3000).toISOString()
	const before = "2099-01-01T00:00:00.000Z"
	const after = "2099-01-01T00:00:00.001Z"
	sqlite.run("INSERT INTO users (id,name,username,password_hash,is_admin,created_at,updated_at) VALUES (1,?,?,?,1,?,?)", [credentials.name, credentials.username, await Bun.password.hash(credentials.password), startA, startA])
	sqlite.run("INSERT INTO projects(id,name,color,created_at,updated_at) VALUES (1,'Trial','#abcdef',?,?)", [startA, startA])
	sqlite.run("INSERT INTO time_entries(id,user_id,project_id,started_at,created_at,updated_at) VALUES (1,1,1,?,?,?)", [startA, startA, before])
	sqlite.close()
	expect(Bun.spawnSync(["dist/pupler-import", source, target]).exitCode).toBe(0)
	await start(target)
	owner = (await request("auth/login", "POST", credentials)).cookie
	const platform = { indexedDB: new IDBFactory(), navigator: { onLine: true } }
	const account = (await deviceTransport("snapshot")).account
	const sent: any[] = []
	const transport = async (path: string, body?: any) => {
		const response = await deviceTransport(path, body)
		if (body) {
			sent.push(body)
			if (sent.length === 1) {
				platform.navigator.onLine = false
				throw new TypeError("Reply lost after commit")
			}
		}
		return response
	}
	const device = deviceStore(platform, transport)
	await device.start(account, () => {})
	platform.navigator.onLine = false
	const startB = new Date(-1).toISOString()
	const b = await device.save("/api/time-entries/start", "POST", { project_id: 1, started_at: startB })
	await device.save("/api/time-entries/1", "PATCH", { description: "First edit" })
	await device.save("/api/time-entries/1", "PATCH", { description: "Second edit" })
	await device.save("/api/time-entries/" + b.local_id + "/stop", "POST", { ended_at: new Date(0).toISOString() })
	platform.navigator.onLine = true
	await device.sync()
	expect((await device.readState()).queue).toHaveLength(4)
	device.close()
	await stop()
	await start(target)
	expect((await request("time-entries/1")).data).toMatchObject({ ended_at: startB, updated_at: after })
	const running = (await request("time-entries/2")).data
	expect(running.updated_at).not.toBe(after)
	platform.navigator.onLine = true
	const reopened = deviceStore(platform, transport)
	await reopened.start(undefined, () => {})
	const state = await reopened.readState()
	reopened.close()
	expect(state.queue).toHaveLength(0)
	expect(sent).toHaveLength(5)
	expect(sent[1]).toEqual(sent[0])
	expect(sent[2].operations[0].expected_updated_at).toBe(after)
	expect(sent[3].operations[0].expected_updated_at).toBe("2099-01-01T00:00:00.002Z")
	expect(sent[4].operations[0].expected_updated_at).toBe(running.updated_at)
	expect((await request("time-entries/1")).data).toMatchObject({ description: "Second edit", updated_at: "2099-01-01T00:00:00.003Z" })
	expect((await request("time-entries/2")).data.ended_at).toBe(new Date(0).toISOString())
	expect((await request("time-report?range=all")).data.total_seconds).toBe(3)
})

test("a retried switch uses its committed stop revision and cannot overwrite a later edit", async () => {
	const path = await setup()
	const project_id = (await request("projects", "POST", { name: "Trial" })).data.id
	const a = (await request("time-entries/start", "POST", { user_id: 1, project_id, started_at: "2026-03-20T10:00:00Z" })).data
	const state = newState(await deviceTransport("snapshot"))
	const startB = enqueue(state, "/api/time-entries/start", "POST", { project_id }, "2026-03-20T11:00:00Z")
	enqueue(state, "/api/time-entries/" + a.id, "PATCH", { description: "Offline" })
	enqueue(state, "/api/time-entries/" + startB.local_id + "/stop", "POST", {}, "2026-03-20T12:00:00Z")
	const session = (await deviceTransport("sync")).sync_session
	const sent = attempt(state, session)
	const first = (await deviceTransport("sync", sent)).results[0]
	const closed = (await request("time-entries/" + a.id)).data
	expect(closed.ended_at).toBe("2026-03-20T11:00:00.000Z")
	expect(closed.updated_at).not.toBe(a.updated_at)
	const other = await request("time-entries/" + a.id, "PATCH", { description: "Other device" })
	expect(other.status).toBe(200)
	expect(other.data.updated_at).not.toBe(closed.updated_at)
	await stop()
	await start(path)
	const retry = attempt(state, crypto.randomUUID())
	expect(retry).toEqual(sent)
	const replay = (await deviceTransport("sync", retry)).results[0]
	expect(replay).toEqual(first)
	expect(acknowledge(state, replay)).toBe(1)
	expect(state.snapshot.entries.find((row: any) => row.id === a.id).updated_at).toBe(closed.updated_at)
	const edit = attempt(state, session)
	expect(edit.operations[0].expected_updated_at).toBe(closed.updated_at)
	const conflict = (await deviceTransport("sync", edit)).results[0]
	expect(conflict.status).toBe(409)
	expect(acknowledge(state, conflict)).toBe(-1)
	expect(nextChange(state)).toBeUndefined()
	expect((await request("time-entries/" + a.id)).data.description).toBe("Other device")
	expect((await request("time-entries")).data).toHaveLength(2)
})

test("an IndexedDB outbox recovers the exact request after a lost reply and a killed server", async () => {
	const path = await setup()
	const account = (await deviceTransport("snapshot")).account
	const platform = { indexedDB: new IDBFactory(), navigator: { onLine: true } }
	let sent = ""
	let persisted = ""
	const device = deviceStore(platform, async (path, body) => {
		if (!body) return deviceTransport(path)
		sent = JSON.stringify(body)
		const pending = await device.readState()
		persisted = JSON.stringify(pending.queue[0].attempt)
		await deviceTransport(path, body)
		throw new TypeError("Dropped reply after commit")
	})
	await device.start(account, () => {})
	platform.navigator.onLine = false
	const list = await device.save("/api/shopping-lists", "POST", { name: "Picnic" })
	await device.save("/api/shopping-list-items", "POST", { name: "Buns", shopping_list_id: list.local_id })
	const pending = await device.readState()
	expect(pending.snapshot.lists).toHaveLength(1)
	expect(viewOf(pending).items[0].shopping_list_id).toBe(list.local_id)
	platform.navigator.onLine = true
	await device.sync()
	expect(sent).not.toBe("")
	expect(persisted).toBe(sent)
	expect((await device.readState()).queue).toHaveLength(2)
	device.close()

	server!.kill("SIGKILL")
	await server!.exited
	server = undefined
	await start(path)
	expect((await request("shopping-lists")).data).toHaveLength(2)
	const delivered: string[] = []
	const reopened = deviceStore(platform, async (path, body) => {
		if (body) delivered.push(JSON.stringify(body))
		return deviceTransport(path, body)
	})
	await reopened.start(undefined, () => {})
	expect(delivered).toHaveLength(2)
	expect(delivered[0]).toBe(sent)
	expect(JSON.parse(delivered[1]!).operations[0].body.shopping_list_id).toBe(2)
	const saved = await reopened.readState()
	expect(saved.queue).toHaveLength(0)
	expect(saved.snapshot.items).toMatchObject([{ id: 1, name: "Buns", shopping_list_id: 2 }])
	expect((await request("shopping-lists")).data).toHaveLength(2)
	expect((await request("shopping-list-items")).data).toHaveLength(1)
	reopened.close()
})

test("a version 1 outbox keeps an uncertain old attempt and still sends an independent first attempt", async () => {
	await setup()
	const snapshot = await deviceTransport("snapshot")
	const client_id = crypto.randomUUID()
	const operation = {
		id: crypto.randomUUID(), path: "/api/shopping-lists", method: "POST", body: { name: "Uncertain" },
		local_id: -1, expected_running_id: null, expected_updated_at: null, base_operation_id: null,
	}
	const frozen = { account: snapshot.account, user_id: snapshot.user.id, client_id, sync_session: crypto.randomUUID(), operations: [operation] }
	const time = "2026-03-01T10:00:00Z"
	const timer = {
		...operation, id: crypto.randomUUID(), path: "/api/time-entries/start", body: { started_at: time },
		time, title: "Start", local_id: -2,
	}
	// The previous client saved neither a revision nor an activation token.
	const legacy = { snapshot, client: client_id, next: -3, queue: [{ ...operation, time, title: "Uncertain", attempt: frozen }, timer], error: "" }
	const platform = { indexedDB: new IDBFactory(), navigator: { onLine: false } }
	await new Promise<void>((resolve, reject) => {
		const open = platform.indexedDB.open("test-sync", 1)
		open.onupgradeneeded = () => open.result.createObjectStore("data")
		open.onerror = () => reject(open.error)
		open.onsuccess = () => {
			const tx = open.result.transaction("data", "readwrite")
			tx.objectStore("data").put(snapshot.account, "active")
			tx.objectStore("data").put(legacy, snapshot.account)
			tx.onabort = () => reject(tx.error)
			tx.oncomplete = () => {
				open.result.close()
				resolve()
			}
		}
	})
	const sent: any[] = []
	const store = deviceStore(platform, async (path, body) => {
		if (body) sent.push(body)
		return deviceTransport(path, body)
	})
	await store.start(undefined, () => {})
	expect(await store.readState()).toEqual(legacy)
	expect(viewOf(await store.readState()).lists).toHaveLength(2)
	platform.navigator.onLine = true
	await store.sync()
	const state = await store.readState()
	expect(state.client).toBe(client_id)
	expect(state.next).toBe(-3)
	expect(state.queue).toHaveLength(1)
	expect(state.queue[0].error).toBeTruthy()
	expect(state.queue[0].attempt).toEqual(frozen)
	expect(sent[0]).toEqual(frozen)
	expect(sent[1].operations[0].id).toBe(timer.id)
	expect(viewOf(state).lists).toEqual(snapshot.lists)
	expect(viewOf(state).entries).toMatchObject([{ id: 1 }])
	await store.retry()
	expect(sent).toHaveLength(3)
	expect(sent[2]).toEqual(frozen)
	expect((await request("shopping-lists")).data).toMatchObject(snapshot.lists)
	expect((await request("time-entries")).data).toHaveLength(1)
	await store.discard()
	expect((await store.readState()).queue).toHaveLength(0)
	expect((await store.readState()).snapshot).toEqual({ ...await deviceTransport("snapshot"), saved_at: expect.any(String) })
	store.close()
})

test("discard after a stale edit reloads the winning version and never sends its dependent", async () => {
	await setup()
	const snapshot = await deviceTransport("snapshot")
	const platform = { indexedDB: new IDBFactory(), navigator: { onLine: true } }
	const sent: any[] = []
	const store = deviceStore(platform, async (path, body) => {
		if (body) sent.push(body)
		return deviceTransport(path, body)
	})
	await store.start(snapshot.account, () => {})
	platform.navigator.onLine = false
	const path = "/api/shopping-lists/" + snapshot.lists[0].id
	await store.save(path, "PATCH", { name: "First" })
	await store.save(path, "PATCH", { name: "Second" })
	expect(viewOf(await store.readState()).lists[0].name).toBe("Second")
	expect((await request(path.slice(5), "PATCH", { name: "Winner" })).status).toBe(200)
	platform.navigator.onLine = true
	await store.sync()
	expect(sent).toHaveLength(1)
	const failed = await store.readState()
	expect(failed.queue).toHaveLength(2)
	expect(failed.queue[0].error).toBeTruthy()
	expect(failed.queue[1].attempt).toBeUndefined()
	expect(viewOf(failed).lists).toEqual(snapshot.lists)
	await store.retry()
	expect(sent).toHaveLength(2)
	expect(sent[1]).toEqual(sent[0])
	await store.discard()
	const fresh = await store.readState()
	expect(fresh.queue).toHaveLength(0)
	expect(fresh.snapshot.lists[0].name).toBe("Winner")
	expect(fresh.snapshot.lists).toEqual((await deviceTransport("snapshot")).lists)
	store.close()
})

test("an account change invalidates the old tab and a login-page logout notifies other tabs", async () => {
	await setup()
	const other = await member()
	const platform = { indexedDB: new IDBFactory(), navigator: { onLine: true }, BroadcastChannel }
	const first = deviceStore(platform, deviceTransport)
	const second = deviceStore(platform, (path, body) => deviceTransport(path, body, other))
	const login = deviceStore(platform, deviceTransport)
	const switched = Promise.withResolvers<boolean>()
	const cleared = Promise.withResolvers<boolean>()
	const account = (await deviceTransport("snapshot")).account
	const next = (await deviceTransport("snapshot", undefined, other)).account
	try {
		await first.start(account, (state: unknown) => { if (!state) switched.resolve(true) })
		await second.start(next, (state: unknown) => { if (!state) cleared.resolve(true) })
		expect(await Promise.race([switched.promise, Bun.sleep(1000)])).toBe(true)
		await first.deactivate()
		expect(await second.activeAccount()).toBe(next)
		// Login may be loaded in a new tab without ever calling start.
		await login.deactivate()
		expect(await Promise.race([cleared.promise, Bun.sleep(1000)])).toBe(true)
		expect(await second.activeAccount()).toBeUndefined()
		expect(await second.readState()).toBeUndefined()
	} finally {
		first.close()
		second.close()
		login.close()
	}
})

test("Web Locks serialize account sends and an aborted device write sends nothing", async () => {
	await setup()
	const account = (await deviceTransport("snapshot")).account
	const pending: string[] = []
	let tail = Promise.resolve()
	const locks = {
		request(name: string, run: () => Promise<void>) {
			pending.push(name)
			tail = tail.then(run)
			return tail
		},
	}
	let abortNext = false
	const indexedDB = new IDBFactory()
	const open = indexedDB.open.bind(indexedDB)
	// Abort just this factory's next write transaction after it queues put.
	indexedDB.open = (...args) => {
		const opening = open(...args)
		opening.addEventListener("success", () => {
			const db = opening.result
			const transaction = db.transaction.bind(db)
			db.transaction = (...args) => {
				const tx = transaction(...args)
				if (abortNext && tx.mode === "readwrite") {
					abortNext = false
					const store = tx.objectStore("data")
					const put = store.put.bind(store)
					store.put = (...args) => {
						const writing = put(...args)
						writing.addEventListener("success", () => tx.abort())
						return writing
					}
				}
				return tx
			}
		})
		return opening
	}
	const platform = { indexedDB, navigator: { onLine: true, locks } }
	let sent = 0
	const transport = async (path: string, body?: any) => {
		if (body) sent++
		return deviceTransport(path, body)
	}
	const tabs = [deviceStore(platform, transport), deviceStore(platform, transport)]
	try {
		for (const tab of tabs) await tab.start(account, () => {})
		abortNext = true
		await expect(tabs[0]!.save("/api/shopping-lists", "POST", { name: "Aborted" })).rejects.toThrow()
		expect((await tabs[1]!.readState()).queue).toHaveLength(0)
		expect(sent).toBe(0)
		platform.navigator.onLine = false
		await tabs[0]!.save("/api/shopping-lists", "POST", { name: "Sent" })
		pending.length = 0
		platform.navigator.onLine = true
		await Promise.all(tabs.map(tab => tab.sync()))
		expect(sent).toBe(1)
		expect(pending).toEqual(["test-sync-" + account, "test-sync-" + account])
		expect((await request("shopping-lists")).data.map((row: any) => row.name).sort()).toEqual(["Sent", "Shopping"])
	} finally {
		for (const tab of tabs) tab.close()
	}
})

test("a full session can rotate between the first attempts of two dependent writes", async () => {
	const account = "one"
	const snapshot = { account, user: { id: 1 }, lists: [], items: [], entries: [] }
	const platform = { indexedDB: new IDBFactory(), navigator: { onLine: true } }
	const sessions = [crypto.randomUUID(), crypto.randomUUID()]
	const sent: any[] = []
	// A one-slot test server makes the next discovery rotate. A frozen ID
	// may never be moved to a new session to recover from a conflict.
	const store = deviceStore(platform, async (path, body) => {
		if (path === "snapshot") return snapshot
		if (!body) return { sync_session: sessions[sent.length] }
		const current = body.sync_session === sessions[sent.length]
		const operation = body.operations[0]
		sent.push(body)
		const result = { ...operation.body, id: sent.length, role: "editor" }
		return { results: [{ id: operation.id, status: current ? 200 : 409, result }] }
	})
	try {
		await store.start(account, () => {})
		platform.navigator.onLine = false
		const list = await store.save("/api/shopping-lists", "POST", { name: "Travel" })
		await store.save("/api/shopping-list-items", "POST", { shopping_list_id: list.local_id, name: "Coffee" })
		platform.navigator.onLine = true
		await store.sync()
		expect(sent.map(body => body.sync_session)).toEqual(sessions)
		expect(sent[1].operations[0].body.shopping_list_id).toBe(1)
		expect((await store.readState()).queue).toHaveLength(0)
	} finally {
		store.close()
	}
})

test("an MCP project merge makes an older queued timer edit stale", async () => {
	await setup()
	const { access_token } = await connect("time:write projects:write")
	const source_id = (await request("projects", "POST", { name: "From" })).data.id
	const target_id = (await request("projects", "POST", { name: "To" })).data.id
	const entry = (await request("time-entries/start", "POST", { user_id: 1, project_id: source_id, description: "Original" })).data
	const snapshot = await deviceTransport("snapshot")
	const state = newState(snapshot)
	enqueue(state, "/api/time-entries/" + entry.id, "PATCH", { description: "Old edit" })
	await tool(access_token, "merge_projects", { source_id, target_id })
	const current = (await request("time-entries/" + entry.id)).data
	expect(current.project_id).toBe(target_id)
	expect(Date.parse(current.updated_at)).toBeGreaterThan(Date.parse(entry.updated_at))
	const session = (await deviceTransport("sync")).sync_session
	const reply = (await deviceTransport("sync", attempt(state, session))).results[0]
	expect(reply.status).toBe(409)
	expect(acknowledge(state, reply)).toBe(-1)
	expect((await request("time-entries/" + entry.id)).data.description).toBe("Original")
})

test("two tabs without Web Locks send the same frozen operation and ignore a stale refresh", async () => {
	await setup()
	const account = (await deviceTransport("snapshot")).account
	const platform = { indexedDB: new IDBFactory(), navigator: { onLine: true } }
	const fetching = Promise.withResolvers<void>()
	const release = Promise.withResolvers<void>()
	const bothSent = Promise.withResolvers<void>()
	const copies: string[] = []
	let delay = false
	const transport = async (path: string, body?: object) => {
		if (body) {
			copies.push(JSON.stringify(body))
			if (copies.length === 2) bothSent.resolve()
			await bothSent.promise
		}
		const response = await deviceTransport(path, body)
		if (delay && path === "snapshot") {
			fetching.resolve()
			await release.promise
		}
		return response
	}
	const tabs = [deviceStore(platform, transport), deviceStore(platform, transport)] as const
	for (const tab of tabs) await tab.start(account, () => {})
	delay = true
	const refresh = tabs[0].refreshSnapshot()
	await fetching.promise
	platform.navigator.onLine = false
	await tabs[1].save("/api/shopping-lists", "POST", { name: "Train" })
	platform.navigator.onLine = true
	await Promise.all(tabs.map(tab => tab.sync()))
	release.resolve()
	await refresh
	expect(copies).toHaveLength(2)
	expect(copies[1]).toBe(copies[0])
	for (const tab of tabs) {
		const state = await tab.readState()
		expect(state.queue).toHaveLength(0)
		expect(state.snapshot.lists).toHaveLength(2)
		tab.close()
	}
	expect((await request("shopping-lists")).data).toHaveLength(2)
})

test("an old tab cannot acknowledge into a later activation of the same account", async () => {
	await setup()
	const other = await member()
	const platform = { indexedDB: new IDBFactory(), navigator: { onLine: true } }
	const account = (await deviceTransport("snapshot")).account
	const second = (await deviceTransport("snapshot", undefined, other)).account
	const sent = Promise.withResolvers<void>()
	const release = Promise.withResolvers<void>()
	const old = deviceStore(platform, async (path, body) => {
		const result = await deviceTransport(path, body)
		if (body) {
			sent.resolve()
			await release.promise
		}
		return result
	})
	await old.start(account, () => {})
	await old.save("/api/shopping-lists", "POST", { name: "Private" })
	await sent.promise
	const switched = deviceStore(platform, (path, body) => deviceTransport(path, body, other))
	await switched.start(second, () => {})
	expect((await switched.readState()).snapshot.lists).toHaveLength(0)
	await switched.deactivate()
	switched.close()
	platform.navigator.onLine = false
	const fresh = deviceStore(platform, deviceTransport)
	await fresh.start(account, () => {})
	release.resolve()
	await old.sync()
	expect(await old.readState()).toBeUndefined()
	await expect(old.save("/api/shopping-lists", "POST", { name: "Stale" })).rejects.toThrow()
	expect((await fresh.readState()).queue).toHaveLength(1)
	platform.navigator.onLine = true
	await fresh.sync()
	expect((await fresh.readState()).queue).toHaveLength(0)
	expect((await request("shopping-lists")).data).toHaveLength(2)
	await fresh.deactivate()
	expect(await fresh.activeAccount()).toBeUndefined()
	old.close()
	fresh.close()
})

test("device queue confirms dependencies, persists exact retries and isolates accounts", async () => {
	await setup()
	const other = await member()
	const project = await request("projects", "POST", { name: "Pupler" })
	const original = (await request("offline/snapshot")).data
	expect(original.user).not.toHaveProperty("password_hash")
	expect(original.lists).toHaveLength(1)
	expect((await request("offline/snapshot", "GET", undefined, other)).data.lists).toHaveLength(0)
	const state = newState(original)
	const list = enqueue(state, "/api/shopping-lists", "POST", { name: "Weekend" })
	const item = enqueue(state, "/api/shopping-list-items", "POST", { shopping_list_id: list.local_id, name: "Tea" })
	enqueue(state, "/api/shopping-list-items/" + item.local_id, "PATCH", { done: true })
	const timer = enqueue(state, "/api/time-entries/start", "POST", { project_id: project.data.id }, "2026-03-01T10:00:00Z")
	enqueue(state, "/api/time-entries/" + timer.local_id + "/stop", "POST", {}, "2026-03-01T11:30:00Z")
	expect(viewOf(state).entries[0].ended_at).toBe("2026-03-01T11:30:00Z")
	expect(viewOf(state).items[0].done).toBe(true)
	expect(original.items).toHaveLength(0)
	const session = (await request("offline/sync")).data.sync_session
	const payload = attempt(state, session)
	expect((await request("offline/sync", "POST", { ...payload, account: "wrong" })).status).toBe(401)
	expect((await request("offline/sync", "POST", payload, other)).status).toBe(401)
	expect((await request("offline/sync", "POST", payload)).data.results[0].status).toBe(200)
	expect(attempt(structuredClone(state), crypto.randomUUID())).toEqual(payload)
	for (let i = 0; i < 5; i++) {
		const next = attempt(state, session)
		const answer = (await request("offline/sync", "POST", next)).data.results[0]
		expect(answer.status).toBe(200)
		acknowledge(state, answer)
	}
	expect(state.queue).toHaveLength(0)
	const fresh = (await request("offline/snapshot")).data
	expect(fresh.lists).toHaveLength(2)
	expect(fresh.items[0]).toMatchObject({ name: "Tea", done: true, shopping_list_id: 2 })
	expect(fresh.entries).toHaveLength(1)
	expect(fresh.entries[0].ended_at).toBe("2026-03-01T11:30:00.000Z")
	expect(viewOf(state).entries[0].id).toBe(fresh.entries[0].id)
})

test("offline conflict blocks its dependents while independent shopping changes can sync", () => {
	const saved = newState({ lists: [], items: [], entries: [], user: { id: 1 } })
	const start = enqueue(saved, "/api/time-entries/start", "POST", {})
	expect(() => enqueue(saved, "/api/time-entries/" + start.local_id + "/stop", "POST", {})).toThrow()
	enqueue(saved, "/api/time-entries/" + start.local_id, "PATCH", { description: "review" })
	const list = enqueue(saved, "/api/shopping-lists", "POST", { name: "Local" })
	attempt(saved, crypto.randomUUID())
	acknowledge(saved, { id: start.id, status: 409, error: "Review" })
	expect(nextChange(saved).id).toBe(list.id)
	expect(fromFields(new URLSearchParams("action=x&token=secret&done=false&name=test&quantity=2.5&project_id="))).toEqual({ name: "test", quantity: 2.5, done: false, project_id: null })
})

const integration = { name: "Fixture", workspace_id: "fixture", api_key: "synthetic-clockify-secret" }

test("Clockify integration credentials are protected, settings and schedules are admin-only, recurring times are normalized", async () => {
	const path = await setup({ PUPLER_ENCRYPTION_KEY: randomBytes(32).toString("base64") })
	const other = await member()
	const route = "external-integrations/clockify"
	expect((await request(route, "POST", integration, other)).status).toBe(403)
	const response = await request(route, "POST", integration)
	expect(response.status).toBe(200)
	expect(response.data).toMatchObject({ provider: 1, status: 1, config: { workspace_id: "fixture" }, credentials_configured: true })
	expect(JSON.stringify(response.data)).not.toContain(integration.api_key)
	const integration_id = response.data.id
	const details = "external-integrations/" + integration_id
	expect((await request(details, "PATCH", { workspace_id: "fixture", api_base_url: "https://different.invalid" })).status).toBe(400)
	expect((await request(details, "PATCH", { name: "Other", workspace_id: "fixture" })).data.name).toBe("Other")
	expect((await request(details, "GET", undefined, other)).status).toBe(404)
	expect((await request("external-integrations")).data[0]).not.toHaveProperty("credentials_encrypted_json")
	expect((await request("external-integrations?credentials_encrypted_json=x")).status).toBe(400)
	expect((await request(details, "PATCH", { status: 2 })).data.status).toBe(2)
	expect((await request(details, "PATCH", { status: 1 })).data.status).toBe(1)
	const config = { integration_id, name: "Daily", cadence: 3, timezone: "Europe/Helsinki", dry_run: true, client_ids: [" c1 "] }
	expect((await request("import-schedules", "POST", config, other)).status).toBe(403)
	for (const invalid of [{ timezone: "Not/AZone" }, { lookback_days: 0 }, { cadence: 0 }, { integration_id: 67 }, { user_ids: [1] }, { target_client_id: 77 }]) {
		expect((await request("import-schedules", "POST", { ...config, ...invalid })).status).toBe(400)
	}
	const { data: schedule, status } = await request("import-schedules", "POST", config)
	expect(status).toBe(201)
	expect(JSON.parse(schedule.params_json)).toMatchObject({ lookback_days: 14, dry_run: true, client_ids: ["c1"] })
	expect(Date.parse(schedule.next_run_at) - Date.now()).toBeGreaterThan(22 * 3600000)
	const update = await request("import-schedules/" + schedule.id, "PATCH", { lookback_days: null, next_run_at: "2026-03-29T04:30:00+03:00", status: 2 })
	expect(JSON.parse(update.data.params_json).lookback_days).toBeNull()
	expect(update.data.next_run_at).toBe("2026-03-29T01:30:00.000Z")
	expect(update.data.status).toBe(2)
	await stop()
	expect(readFileSync(path).includes(integration.api_key)).toBe(false)
})

test("Clockify workspace user lookup opens both Bun and native AES-GCM envelopes and fails closed on a wrong key", async () => {
	const received: string[] = []
	const fixture = Bun.serve({
		hostname: "127.0.0.1", port: 0,
		fetch(req) {
			received.push(req.headers.get("X-Api-Key") ?? "")
			return Response.json([{ id: "c2", email: "fixture@example.test" }, { id: "c1", name: "Alice" }])
		},
	})
	try {
		const path = temporary()
		const source = join(root, "compat.sqlite")
		migrateDatabase(source)
		const sqlite = new Database(source)
		const now = new Date().toISOString()
		const key = randomBytes(32)
		const iv = randomBytes(12)
		const cipher = createCipheriv("aes-256-gcm", key, iv)
		const ciphertext = Buffer.concat([cipher.update(JSON.stringify({ api_key: "from-bun" })), cipher.final()])
		const envelope = JSON.stringify({ version: 1, algorithm: "aes-256-gcm", iv: iv.toString("base64"), tag: cipher.getAuthTag().toString("base64"), ciphertext: ciphertext.toString("base64") })
		const config = { workspace_id: "fixture", api_base_url: fixture.url.href + "api", reports_base_url: fixture.url.href + "reports" }
		sqlite.run("INSERT INTO external_integrations(name, provider, status, config_json, credentials_encrypted_json, created_at, updated_at) VALUES ('Bun',1,1,?,?,?,?)", [JSON.stringify(config), envelope, now, now])
		sqlite.close()
		expect(Bun.spawnSync(["dist/pupler-import", source, path]).exitCode).toBe(0)
		await start(path, { PUPLER_ENCRYPTION_KEY: key.toString("base64") })
		owner = (await request("auth/setup", "POST", credentials)).cookie
		const users = await request("external-integrations/1/clockify-options")
		expect(users.status).toBe(200)
		expect(users.data.users.map((user: any) => user.id)).toEqual(["c1", "c2"])
		expect((await request("external-integrations/clockify", "POST", { ...integration, ...config })).status).toBe(200)
		expect((await request("external-integrations/2/clockify-options")).status).toBe(200)
		expect(received).toEqual(["from-bun", integration.api_key])
		await stop()
		await start(path, { PUPLER_ENCRYPTION_KEY: randomBytes(32).toString("base64") })
		expect((await request("external-integrations/2/clockify-options")).status).toBe(500)
		expect(received).toHaveLength(2)
	} finally { await fixture.stop(true) }
})

async function waitForJob(id: number) {
	for (let i = 0; i < 250; i++) {
		const { data: job } = await request("jobs/" + id)
		if (job.status === 3 || job.status === 4) return job
		await Bun.sleep(20)
	}
	throw new Error("Job did not complete")
}

test("Clockify jobs keep serving requests, paginate, filter, dry-run, publish progress, rerun and recover from failures", async () => {
	const entry = {
		id: "time-1", description: "Planning", timeInterval: { start: "2026-03-03T09:00:00+02:00", end: "2026-03-03T11:35:00+02:00" },
		project: { id: "p1", name: "Launch", clientId: "c1", clientName: "Studio" }, user: { id: "u1", name: "Alex", email: "alex@example.test" },
	}
	const pages: number[] = []
	let release: () => void = () => {}
	const pause = new Promise<void>(resolve => { release = resolve })
	let failure = false
	const fixture = Bun.serve({
		hostname: "127.0.0.1", port: 0,
		async fetch(req) {
			if (req.headers.get("X-Api-Key") !== integration.api_key) return new Response(null, { status: 401 })
			if (req.method !== "POST") return Response.json([])
			const body = await req.json() as any
			const page = body.detailedFilter.page
			pages.push(page)
			await pause
			if (failure) return new Response("sensitive provider output", { status: 500 })
			if (page === 2) return Response.json({ timeentries: [{ ...entry, id: "time-2" }] })
			return Response.json({ timeentries: [
				entry,
				{ ...entry, id: "still-running", timeInterval: { start: entry.timeInterval.start } },
				{ ...entry, id: "invalid", timeInterval: { start: entry.timeInterval.end, end: entry.timeInterval.start } },
				...Array.from({ length: 997 }, (_, i) => ({ id: "skip" + i, userId: "other", start: entry.timeInterval.start })),
			] })
		},
	})
	try {
		await setup({ PUPLER_ENCRYPTION_KEY: randomBytes(32).toString("base64"), PUPLER_DISABLE_JOB_WORKER: "false" })
		const { data } = await request("external-integrations/clockify", "POST", { ...integration, reports_base_url: fixture.url.href, api_base_url: fixture.url.href })
		const { data: schedule } = await request("import-schedules", "POST", {
			integration_id: data.id, name: "Manual", cadence: 1, user_ids: ["u1"], dry_run: true,
		})
		const path = "import-schedules/" + schedule.id
		const run = () => request(path + "/run", "POST", {})
		const event = await fetch(base + "/api/jobs/events", { headers: { Cookie: owner }, signal: AbortSignal.timeout(6000) })
		const reader = event.body!.getReader()
		const decode = new TextDecoder()
		expect(decode.decode((await reader.read()).value)).toContain("event: ready")
		const first = await run()
		expect(first.status).toBe(202)
		expect(first.data.status).toBe(1)
		expect(decode.decode((await reader.read()).value)).toContain("event: job")
		await reader.cancel()
		for (let i = 0; i < 100 && !pages.length; i++) await Bun.sleep(10)
		expect(pages).toEqual([1])
		expect((await request("jobs/" + first.data.id)).data.status).toBe(2)
		expect((await run()).status).toBe(409)
		release()
		const dry = await waitForJob(first.data.id)
		expect(dry).toMatchObject({ status: 3, total_rows: 1001, processed_rows: 1001 })
		expect(pages).toEqual([1, 2])
		expect(JSON.parse(dry.result_json)).toMatchObject({
			dry_run: true, created: { projects: 1, clients: 1, users: 1, time_entries: 2 },
			skipped: { invalid_entries: 1, filtered_entries: 997, running_entries: 1 },
		})
		expect((await request("projects")).data).toEqual([])
		expect((await request(path)).data.cursor_json).toBeNull()
		await request(path, "PATCH", { dry_run: false })
		const saved = await waitForJob((await run()).data.id)
		expect(saved.status).toBe(3)
		expect(JSON.parse(saved.result_json).created.time_entries).toBe(2)
		expect((await request("clients")).data[0].name).toBe("Studio")
		expect((await request("projects")).data[0].name).toBe("Launch")
		expect((await request("users")).data).toHaveLength(2)
		expect((await request("time-entries")).data).toHaveLength(2)
		expect(JSON.parse((await request(path)).data.cursor_json).last_successful_to).toBeTruthy()
		entry.description = "Revised"
		entry.project.name = "Launch 2"
		const rerun = await waitForJob((await run()).data.id)
		expect(JSON.parse(rerun.result_json).updated).toMatchObject({ projects: 1, time_entries: 2 })
		expect((await request("projects")).data).toHaveLength(1)
		expect((await request("time-entries")).data[0].description).toBe("Revised")
		const options = (await request("external-integrations/" + data.id + "/clockify-options")).data
		expect(options).toMatchObject({ users: [{ id: "u1" }], clients: [{ id: "c1" }], projects: [{ id: "p1", name: "Launch 2" }] })
		failure = true
		const failed = await waitForJob((await run()).data.id)
		expect(failed.status).toBe(4)
		expect(failed.error_message).toContain("HTTP 500")
		expect(JSON.stringify(failed)).not.toContain("sensitive provider output")
		failure = false
		expect((await waitForJob((await run()).data.id)).status).toBe(3)
		await request(path, "PATCH", { status: 2 })
		expect((await run()).status).toBe(400)
	} finally { release(); await fixture.stop(true) }
}, 20000)

test("opt-in recurring Clockify imports coalesce missed runs, split large ranges and honor a target client", async () => {
	const ranges: Array<{ dateRangeStart: string, dateRangeEnd: string }> = []
	const fixture = Bun.serve({
		hostname: "127.0.0.1", port: 0,
		async fetch(req) {
			ranges.push(await req.json() as any)
			return Response.json({ items: ranges.length === 1 ? [{
				timeEntryId: "entry", project_id: "p", project_name: "Project", clientName: "Ignored",
				start: "2026-03-01T10:00:00Z", end: "2026-03-01T11:00:00Z",
			}] : [] })
		},
	})
	try {
		await setup({ PUPLER_ENCRYPTION_KEY: randomBytes(32).toString("base64"), PUPLER_FLEX_JOBS: "1", PUPLER_DISABLE_JOB_WORKER: "false" })
		const { data } = await request("external-integrations/clockify", "POST", { ...integration, reports_base_url: fixture.url.href })
		const client = (await request("clients", "POST", { name: "Assigned" })).data
		const schedule = (await request("import-schedules", "POST", {
			integration_id: data.id, name: "Daily", cadence: 3, timezone: "Europe/Helsinki", next_run_at: "2026-01-03T08:30:00+02:00", lookback_days: 61, target_client_id: client.id,
		})).data
		const job = await waitForJob(1)
		expect(job.status).toBe(3)
		expect(ranges).toHaveLength(3)
		expect(ranges[1]!.dateRangeStart).toBe(ranges[0]!.dateRangeEnd)
		expect(Date.parse(ranges[0]!.dateRangeEnd) - Date.parse(ranges[0]!.dateRangeStart)).toBe(30 * 86400000)
		expect((await request("jobs")).data).toHaveLength(1)
		const next = (await request("import-schedules/" + schedule.id)).data.next_run_at
		expect(Date.parse(next)).toBeGreaterThan(Date.now())
		expect(new Intl.DateTimeFormat("fi-FI", { timeZone: "Europe/Helsinki", hour: "2-digit", minute: "2-digit", hourCycle: "h23" }).format(new Date(next)).replace(".", ":")).toBe("08:30")
		expect((await request("projects")).data[0].client_id).toBe(client.id)
		expect((await request("clients")).data).toHaveLength(1)
	} finally { await fixture.stop(true) }
})

test("every protected Bun route requires authentication before parsing a request in the native server", async () => {
	await setup()
	const paths = [...readFileSync("src/main.ts", "utf8").matchAll(/"(\/(?:api\/[^"\s]+|mcp|version))":/g)]
		.map(match => match[1]!)
		.filter(path => !/^\/api\/auth\/(?:login|logout|session|invites\/|passkey\/)/.test(path) && path !== "/api/*")
		.map(path => path.replace(/:\w+/g, "1"))
	expect(paths).toContain("/mcp")
	for (const path of paths) {
		for (const method of ["GET", "HEAD", "OPTIONS", "POST", "PUT", "PATCH", "DELETE"]) {
			for (const headers of [{}, { Cookie: owner, Authorization: "Bearer invalid" }] as Record<string, string>[]) {
				const body = ["POST", "PUT", "PATCH"].includes(method) ? "unparseable" : undefined
				const res = await fetch(base + path, { method, headers, body, redirect: "manual" })
				expect(res.status, method + " " + path).toBe(401)
				await res.body?.cancel()
			}
		}
	}
	const other = await member()
	expect((await request("update", "GET", undefined, other)).status).toBe(403)
	expect((await request("update", "POST", {})).status).toBe(409)
	expect((await request("update")).data).toMatchObject({ supported: false, available: false })
	expect((await fetch(base + "/version", { headers: { Cookie: owner } })).status).toBe(200)
}, 15000)

test("user removal cascades to memberships, sessions, API keys, OAuth grants and pending upload links", async () => {
	await setup()
	const other = await member()
	const key = (await request("auth/api-keys", "POST", { name: "test" }, other)).data.key
	await request("shopping-lists/1/members", "POST", { username: "other", role: "editor" })
	await request("todo-lists/1/members", "POST", { username: "other", role: 2 })
	const { access_token: token } = await connect(undefined, other)
	const pending = await prepareImage(token)
	const saved = await prepareImage(token)
	const png = readFileSync("src/web/favicon.png")
	expect((await fetch(saved.upload_url, { method: "PUT", body: png })).status).toBe(200)
	expect((await request("users/1", "DELETE")).status).toBe(400)
	expect((await request("users/2", "DELETE")).status).toBe(204)
	expect((await request("auth/session", "GET", undefined, other)).status).toBe(401)
	expect((await request("groups", "GET", undefined, "", { Authorization: "Bearer " + key })).status).toBe(401)
	expect((await fetch(pending.upload_url, { method: "PUT", body: png })).status).toBe(401)
	expect((await rpc(token, "tools/list")).response.status).toBe(401)
	expect((await request("shopping-lists/1")).data.members).toHaveLength(1)
	expect((await request("todo-lists/1")).data.members).toHaveLength(1)
})

test("Clockify lookup paginates without blocking, reports provider errors, and rechecks the signed-in user", async () => {
	let release: () => void = () => {}
	let received: () => void = () => {}
	let pending = Promise.resolve()
	let failure = false
	const fixture = Bun.serve({
		hostname: "127.0.0.1", port: 0,
		async fetch(req) {
			received()
			await pending
			if (failure) return new Response("private response", { status: 503 })
			if (new URL(req.url).searchParams.get("page") === "1") {
				return Response.json(Array.from({ length: 200 }, (_, i) => ({ id: "x" + i, name: "X " + i })))
			}
			return Response.json([{ id: "a1", name: "Alpha" }])
		},
	})
	try {
		await setup({ PUPLER_ENCRYPTION_KEY: randomBytes(32).toString("base64") })
		await request("external-integrations/clockify", "POST", { ...integration, api_base_url: fixture.url.href })
		const path = "external-integrations/1/clockify-options"
		const work = await request(path)
		expect(work.data.users).toHaveLength(201)
		expect(work.data.users[0].name).toBe("Alpha")
		failure = true
		const bad = await request(path)
		expect(bad.status).toBe(502)
		expect(bad.data.error).toContain("503")
		expect(bad.data.error).not.toContain("private")
		failure = false
		pending = new Promise<void>(resolve => { release = resolve })
		const waitForRequest = new Promise<void>(resolve => { received = resolve })
		const response = request(path)
		await waitForRequest
		expect((await fetch(base + "/health", { signal: AbortSignal.timeout(2000) })).status).toBe(200)
		expect((await request("auth/logout", "POST", {})).status).toBe(204)
		release()
		expect((await response).status).toBe(403)
	} finally {
		release()
		await fixture.stop(true)
	}
})

test("import embeds older zero-size pictures, shares bytes safely and rejects symlinks, missing files and schema drift", async () => {
	const target = temporary()
	const source = join(root, "legacy.sqlite")
	const folder = join(root, "files", "pictures")
	const file = join(folder, "a.png")
	const now = "2026-10-10T18:20:00+03:00"
	const bytes = readFileSync("src/web/favicon.png")
	const run = () => Bun.spawnSync(["dist/pupler-import", source, target])
	const failure = (reason: string) => {
		const result = run()
		expect(result.exitCode).toBe(1)
		expect(result.stderr.toString()).toContain(reason)
		expect(existsSync(target)).toBe(false)
		expect(readdirSync(root).some(name => name.includes(".import-"))).toBe(false)
	}
	migrateDatabase(source)
	const sqlite = new Database(source)
	sqlite.run("INSERT INTO files(path,content_type,filename,size_bytes,created_at) VALUES ('pictures/a.png','image/png','original.png',0,?)", [now])
	sqlite.run("INSERT INTO products(name,category,is_perishable,picture_file_id,created_at,updated_at) VALUES ('Bread','Food',0,1,?,?)", [now, now])
	sqlite.run("INSERT INTO receipts(store_name,currency,purchased_at,picture_file_id,created_at,updated_at) VALUES ('Market','EUR',?,1,?,?)", [now, now, now])
	sqlite.run("INSERT INTO recipes(name,is_active,created_at,updated_at) VALUES ('Toast',1,?,?)", [now, now])
	sqlite.run("INSERT INTO recipe_images(recipe_id,file_id,created_at) VALUES (1,1,?)", [now])
	sqlite.close()
	mkdirSync(folder, { recursive: true })
	failure("Missing or unsafe")
	symlinkSync(join(root, "legacy.sqlite"), file)
	failure("Missing or unsafe")
	rmSync(file)
	writeFileSync(file, bytes)
	const drift = new Database(source)
	drift.run("ALTER TABLE users ADD COLUMN future_field TEXT")
	drift.close()
	failure("users.future_field")
	const restore = new Database(source)
	restore.run("ALTER TABLE users DROP COLUMN future_field")
	restore.run("UPDATE files SET size_bytes = 12")
	restore.close()
	failure("unexpected file size")
	const fix = new Database(source)
	fix.run("UPDATE files SET size_bytes = 0")
	fix.close()
	const original = readFileSync(source)
	expect(run().exitCode).toBe(0)
	expect(statSync(target).mode & 0o777).toBe(0o600)
	expect(readFileSync(source)).toEqual(original)
	rmSync(file)
	await start(target)
	owner = (await request("auth/setup", "POST", credentials)).cookie
	const image = async (path: string) => {
		const response = await fetch(base + "/api/" + path, { headers: { Cookie: owner } })
		expect(response.status).toBe(200)
		expect(response.headers.get("content-type")).toBe("image/png")
		expect(Buffer.from(await response.arrayBuffer())).toEqual(bytes)
	}
	const product = (await request("products/1")).data
	expect(product.created_at).toBe("2026-10-10T15:20:00.000Z")
	expect(product.picture_file.size_bytes).toBe(bytes.length)
	await image("products/1/picture")
	expect((await request("products/1/picture", "DELETE")).status).toBe(204)
	await stop()
	await start(target)
	await image("receipts/1/picture")
	expect((await request("receipts/1", "DELETE")).status).toBe(204)
	await image("recipes/1/pictures/1")
	expect((await request("recipes/1/pictures/1", "DELETE")).status).toBe(204)
	expect((await request("recipes/1/pictures")).data).toEqual([])
})

test("a cold backup reopens independently, carries files and sessions and never repairs the source", async () => {
	const source = await setup()
	const target = join(root, "restore.flexdb")
	const backup = (from = source, to = target) => Bun.spawnSync(["dist/pupler-flex", "--backup", from, to], { timeout: 5000 })
	const body = new FormData()
	const bytes = Buffer.concat([readFileSync("src/web/favicon.png"), randomBytes(350000)])
	body.append("file", new File([bytes], "receipt.png", { type: "image/png" }))
	expect((await request("products", "POST", { is_perishable: false, name: "Cold backup", category: "Test" })).status).toBe(201)
	expect((await fetch(base + "/api/products/1/picture", { method: "POST", headers: { Cookie: owner }, body })).status).toBe(200)
	expect(backup().exitCode).toBe(1)
	expect(existsSync(target)).toBe(false)
	await stop()
	const original = readFileSync(source)
	expect(backup().exitCode).toBe(0)
	expect(statSync(target).mode & 0o777).toBe(0o600)
	const saved = readFileSync(target)
	expect(backup().exitCode).toBe(1)
	expect(backup(source, source).exitCode).toBe(1)
	expect(readFileSync(target).equals(saved)).toBe(true)
	expect(readFileSync(source).equals(original)).toBe(true)
	const broken = join(root, "damaged.flexdb")
	const copy = join(root, "unpublished.flexdb")
	for (const content of [Buffer.from("not a database"), original.subarray(0, original.length - 7)]) {
		writeFileSync(broken, content)
		expect(backup(broken, copy).exitCode).toBe(1)
		expect(existsSync(copy)).toBe(false)
		expect(readFileSync(broken).equals(content)).toBe(true)
	}
	expect(readdirSync(root).filter(file => file.includes(".backup-"))).toEqual([])
	await start(target)
	expect((await request("products/1")).data.name).toBe("Cold backup")
	const image = await fetch(base + "/api/products/1/picture", { headers: { Cookie: owner } })
	expect(Buffer.from(await image.arrayBuffer()).equals(bytes)).toBe(true)
	expect((await request("products", "POST", { is_perishable: false, name: "After", category: "Test" })).data.id).toBe(2)
	await stop()
	expect(readFileSync(source).equals(original)).toBe(true)
})

test("startup refuses SQLite, invalid FlexDB data, symlinks and a second writer without replacing files", async () => {
	const path = await setup()
	const open = (file: string) => Bun.spawnSync(["dist/pupler-flex", "26972", file], { timeout: 2000 })
	const original = readFileSync(path)
	expect(open(path).stderr.toString()).toContain("exclusive lock")
	expect(readFileSync(path)).toEqual(original)
	await stop()
	const sqlite = join(root, "test.sqlite")
	migrateDatabase(sqlite)
	const copy = readFileSync(sqlite)
	expect(open(sqlite).exitCode).toBe(1)
	expect(readFileSync(sqlite)).toEqual(copy)
	const alias = join(root, "link.flexdb")
	symlinkSync(path, alias)
	expect(open(alias).exitCode).toBe(1)
	expect(readFileSync(path)).toEqual(original)
	const invalid = join(root, "invalid.flexdb")
	writeFileSync(invalid, "Not a database")
	expect(open(invalid).exitCode).toBe(1)
	expect(readFileSync(invalid, "utf8")).toBe("Not a database")
})

test("catalog filtering folds Finnish names, respects nullable fields and validates empty results", async () => {
	await setup()
	expect((await request("products?is_perishable=maybe")).status).toBe(400)
	expect((await request("products?unsupported=test")).status).toBe(400)
	expect((await request("users?password_hash=null")).status).toBe(400)
	const name = "Öljy ja leipä"
	expect((await request("products", "POST", { is_perishable: false, name, category: "Food" })).status).toBe(201)
	expect((await request("products?name=" + encodeURIComponent(name.toUpperCase()))).data).toHaveLength(1)
	expect((await request("products?name_contains=LEIP%C3%84&barcode=null")).data).toHaveLength(1)
	expect((await request("products?name=Leip%C3%A4")).data).toEqual([])
	expect((await request("groups", "POST", { name: "Käyttö" })).status).toBe(201)
	expect((await request("groups", "POST", { name: "KÄYTTÖ" })).status).toBe(409)
})

test("the configured public origin binds HTTPS cookies, OAuth metadata, invitations and multiple passkey algorithms", async () => {
	const site = "https://pupler.example.test:8443"
	const path = await setup({ PUBLIC_ORIGIN: site + "/" })
	const login = await fetch(base + "/api/auth/login", { method: "POST", headers: { Origin: site, "Content-Type": "application/json" }, body: JSON.stringify(credentials) })
	expect(login.headers.get("set-cookie")).toContain("Secure")
	const discovery = await fetch(base + "/.well-known/oauth-authorization-server", { headers: { "X-Forwarded-Host": "other.invalid" } })
	expect(await discovery.json()).toMatchObject({ issuer: site, token_endpoint: site + "/oauth/token" })
	await member()
	expect((await request("users/2/invite", "POST", {})).data.url).toStartWith(site + "/invite/")
	const keys = [-7, -257, -8].map(alg => authenticator(alg, site))
	for (const key of keys) {
		const options = (await request("auth/passkeys/options", "POST", {})).data
		expect(options.rp.id).toBe("pupler.example.test")
		const result = await request("auth/passkeys", "POST", key.create(options.challenge))
		expect(result.status, JSON.stringify(result.data)).toBe(201)
	}
	await stop()
	await start(path, { PUBLIC_ORIGIN: site })
	for (const key of keys) {
		expect((await request("auth/passkey/verify", "POST", await key.assertion(1, false), "")).status).toBe(401)
		expect((await request("auth/passkey/verify", "POST", await key.assertion(1), "")).status).toBe(200)
	}
})

test("invalid public origins are rejected before creating a database", () => {
	const path = temporary()
	for (const value of ["", "http://nonlocal.test", "ftp://invalid", "*", "https://user:pass@site.test", "https://site.test/path", "https://site.test?value", "https://site.test#frag", "https://site.test:65536"]) {
		const probe = Bun.spawnSync(["dist/pupler-flex", "26972", path], { env: { ...process.env, PUBLIC_ORIGIN: value }, timeout: 1000 })
		expect(probe.exitCode).toBe(1)
		expect(probe.stderr.toString()).toContain("PUBLIC_ORIGIN")
		expect(existsSync(path)).toBe(false)
	}
})

test("import supports a passkey-only account and never transfers sessions, invitations or API keys", async () => {
	const path = temporary()
	const source = join(root, "legacy.sqlite")
	const site = "https://pupler.example.test"
	const key = authenticator(-7, site)
	migrateDatabase(source)
	const sqlite = new Database(source)
	const now = new Date().toISOString()
	const secret = randomBytes(32).toString("base64url")
	const digest = (value: string) => createHash("sha256").update(value).digest("hex")
	sqlite.run("INSERT INTO users (id,name,username,is_admin,created_at,updated_at) VALUES (9,'Passkey user','test',1,?,?)", [now, now])
	sqlite.run("INSERT INTO passkeys (user_id,credential_id,public_key,counter,transports,created_at) VALUES (9,?,?,1,'[]',?)", [key.id, key.key, now])
	sqlite.run("INSERT INTO user_sessions(user_id,token_hash,expires_at,created_at) VALUES (9,?, '2099-01-01T00:00:00Z',?)", [digest(secret), now])
	sqlite.run("INSERT INTO user_invites(user_id,token_hash,expires_at,created_at) VALUES (9,?, '2099-01-01T00:00:00Z',?)", [digest(secret), now])
	sqlite.run("INSERT INTO user_api_keys(user_id,name,key_hash,prefix,created_at) VALUES (9,'old',?,'pupler_',?)", [digest("pupler_" + secret), now])
	sqlite.close()
	expect(Bun.spawnSync(["dist/pupler-import", source, path]).exitCode).toBe(0)
	await start(path, { PUBLIC_ORIGIN: site })
	expect((await request("auth/session", "GET", undefined, "pupler_flex_session=" + secret)).status).toBe(401)
	expect((await request("auth/invites/" + secret)).status).toBe(404)
	expect((await request("auth/session", "GET", undefined, "", { Authorization: "Bearer pupler_" + secret })).status).toBe(401)
	expect((await request("auth/passkey/verify", "POST", await key.assertion(1), "")).status).toBe(401)
	expect((await request("auth/passkey/verify", "POST", await key.assertion(2), "")).data.user.id).toBe(9)
})

test("inventory counts follow nested moves, consumption, search and detachment", async () => {
	await setup()
	const container = (name: string, parent_container_id: number | null = null) =>
		request("inventory-containers", "POST", { name, parent_container_id })
	const item = (name: string, container_id: number | null) =>
		request("inventory-items", "POST", { name, container_id, quantity: 1, unit: "pcs" })
	const summary = async (filters = "") => (await request("inventory-containers?view=tree" + filters)).data
	expect(await summary()).toEqual({ mode: "active", item_count: 0, unassigned_count: 0, containers: [] })
	expect((await container("Kitchen")).status).toBe(201)
	expect((await container("Freezer", 1)).status).toBe(201)
	expect((await container("Drawer", 2)).status).toBe(201)
	expect((await item("Hernekeitto", 1)).status).toBe(201)
	expect((await item("Jääpala", 3)).status).toBe(201)
	expect((await item("Coffee", null)).status).toBe(201)
	expect(await summary()).toMatchObject({
		item_count: 3, unassigned_count: 1, containers: [
			{ id: 3, name: "Drawer", direct_count: 1, item_count: 1 },
			{ id: 2, name: "Freezer", direct_count: 0, item_count: 1 },
			{ id: 1, name: "Kitchen", direct_count: 1, item_count: 2 },
		],
	})
	expect((await summary("&q=J%C3%84%C3%84")).containers[2].item_count).toBe(1)
	expect((await request("inventory-containers/1", "PATCH", { parent_container_id: 3 })).status).toBe(400)
	expect((await request("inventory-containers/3", "PATCH", { parent_container_id: 1 })).status).toBe(200)
	expect((await request("inventory-items/3", "PATCH", { container_id: 3 })).status).toBe(200)
	expect((await request("inventory-items/2", "PATCH", { consumed_at: "2026-03-04T10:00:00Z" })).status).toBe(200)
	expect((await summary()).containers.map((row: any) => row.item_count)).toEqual([1, 0, 2])
	expect((await summary("&mode=consumed")).containers.map((row: any) => row.item_count)).toEqual([1, 0, 1])
	expect((await summary("&mode=all")).containers.map((row: any) => row.item_count)).toEqual([2, 0, 3])
	expect((await request("inventory-containers/3", "DELETE")).status).toBe(204)
	expect(await summary("&mode=all")).toMatchObject({ item_count: 3, unassigned_count: 2 })
	expect((await request("inventory-containers?view=tree&mode=unknown")).status).toBe(400)
	expect((await request("inventory-containers?view=tree&extra=1")).status).toBe(400)
})

test("creation requires explicit catalog flags, receipt currency and shopping fields", async () => {
	await setup()
	const recipe = { name: "Bread" }
	expect((await request("recipes", "POST", recipe)).status).toBe(400)
	expect((await request("recipes", "POST", { ...recipe, is_active: false })).data.id).toBe(1)
	for (const [path, body] of [
		["products", { name: "Flour", category: "Food" }],
		["receipts", { store_name: "Store", purchased_at: "2026-03-01T10:00:00Z" }],
		["recipe-ingredients", { recipe_id: 1, name: "Flour", quantity: 1, unit: "kg" }],
		["shopping-list-items", { name: "Bread", quantity: 1, unit: "pcs" }],
		["shopping-list-items", { name: "Bread", quantity: 1, done: false }],
		["shopping-list-items", { name: "Bread", unit: "pcs", done: false }],
	] as const) {
		expect((await request(path, "POST", body)).status).toBe(400)
		expect((await request(path)).data).toEqual([])
	}
})

test("inventory dates round-trip with their offset, sort and filter by instant", async () => {
	await setup()
	for (const expires_at of ["2026-12-10T22:00:00Z", "2026-12-11T00:30:00+03:00", "2026-12-10T21:15:00-03:00"]) {
		const item = await request("inventory-items", "POST", { name: "Cherries", quantity: 3, unit: "kg", expires_at })
		expect(item.data.expires_at).toBe(expires_at)
	}
	const ordered = await request("inventory-items?sort=expires_at")
	expect(ordered.data.map((item: { id: number }) => item.id)).toEqual([2, 1, 3])
	expect((await request("inventory-items?expires_at=2026-12-10T21:30:00Z")).data).toMatchObject([{ id: 2 }])
	expect((await request("inventory-items?expires_at=tomorrow")).status).toBe(400)
})
