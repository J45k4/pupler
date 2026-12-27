import { afterEach, expect, test } from "bun:test"
import type { Database } from "bun:sqlite"
import { Client } from "@modelcontextprotocol/sdk/client/index.js"
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js"
import { mcpTestHelpers } from "../../test/support/mcp"
import { TestServer } from "../../test/support/test-server"

const personal = "time:read time:write projects:read projects:write clients:read clients:write"
const adminScopes = "time:read_all time:write_all"
const start = "2026-03-16T08:00:00.000Z"
const end = "2026-03-16T09:00:00.000Z"
const after = "2026-03-16T10:00:00.000Z"
let server: TestServer
let sdk: Client
let token: string
const { approve, connect, pendingAuthorization, postForm, tool } = mcpTestHelpers(() => server)

// Run each scenario with its own compiled server. Imported edge cases are
// seeded before conversion. All checks after startup use public endpoints.
const scenario = (title: string, run: () => Promise<void>, seed?: (db: Database) => void) => test(title, async () => {
	server = await TestServer.start({ seed })
	token = (await connect(personal)).access_token
	sdk = new Client({ name: "Pupler time E2E", version: "1" })
	await sdk.connect(new StreamableHTTPClientTransport(new URL(`${server.baseUrl}/mcp`), { requestInit: { headers: { Authorization: `Bearer ${token}` } } }))
	await run()
}, 30000)
afterEach(async () => {
	await sdk?.close()
	await server?.close()
})

type Args = Record<string, unknown>
const call = async (name: string, args: Args = {}, bearer = token) => {
	const result = bearer === token
		? await sdk.callTool({ name, arguments: args })
		: (await tool(bearer, name, args)).body.result
	if (result?.isError || !result?.structuredContent) throw new Error(`${name} failed: ${JSON.stringify(result)}`)
	return result.structuredContent
}
const rejected = async (name: string, args: Args, bearer = token) => {
	const { response, body } = await tool(bearer, name, args)
	expect(response.status).toBe(200)
	expect(body.result?.isError, name).toBe(true)
	return body.result.content[0].text as string
}
const forbidden = async (bearer: string, name: string, args: Args, scope: string) => {
	const { response, body } = await tool(bearer, name, args)
	expect(response.status, name).toBe(403)
	expect(body).toEqual({ error: "insufficient_scope", scope })
	expect(response.headers.get("www-authenticate")).toContain(`scope="${scope}"`)
}
const rest = async (path: string, cookie = server.sessionCookie) => {
	const { body, response } = await server.call<any>(`/api/${path}`, { headers: { Cookie: cookie } })
	expect(response.status, path).toBe(200)
	return body
}
const account = async (username = "other", isAdmin = false) => {
	const user = { username, password: "example-password" }
	const created = await server.call<{ id: number }>("/api/users", { method: "POST", body: { ...user, name: username, is_admin: isAdmin } })
	expect(created.response.status).toBe(201)
	const login = await server.call("/api/auth/login", { method: "POST", body: user })
	expect(login.response.status).toBe(200)
	return { id: created.body.id, cookie: login.response.headers.get("set-cookie")!.split(";")[0]! }
}
const project = async (name = "Pupler") => (await call("create_project", { name })).id as number
const manual = (project_id: number, input: Args = {}, bearer = token) =>
	call("create_time_entry", { project_id, started_at: start, ended_at: end, ...input }, bearer)

const operations = {
	"time:read": ["get_running_timer", "list_time_entries", "get_time_entry", "list_time_quick_actions", "suggest_time_descriptions", "get_time_report", "get_daily_time_report", "find_time_gaps", "find_time_overlaps", "compare_time_periods"],
	"time:write": ["start_timer", "stop_timer", "switch_timer", "restart_timer", "create_time_entry", "update_time_entry", "delete_time_entry", "star_time_quick_action", "unstar_time_quick_action", "split_time_entry", "merge_time_entries", "bulk_update_time_entries"],
	"projects:read": ["list_projects", "get_project", "preview_project_merge"],
	"projects:write": ["create_project", "update_project", "archive_project", "restore_project", "merge_projects", "delete_project"],
	"clients:read": ["list_clients", "get_client"],
	"clients:write": ["create_client", "update_client", "archive_client", "restore_client", "delete_client", "merge_clients"],
}
scenario("SDK discovers all 39 tools, read and destructive hints, required scopes and administrator alternatives", async () => {
	const { tools } = await sdk.listTools()
	const unrelated = (await connect("products:read")).access_token
	const names = new Set(Object.values(operations).flat())
	expect(names.size).toBe(39)
	const combined: Record<string, string> = { merge_projects: "time:write", preview_project_merge: "time:read", merge_clients: "projects:write" }
	for (const [scope, group] of Object.entries(operations)) {
		for (const name of group) {
			const item = tools.find(t => t.name === name)
			expect(item, name).toBeDefined()
			expect(item!.annotations).toMatchObject({
				readOnlyHint: scope.endsWith(":read"),
				destructiveHint: /^(delete_|merge_|split_|bulk_)/.test(name),
				openWorldHint: false,
			})
			const required = combined[name] ? [scope, combined[name]!] : [scope]
			const schemes = [{ type: "oauth2", scopes: required }]
			if (required.some(s => s.startsWith("time:"))) schemes.push({ type: "oauth2", scopes: required.map(s => s.startsWith("time:") ? s + "_all" : s) })
			expect(item!._meta?.securitySchemes).toEqual(schemes)
			expect(item!.inputSchema.additionalProperties, name).toBe(false)
			await forbidden(unrelated, name, {}, scope)
		}
	}
	const metadata = await (await fetch(`${server.baseUrl}/.well-known/oauth-protected-resource/mcp`)).json() as { scopes_supported: string[] }
	for (const scope of [...Object.keys(operations), ...adminScopes.split(" ")]) expect(metadata.scopes_supported).toContain(scope)
})

scenario("timers start, stop, switch and restart without silent replacement or partial writes", async () => {
	const project_id = await project()
	expect((await call("get_running_timer")).running).toBeNull()
	const running = await call("start_timer", { started_at: "2026-03-16T10:00:00+02:00", description: "  Planning  " })
	expect(running).toMatchObject({ running: true, description: "Planning", started_at: start, project_id: null, user_id: 1 })
	expect((await call("get_running_timer")).running.id).toBe(running.id)
	await rejected("start_timer", { project_id })
	await rejected("stop_timer", { entry_id: running.id, ended_at: end })
	await rejected("stop_timer", { entry_id: running.id + 1, ended_at: end, project_id })
	await rejected("stop_timer", { entry_id: running.id, ended_at: start, project_id })
	await rejected("switch_timer", { previous_project_id: project_id, project_id: 9999, started_at: end })
	expect((await rest("time-entries?running=true"))[0]).toMatchObject({ id: running.id, project_id: null, ended_at: null })
	const switched = await call("switch_timer", { entry_id: running.id, previous_project_id: project_id, project_id, description: "Coding", started_at: end })
	expect(switched.stopped).toMatchObject({ id: running.id, ended_at: end, project_id, duration_seconds: 3600 })
	expect(switched.running).toMatchObject({ project_id, started_at: end, running: true })
	await rejected("stop_timer", { entry_id: running.id, ended_at: after })
	const stopped = await call("stop_timer", { entry_id: switched.running.id, ended_at: after })
	expect(stopped).toMatchObject({ running: false, project_id, duration_seconds: 3600 })
	const restarted = await call("restart_timer", { entry_id: stopped.id, started_at: after })
	expect(restarted.id).not.toBe(stopped.id)
	expect(restarted).toMatchObject({ description: "Coding", project_id, running: true })
	expect((await call("list_time_entries", { running: true })).entries.map((e: any) => e.id)).toEqual([restarted.id])
	expect((await rest(`time-entries/${stopped.id}`)).ended_at).toBe(after)
	await call("delete_time_entry", { entry_id: restarted.id })
	expect((await rest("time-entries?running=true"))).toHaveLength(0)
	await rejected("stop_timer", {})
	await rejected("switch_timer", { project_id })
})

scenario("client and project lifecycle, filters, usage, safe deletion, and both catalog merges agree with REST", async () => {
	const first = await call("create_client", { name: "  Bakery ", color: "#cc6677" })
	const second = await call("create_client", { name: "Bakery North" })
	const client_id = first.id
	expect(first).toMatchObject({ name: "Bakery", color: "#cc6677", archived_at: null })
	const page = await call("list_clients", { query: "Bakery", limit: 1 })
	expect(page.clients.map((c: any) => c.id)).toEqual([second.id])
	expect((await call("list_clients", { before_id: page.next_before_id })).clients[0].id).toBe(client_id)
	expect((await call("update_client", { client_id, changes: { name: "North", color: "#115599" } })).name).toBe("North")
	await call("archive_client", { client_id })
	expect((await call("list_clients")).clients).toHaveLength(1)
	expect((await call("list_clients", { status: "archived" })).clients[0].id).toBe(client_id)
	expect((await call("restore_client", { client_id })).archived_at).toBeNull()

	const source = await call("create_project", { name: "Web", client_id })
	const target = await call("create_project", { name: "Web App", client_id })
	const detached = await project("Personal")
	const project_id = source.id
	expect(source.client).toMatchObject({ id: client_id, name: "North" })
	const web = await call("list_projects", { client_id, query: "Web", limit: 1 })
	expect(web.projects[0].id).toBe(target.id)
	expect((await call("list_projects", { client_id, before_id: web.next_before_id })).projects[0].id).toBe(project_id)
	expect((await call("list_projects", { client_id: null })).projects[0].id).toBe(detached)
	const projects = await call("get_client", { client_id, limit: 1 })
	expect(projects.projects[0].id).toBe(target.id)
	expect((await call("get_client", { client_id, before_id: projects.next_before_id })).projects[0].id).toBe(project_id)
	await rejected("delete_client", { client_id })
	const changed = await call("update_project", { project_id, changes: { name: "Mobile", client_id: null, color: "#abcdef" } })
	expect(changed).toMatchObject({ client_id: null, client: null, color: "#abcdef", name: "Mobile" })
	await call("update_project", { project_id, changes: { client_id } })
	await call("archive_project", { project_id })
	await rejected("start_timer", { project_id })
	expect((await call("list_projects", { status: "archived" })).projects[0].id).toBe(project_id)
	expect((await call("restore_project", { project_id })).archived_at).toBeNull()
	await call("delete_project", { project_id: detached })
	expect((await server.call(`/api/projects/${detached}`)).response.status).toBe(404)

	const entry = await manual(project_id)
	expect((await call("get_project", { project_id })).usage).toMatchObject({ entry_count: 1, total_seconds: 3600 })
	await rejected("delete_project", { project_id })
	const keys = { source_id: first.id, target_id: second.id }
	const moved = await call("merge_clients", keys)
	expect(moved).toMatchObject({ moved_project_count: 2, source_archived: true, source_deleted: false })
	expect((await rest(`clients/${client_id}`)).archived_at).toBeString()
	expect((await rest(`projects/${project_id}`)).client_id).toBe(second.id)
	await call("delete_client", { client_id })
	const ids = { source_id: source.id, target_id: target.id }
	const preview = await call("preview_project_merge", ids)
	expect(preview).toMatchObject({ time_entry_count: 1, running_count: 0, includes_all_users: false })
	expect((await rest(`time-entries/${entry.id}`)).project_id).toBe(source.id)
	await call("star_time_quick_action", { project_id, description: "Keep me" })
	await rejected("merge_projects", { ...ids, delete_source: true })
	expect((await rest(`time-entries/${entry.id}`)).project_id).toBe(source.id)
	expect((await rest(`projects/${project_id}`)).archived_at).toBeNull()
	await call("unstar_time_quick_action", { project_id, description: "Keep me" })
	expect(await call("merge_projects", ids)).toMatchObject({ moved_time_entry_count: 1, source_archived: true })
	expect((await rest(`time-entries/${entry.id}`)).project_id).toBe(target.id)
	expect((await rest(`projects/${project_id}`)).archived_at).toBeString()
	expect((await call("get_project", { project_id: target.id })).usage.entry_count).toBe(1)
})

scenario("manual entries, UTC offsets, description and client filters, pagination, optimistic editing and durations", async () => {
	const client = await call("create_client", { name: "Agency" })
	const { id: project_id } = await call("create_project", { name: "Logo", client_id: client.id })
	const other = await project("Other")
	const first = await call("create_time_entry", { project_id, started_at: "2026-03-16T10:00:00+02:00", duration_seconds: 75, description: "  Sketch  " })
	expect(first).toMatchObject({ project_id, description: "Sketch", started_at: start, duration_seconds: 75, ended_at: "2026-03-16T08:01:15.000Z" })
	expect((await call("get_time_entry", { entry_id: first.id })).project.client.name).toBe("Agency")
	const second = await manual(project_id, { started_at: end, ended_at: after, description: "Sketch more" })
	await manual(other)
	const found = await call("list_time_entries", { client_id: client.id, query: "SKETCH", running: false, limit: 1 })
	expect(found.entries[0].id).toBe(second.id)
	const next = await call("list_time_entries", { project_id, limit: 1, before_id: found.next_before_id })
	expect(next.entries[0].id).toBe(first.id)
	expect(next.next_before_id).toBeNull()
	const window = await call("list_time_entries", { project_id, from: "2026-03-16T10:01:00+02:00", to: end })
	expect(window.entries.map((entry: any) => entry.id)).toEqual([first.id])
	expect((await call("list_time_entries", { client_id: null })).entries).toHaveLength(1)
	const edited = await call("update_time_entry", {
		entry_id: first.id, expected_updated_at: first.updated_at,
		changes: { project_id: other, started_at: "2026-03-16T06:00:00Z", description: null, duration_seconds: 1800 },
	})
	expect(edited).toMatchObject({ project_id: other, duration_seconds: 1800, description: null, ended_at: "2026-03-16T06:30:00.000Z" })
	await rejected("update_time_entry", { entry_id: first.id, expected_updated_at: first.updated_at, changes: { description: "stale" } })
	await rejected("delete_time_entry", { entry_id: first.id, expected_updated_at: first.updated_at })
	expect((await rest(`time-entries/${first.id}`)).description).toBeNull()
	await call("delete_time_entry", { entry_id: first.id, expected_updated_at: edited.updated_at })
	await rejected("get_time_entry", { entry_id: first.id })
})

scenario("quick actions and suggestions use the same ranking and storage as the Timer page", async () => {
	const project_id = await project()
	await manual(project_id, { description: "Daily check" })
	await manual(project_id, { description: "Daily report", started_at: end, ended_at: after })
	const pin = { project_id, description: "  Favourite  " }
	await call("star_time_quick_action", pin)
	await call("star_time_quick_action", pin)
	await call("star_time_quick_action", { project_id: null, description: "Unassigned" })
	const { quick_actions } = await call("list_time_quick_actions")
	expect(quick_actions).toHaveLength(4)
	expect(quick_actions).toEqual((await rest("time-entries?view=timer&user_id=1")).quick_actions)
	expect(quick_actions[1]).toMatchObject({ project_id, description: "Favourite", starred: true })
	const page = await call("list_time_quick_actions", { limit: 1 })
	expect((await call("list_time_quick_actions", { limit: 1, offset: page.next_offset })).quick_actions).toEqual([quick_actions[1]])
	const results = await call("suggest_time_descriptions", { project_id, query: "DAILY" })
	expect(results.descriptions).toEqual((await rest(`time-entries?view=descriptions&user_id=1&project_id=${project_id}&q=daily`)))
	expect(results.descriptions[0].text).toBe("Daily report")
	await call("unstar_time_quick_action", pin)
	expect((await call("list_time_quick_actions")).quick_actions).toHaveLength(3)
	const guest = await account()
	const guestToken = (await connect("time:read", guest.cookie)).access_token
	expect((await call("list_time_quick_actions", {}, guestToken)).quick_actions).toHaveLength(0)
	expect((await call("suggest_time_descriptions", { project_id }, guestToken)).descriptions).toHaveLength(0)
})

scenario("split, merge and both bulk edit forms preserve intervals and roll back invalid batches", async () => {
	const source = await project()
	const target = await project("Refactor")
	const input = await manual(source, { description: "Testing" })
	const entry_id = input.id
	for (const split_at of [start, end, after]) await rejected("split_time_entry", { entry_id, split_at })
	const midpoint = "2026-03-16T08:30:00.000Z"
	const { entries: [left, right] } = await call("split_time_entry", { entry_id, split_at: midpoint })
	expect(left).toMatchObject({ id: entry_id, ended_at: midpoint, duration_seconds: 1800 })
	expect(right).toMatchObject({ started_at: midpoint, ended_at: end, project_id: source, description: "Testing", duration_seconds: 1800 })
	const entry_ids = [left.id, right.id]
	await rejected("bulk_update_time_entries", { updates: [
		{ entry_id, changes: { project_id: target } },
		{ entry_id: right.id, changes: { project_id: 99999 } },
	] })
	expect((await rest(`time-entries/${entry_id}`)).project_id).toBe(source)
	await rejected("bulk_update_time_entries", { entry_ids: [entry_id, 99999], changes: { description: "Partial" } })
	await rejected("bulk_update_time_entries", { entry_ids: [entry_id, entry_id], changes: { description: "Duplicate" } })
	await rejected("bulk_update_time_entries", { updates: [
		{ entry_id, changes: { description: "Partial" } },
		{ entry_id: right.id, expected_updated_at: start, changes: { description: "Stale" } },
	] })
	expect((await rest(`time-entries/${entry_id}`)).description).toBe("Testing")
	const moved = await call("bulk_update_time_entries", { entry_ids, changes: { project_id: target } })
	expect(moved.updated_count).toBe(2)
	expect(moved.entries.map((e: any) => e.project_id)).toEqual([target, target])
	const updates = [
		{ entry_id, changes: { description: "Part 1" } },
		{ entry_id: right.id, changes: { description: "Part 2" } },
	]
	await call("bulk_update_time_entries", { updates })
	await rejected("merge_time_entries", { entry_ids })
	await rejected("merge_time_entries", { entry_ids: [entry_id, entry_id] })
	const combined = await call("merge_time_entries", { entry_ids: entry_ids.toReversed(), description: "Both parts" })
	expect(combined).toMatchObject({ id: entry_id, project_id: target, duration_seconds: 3600, description: "Both parts", removed_entry_ids: [right.id] })
	expect((await server.call(`/api/time-entries/${right.id}`)).response.status).toBe(404)
	const other = await manual(source)
	const later = await manual(target, { started_at: after, ended_at: "2026-03-16T11:00:00Z" })
	const running = await call("start_timer", { project_id: target, started_at: end })
	for (const row of [other, later, running]) await rejected("merge_time_entries", { entry_ids: [entry_id, row.id], description: "No" })
	await rejected("split_time_entry", { entry_id: running.id, split_at: after })
	const overlap = await manual(target, { started_at: midpoint, ended_at: after })
	expect((await call("merge_time_entries", { entry_ids: [entry_id, overlap.id], description: "Combined" })).duration_seconds).toBe(7200)
})

scenario("splitting a finished entry preserves milliseconds in both pieces, summaries and clipped reports", async () => {
	const project_id = await project()
	const split_at = "2026-03-16T08:00:04.096Z"
	const ended_at = "2026-03-16T08:00:08.064Z"
	const entry = await manual(project_id, { ended_at })
	const window = { from: start, to: end }
	const before = await call("get_time_report", window)
	const { entries: [left, right] } = await call("split_time_entry", { entry_id: entry.id, split_at })
	const report = await call("get_time_report", window)
	expect(report.total_seconds).toBe(before.total_seconds)
	expect(left.duration_seconds).toBe(4.096)
	expect(right.duration_seconds).toBe(3.968)
	expect(left.duration_seconds + right.duration_seconds).toBe(entry.duration_seconds)
	expect(report.total_seconds).toBe(8.064)
	expect(report.project_totals[0].total_seconds).toBe(8.064)
	expect(report.client_totals[0].total_seconds).toBe(8.064)
	expect((await call("get_project", { project_id })).usage.total_seconds).toBe(8.064)
	expect((await rest(`time-report?${new URLSearchParams(window)}`)).total_seconds).toBe(8.064)
	const clip = { from: "2026-03-16T08:00:04.095Z", to: "2026-03-16T08:00:04.097Z" }
	expect((await call("get_time_report", clip)).total_seconds).toBe(0.002)
	expect((await call("compare_time_periods", { current: window, previous: clip })).difference_seconds).toBe(8.062)
	const merged = await call("merge_time_entries", { entry_ids: [left.id, right.id] })
	expect(merged.duration_seconds).toBe(entry.duration_seconds)
})

scenario("reports clip cross-midnight work, compare periods, paginate days and match REST totals across both Helsinki clock changes", async () => {
	const timezone = "Europe/Helsinki"
	const client = await call("create_client", { name: "Northern" })
	const { id: project_id } = await call("create_project", { name: "Shifts", client_id: client.id })
	const other = await project("Personal")
	const cases = [
		{ date: "2026-03-29", next: "2026-03-30", from: "2026-03-28T22:00:00.000Z", to: "2026-03-29T21:00:00.000Z", hours: 23 },
		{ date: "2026-10-25", next: "2026-10-26", from: "2026-10-24T21:00:00.000Z", to: "2026-10-25T22:00:00.000Z", hours: 25 },
	]
	for (const day of cases) {
		const early = new Date(Date.parse(day.from) - 30 * 60_000).toISOString()
		const late = new Date(Date.parse(day.to) + 60 * 60_000).toISOString()
		const shift = await manual(project_id, { started_at: early, ended_at: late })
		const query = { from: day.date, to: day.next, timezone }
		const matching = await call("list_time_entries", query)
		expect(matching.entries).toMatchObject([{ id: shift.id, started_at: early, ended_at: late }])
		const summary = await call("get_time_report", query)
		const expected = day.hours * 3600
		expect(summary.period).toMatchObject({ from: day.from, to: day.to, timezone })
		expect(summary).toMatchObject({ total_seconds: expected, entry_count: 1, full_days: 1, average_seconds_per_day: expected })
		expect(summary.project_totals[0]).toMatchObject({ project_id, project_name: "Shifts", total_seconds: expected, percentage: 100 })
		expect(summary.client_totals[0]).toMatchObject({ client_id: client.id, client_name: "Northern", project_count: 1, total_seconds: expected })
		const restReport = await rest(`time-report?${new URLSearchParams({ from: day.from, to: day.to, user_id: "1" })}`)
		expect(summary.total_seconds).toBe(restReport.total_seconds)
		const daily = await call("get_daily_time_report", { from: early, to: late, timezone, limit: 2 })
		expect(daily.days.map((d: any) => d.total_seconds)).toEqual([1800, expected])
		expect(daily.days[1]).toMatchObject({ date: day.date, from: day.from, to: day.to })
		expect(daily.next_cursor).toBe(day.next)
		const next = await call("get_daily_time_report", { from: early, to: late, timezone, limit: 2, cursor: daily.next_cursor })
		expect(next.days.map((d: any) => d.total_seconds)).toEqual([3600])
		expect(next.next_cursor).toBeNull()
		const partial = await call("get_time_report", { from: early, to: late, timezone })
		expect(partial).toMatchObject({ total_seconds: expected + 5400, full_days: 1, average_seconds_per_day: expected })
	}
	const previous = { from: cases[0]!.date, to: cases[0]!.next }
	const current = { from: cases[1]!.date, to: cases[1]!.next }
	const comparison = await call("compare_time_periods", { current, previous, timezone, project_id })
	expect(comparison).toMatchObject({ current: { total_seconds: 90000 }, previous: { total_seconds: 82800 }, difference_seconds: 7200, change_percent: 8.7 })
	const empty = await call("compare_time_periods", { current, previous, timezone, project_id: other })
	expect(empty).toMatchObject({ difference_seconds: 0, change_percent: null })
	expect(await call("get_daily_time_report", { range: "all", project_id: other, timezone })).toMatchObject({ days: [], next_cursor: null })
	await manual(other)
	expect((await call("get_time_report", { range: "all", client_id: client.id })).total_seconds).toBe(183600)
	expect((await call("get_time_report", { range: "all", client_id: null })).total_seconds).toBe(3600)
	const days = await call("get_daily_time_report", { timezone, from: "2026-03-15", to: "2026-03-18" })
	expect(days.days.map((day: any) => day.total_seconds)).toEqual([0, 3600, 0])
})

scenario("interval analysis handles nested work, touching edges, paging, thresholds and running time", async () => {
	const project_id = await project()
	const from = "2026-03-16T07:00:00Z"
	const to = "2026-03-16T12:00:00Z"
	const outer = await manual(project_id, { ended_at: after })
	const inner = await manual(project_id, { started_at: "2026-03-16T08:30:00Z" })
	const inside = await manual(project_id, { started_at: "2026-03-16T08:45:00Z", ended_at: "2026-03-16T09:30:00Z" })
	await manual(project_id, { started_at: after, ended_at: "2026-03-16T10:30:00Z" })
	const result = await call("find_time_gaps", { from, to })
	expect(result.gaps.map((gap: any) => gap.duration_seconds)).toEqual([3600, 5400])
	expect((await call("find_time_gaps", { from, to, min_seconds: 3601 })).gaps).toHaveLength(1)
	const pairs = await call("find_time_overlaps", { from, to, limit: 2 })
	expect(pairs.overlaps.map((pair: any) => pair.entry_ids)).toEqual([[outer.id, inner.id], [outer.id, inside.id]])
	const next = await call("find_time_overlaps", { from, to, limit: 2, offset: pairs.next_offset })
	expect(next.overlaps).toHaveLength(1)
	expect(next.overlaps[0]).toMatchObject({ entry_ids: [inner.id, inside.id], duration_seconds: 900 })
	expect(next.next_offset).toBeNull()
	expect((await call("find_time_overlaps", { from, to, min_seconds: 1801 })).overlaps).toHaveLength(1)
	const running = await call("start_timer", { started_at: "2026-03-16T11:00:00Z" })
	const withTimer = await call("get_time_report", { from, to })
	const finished = (120 + 30 + 45 + 30) * 60
	expect(withTimer.total_seconds).toBe(finished + 3600)
	expect(withTimer.total_seconds).toBe((await rest(`time-report?${new URLSearchParams({ from, to, user_id: "1" })}`)).total_seconds)
	expect(withTimer.project_totals[0]).toMatchObject({ project_id, total_seconds: finished, percentage: 78.95 })
	expect(withTimer.client_totals.find((c: any) => c.no_project).total_seconds).toBe(3600)
	expect((await call("find_time_gaps", { from, to })).gaps.map((g: any) => g.duration_seconds)).toEqual([3600, 1800])
	await call("stop_timer", { project_id, entry_id: running.id, ended_at: to })
})

scenario("time stays personal for admins by default and project merges require permission for every affected owner", async () => {
	const source = await project()
	const target = await project("Destination")
	const guest = await account()
	const guestToken = (await connect(personal, guest.cookie)).access_token
	const team = (await connect(adminScopes + " projects:read projects:write")).access_token
	const a = await manual(source, { description: "Personal" })
	const b = await manual(source, { description: "Private guest" }, guestToken)
	const c = await manual(source, { user_id: null, description: "Unassigned" }, team)
	const scope = { source_id: source, target_id: target }
	expect((await call("list_time_entries")).entries.map((e: any) => e.id)).toEqual([a.id])
	expect((await call("get_time_report", { range: "all" })).total_seconds).toBe(3600)
	expect((await call("get_project", { project_id: source })).usage.entry_count).toBe(1)
	expect((await call("list_time_entries", {}, guestToken)).entries.map((e: any) => e.id)).toEqual([b.id])
	const unauthorized = await rejected("get_time_entry", { entry_id: b.id })
	expect(unauthorized).toBe(await rejected("get_time_entry", { entry_id: 9999 }))
	await rejected("delete_time_entry", { entry_id: a.id }, guestToken)
	await rejected("restart_timer", { entry_id: b.id })
	await rejected("split_time_entry", { entry_id: b.id, split_at: "2026-03-16T08:30:00Z" })
	await rejected("merge_time_entries", { entry_ids: [a.id, b.id], description: "No" })
	await rejected("bulk_update_time_entries", { entry_ids: [a.id, b.id], changes: { description: "No" } })
	expect((await rest(`time-entries/${a.id}`)).description).toBe("Personal")
	await forbidden(token, "list_time_entries", { all_users: true }, "time:read_all")
	await forbidden(guestToken, "get_time_report", { user_id: null }, "time:read_all")
	await forbidden(token, "get_time_entry", { user_id: guest.id, entry_id: b.id }, "time:read_all")
	await forbidden(token, "start_timer", { user_id: guest.id }, "time:write_all")
	await forbidden(token, "delete_time_entry", { user_id: null, entry_id: c.id }, "time:write_all")
	expect((await call("preview_project_merge", scope)).time_entry_count).toBe(1)
	expect(await rejected("merge_projects", scope)).toContain("time:write_all")
	expect((await rest(`time-entries/${b.id}`)).project_id).toBe(source)
	expect((await call("list_time_entries", {}, team)).entries).toHaveLength(1)
	expect((await call("list_time_entries", { all_users: true }, team)).entries).toHaveLength(3)
	expect((await call("get_time_entry", { user_id: guest.id, entry_id: b.id }, team)).description).toBe("Private guest")
	expect((await call("get_time_report", { all_users: true, range: "all" }, team)).total_seconds).toBe(10800)
	await rejected("get_time_report", { user_id: guest.id, all_users: true }, team)
	await call("update_time_entry", { user_id: guest.id, entry_id: b.id, changes: { description: "Correction" } }, team)
	expect((await rest(`time-entries/${b.id}`, guest.cookie)).description).toBe("Correction")
	const running = await call("start_timer", { user_id: guest.id, project_id: source, started_at: end }, team)
	expect((await call("get_running_timer")).running).toBeNull()
	expect((await call("get_running_timer", {}, guestToken)).running.id).toBe(running.id)
	expect(await call("preview_project_merge", scope, team)).toMatchObject({ includes_all_users: true, running_count: 1, time_entry_count: 4 })
	expect(await call("merge_projects", { ...scope, delete_source: true }, team)).toMatchObject({ moved_time_entry_count: 4, source_deleted: true })
	expect((await server.call(`/api/projects/${source}`)).response.status).toBe(404)
	expect((await call("get_running_timer", {}, guestToken)).running.project_id).toBe(target)
	await call("stop_timer", { user_id: guest.id, entry_id: running.id, ended_at: after }, team)
	expect((await rest("time-entries?running=true", guest.cookie))).toHaveLength(0)
})

scenario("write-only replies hide private fields and extra catalog permissions are independent", async () => {
	const client = await call("create_client", { name: "Sensitive Client" })
	const { id: project_id } = await call("create_project", { name: "Sensitive Project", client_id: client.id })
	const { id: entry_id } = await manual(project_id, { description: "Private work" })
	const write = (await connect("projects:write clients:write time:write")).access_token
	const projectOnly = (await connect("projects:read projects:write")).access_token
	const clientOnly = (await connect("clients:read clients:write")).access_token
	const timeOnly = (await connect("time:read")).access_token
	await forbidden(write, "get_time_entry", { entry_id }, "time:read")
	await forbidden(timeOnly, "update_time_entry", { entry_id, changes: { description: "No" } }, "time:write")
	await forbidden(projectOnly, "preview_project_merge", {}, "time:read")
	await forbidden(projectOnly, "merge_projects", {}, "time:write")
	await forbidden(clientOnly, "merge_clients", {}, "projects:write")
	expect(await call("update_client", { client_id: client.id, changes: { color: "#123456" } }, write)).toEqual({ id: client.id, success: true })
	expect(await call("update_project", { project_id, changes: { color: "#123456" } }, write)).toEqual({ id: project_id, success: true })
	expect(await call("update_time_entry", { entry_id, changes: { duration_seconds: 900 } }, write)).toEqual({ id: entry_id, success: true })
	expect(await call("bulk_update_time_entries", { entry_ids: [entry_id], changes: { duration_seconds: 1200 } }, write)).toEqual({ updated_count: 1 })
	const restart = await call("restart_timer", { entry_id, started_at: end }, write)
	expect(restart).toEqual({ id: expect.any(Number), success: true })
	const switched = await call("switch_timer", { entry_id: restart.id, project_id, started_at: after }, write)
	expect(switched).toEqual({ id: expect.any(Number), success: true })
	expect(await call("stop_timer", { entry_id: switched.id, ended_at: "2026-03-16T11:00:00Z" }, write)).toEqual({ id: switched.id, success: true })
	const split = await call("split_time_entry", { entry_id, split_at: "2026-03-16T08:10:00Z" }, write)
	expect(split.entries).toEqual([{ id: entry_id, success: true }, { id: expect.any(Number), success: true }])
	expect(await call("get_client", { client_id: client.id }, clientOnly)).not.toHaveProperty("projects")
	const found = await call("get_project", { project_id }, projectOnly)
	expect(found).not.toHaveProperty("client")
	expect(found).not.toHaveProperty("usage")
	expect(await call("get_time_entry", { entry_id }, timeOnly)).not.toHaveProperty("project")
	const report = await call("get_time_report", { range: "all" }, timeOnly)
	expect(report.project_totals[0]).not.toHaveProperty("project_name")
	expect(report.client_totals[0]).not.toHaveProperty("client_name")
})

scenario("consent, connection edits and demotion enforce team permissions on the same tokens", async () => {
	const guest = await account()
	const pending = await pendingAuthorization("time:read " + adminScopes, guest.cookie)
	expect((await approve(pending)).status).toBe(400)
	const guestAuth = await connect("time:read", guest.cookie)
	const guestGrant = (await rest("auth/connections", guest.cookie))[0]
	const patch = (id: string, scope: string, cookie: string) => server.call(`/api/auth/connections/${id}`, { method: "PATCH", headers: { Cookie: cookie }, body: { scope } })
	expect((await patch(guestGrant.id, adminScopes, guest.cookie)).response.status).toBe(400)
	await forbidden(guestAuth.access_token, "get_running_timer", { user_id: 1 }, "time:read_all")
	const grant = (await rest("auth/connections"))[0]
	expect((await patch(grant.id, "time:read", server.sessionCookie)).response.status).toBe(200)
	await forbidden(token, "start_timer", {}, "time:write")
	await forbidden(token, "list_clients", {}, "clients:read")
	expect((await patch(grant.id, adminScopes, server.sessionCookie)).response.status).toBe(200)
	expect((await call("get_running_timer", { user_id: guest.id })).running).toBeNull()
	expect((await patch(grant.id, personal, server.sessionCookie)).response.status).toBe(200)
	await forbidden(token, "get_running_timer", { user_id: guest.id }, "time:read_all")
	const second = await account("second", true)
	const elevated = await connect(adminScopes + " time:read", second.cookie)
	expect((await call("get_running_timer", { user_id: 1 }, elevated.access_token)).running).toBeNull()
	const demoted = await server.call(`/api/users/${second.id}`, { method: "PATCH", body: { is_admin: false } })
	expect(demoted.response.status).toBe(200)
	await forbidden(elevated.access_token, "list_time_entries", { all_users: true }, "time:read_all")
	await forbidden(elevated.access_token, "start_timer", { user_id: 1 }, "time:write_all")
	expect((await call("get_account", {}, elevated.access_token)).scopes).toEqual(["time:read"])
	const refresh = await postForm("/oauth/token", { grant_type: "refresh_token", refresh_token: elevated.refresh_token, client_id: elevated.client_id })
	expect(refresh.status).toBe(200)
	const refreshed = await refresh.json() as { scope: string; access_token: string }
	expect(refreshed.scope).toBe("time:read")
	await forbidden(refreshed.access_token, "get_running_timer", { user_id: 1 }, "time:read_all")
})

scenario("empty, ambiguous and malformed inputs are rejected without changing the catalog or history", async () => {
	const a = await project()
	const b = await project("Another")
	const entry = await manual(a)
	const ids = { source_id: a, target_id: b }
	const invalid: [string, Args][] = [
		["create_client", { name: " " }], ["create_project", { name: "X", client_id: 9999 }],
		["create_project", { name: "X", color: "red" }], ["list_projects", { limit: 101 }],
		["update_project", { project_id: a, changes: {} }], ["update_project", { project_id: a, changes: { unexpected: "X" } }],
		["merge_projects", { ...ids, archive_source: true, delete_source: true }], ["merge_projects", { ...ids, target_id: a }],
		["merge_clients", { source_id: 1, target_id: 1 }], ["get_client", { client_id: -1 }],
		["create_time_entry", { project_id: a, started_at: start }], ["create_time_entry", { project_id: a, started_at: end, ended_at: end }],
		["create_time_entry", { project_id: a, started_at: start, ended_at: end, duration_seconds: 30 }],
		["create_time_entry", { project_id: a, started_at: start, duration_seconds: 0 }],
		["create_time_entry", { project_id: a, started_at: "2026-03-16T08:00:00", ended_at: end }],
		["update_time_entry", { entry_id: entry.id, changes: {} }], ["update_time_entry", { entry_id: entry.id, changes: { project_id: null } }],
		["update_time_entry", { entry_id: entry.id, changes: { ended_at: null } }], ["update_time_entry", { entry_id: entry.id, changes: { user_id: 1 } }],
		["bulk_update_time_entries", { updates: [] }], ["bulk_update_time_entries", { entry_ids: [entry.id] }],
		["bulk_update_time_entries", { entry_ids: [entry.id], updates: [{ entry_id: entry.id, changes: { description: "X" } }] }],
		["list_time_entries", { from: end, to: start }], ["start_timer", { started_at: "not a date" }],
		["list_time_entries", { range: "yesterday", from: start }], ["list_time_entries", { range: "all", from: start }],
		["compare_time_periods", { current: {}, previous: { range: "last_month" } }],
		["get_time_report", { from: "0000-01-02" }], ["start_timer", { started_at: "9999-12-31T23:59:00-03:00" }],
		["get_time_report", { from: start, to: start }], ["get_time_report", { timezone: "Europe/Unknown" }],
		["get_time_report", { from: start, range: "this_month" }], ["get_time_report", { range: "all", from: start }],
		["get_daily_time_report", { from: start, to: end, cursor: "2026-03-30" }], ["get_daily_time_report", { limit: 32 }],
		["find_time_gaps", { min_seconds: 0 }], ["find_time_overlaps", { all_users: false }],
	]
	for (const [name, args] of invalid) await rejected(name, args)
	expect((await rest("clients"))).toHaveLength(0)
	expect((await rest("projects"))).toHaveLength(2)
	expect(await rest("time-entries")).toMatchObject([{ id: entry.id, project_id: a, started_at: start, ended_at: end }])
})

scenario("concurrent MCP starts, switches and edits cannot duplicate running timers or overwrite a stale version", async () => {
	const project_id = await project()
	const race = async (name: string, args: Args) => {
		const results = await Promise.all([tool(token, name, args), tool(token, name, args)])
		const ok = results.filter(r => r.body.result?.structuredContent)
		expect(ok).toHaveLength(1)
		expect(results.filter(r => r.body.result?.isError)).toHaveLength(1)
		return ok[0]!.body.result.structuredContent
	}
	const timer = await race("start_timer", { project_id, started_at: start })
	expect(await rest("time-entries?running=true")).toHaveLength(1)
	const { running } = await race("switch_timer", { entry_id: timer.id, project_id, started_at: end })
	expect((await rest("time-entries?running=true")).map((e: any) => e.id)).toEqual([running.id])
	await race("update_time_entry", { entry_id: running.id, changes: { description: "Updated" }, expected_updated_at: running.updated_at })
	await race("stop_timer", { entry_id: running.id, ended_at: after })
	expect(await rest("time-entries?running=true")).toHaveLength(0)
	expect(await rest("time-entries")).toHaveLength(2)
})

scenario("Clockify project, entry and schedule dependencies are preserved through rejected changes", async () => {
	const client = { id: 1 }
	const target = await call("create_client", { name: "Other" })
	const linked = 1
	const project_id = 2
	const entry = { id: 1 }
	const second = await manual(project_id, { started_at: end, ended_at: after })
	await rejected("delete_project", { project_id: linked })
	await rejected("merge_clients", { source_id: client.id, target_id: target.id, delete_source: true })
	expect((await rest(`projects/${project_id}`)).client_id).toBe(client.id)
	await rejected("split_time_entry", { entry_id: entry.id, split_at: "2026-03-16T08:30:00Z" })
	await rejected("merge_time_entries", { entry_ids: [entry.id, second.id] })
	expect(await rest("time-entries")).toHaveLength(2)
}, db => {
	db.run("INSERT INTO clients (id, name, color, created_at, updated_at) VALUES (1,'Scheduled','#123456',?,?)", [start, start])
	db.run("INSERT INTO projects (id, client_id, name, color, created_at, updated_at) VALUES (1,NULL,'Imported','#123456',?,?),(2,1,'Scheduled project','#123456',?,?)", [start, start, start, start])
	db.run("INSERT INTO time_entries (id, project_id, user_id, started_at, ended_at, created_at, updated_at) VALUES (1,2,1,?,?,?,?)", [start, end, start, start])
	db.run("INSERT INTO external_integrations (id, provider, name, config_json, credentials_encrypted_json, created_at, updated_at) VALUES (1,1,'Fixture','{}','{}',?,?)", [start, start])
	db.run("INSERT INTO import_schedules (integration_id, type, name, cadence, timezone, params_json, created_at, updated_at) VALUES (1,1,'Schedule',1,'UTC',?,?,?)", [JSON.stringify({ target_client_id: 1 }), start, start])
	db.run("INSERT INTO clockify_project_links (integration_id, project_id, clockify_workspace_id, clockify_project_id, clockify_name, last_seen_at, created_at, updated_at) VALUES (1,?,'w','p','Imported',?,?,?)", [1, start, start, start])
	db.run("INSERT INTO clockify_time_entry_links (integration_id, time_entry_id, clockify_workspace_id, clockify_time_entry_id, last_seen_at, created_at, updated_at) VALUES (1,?,'w','t',?,?,?)", [1, start, start, start])
})

scenario("100-entry batches preserve request order and roll back every change when the last edit is stale", async () => {
	const source = 1
	const target = await project("Target")
	const first = await call("list_time_entries", { limit: 100, project_id: source })
	const ids: number[] = first.entries.map((entry: { id: number }) => entry.id)
	expect(ids).toHaveLength(100)
	const last = await call("list_time_entries", { limit: 100, project_id: source, before_id: first.next_before_id })
	expect(last.entries).toHaveLength(1)
	const remaining = last.entries[0].id
	await rejected("bulk_update_time_entries", { entry_ids: [...ids, remaining], changes: { project_id: target } })
	const updates = ids.map((entry_id, index) => ({
		entry_id, expected_updated_at: index === 99 ? end : start, changes: { description: `New ${index}`, project_id: target },
	}))
	expect(await rejected("bulk_update_time_entries", { updates })).toContain("has changed")
	expect((await call("list_time_entries", { project_id: target })).entries).toHaveLength(0)
	expect((await call("list_time_entries", { query: "New" })).entries).toHaveLength(0)
	updates[99]!.expected_updated_at = start
	const batch = await call("bulk_update_time_entries", { updates })
	expect(batch.updated_count).toBe(100)
	expect(batch.entries.map((entry: { id: number }) => entry.id)).toEqual(ids)
	expect(batch.entries[99]).toMatchObject({ description: "New 99", project_id: target })
	expect((await rest(`time-entries/${remaining}`)).project_id).toBe(source)
	const merged = await call("merge_time_entries", { entry_ids: ids, description: "Combined" })
	expect(merged.removed_entry_ids).toHaveLength(99)
	expect(merged).toMatchObject({ duration_seconds: 3600, project_id: target })
	expect(await rest("time-entries")).toHaveLength(2)
}, db => {
	db.run("INSERT INTO projects (id, name, color, created_at, updated_at) VALUES (1,'Source','#123456',?,?)", [start, start])
	db.run(`
		WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 101)
		INSERT INTO time_entries (project_id, user_id, description, started_at, ended_at, created_at, updated_at)
		SELECT ?, 1, 'Work ' || i, ?, ?, ?, ? FROM n
	`, [1, start, end, start, start])
})

const futureVersion = "2099-12-31T23:59:59.000Z"
scenario("imported offsets are compared chronologically and guarded edits advance a newer stored version", async () => {
	const project_id = 1
	const early = { id: 1 }
	const later = await manual(project_id, { started_at: end, ended_at: after })
	expect((await call("get_project", { project_id })).usage).toEqual({ entry_count: 2, total_seconds: 7200, latest_started_at: end })
	expect((await call("get_time_report", { from: start, to: after })).total_seconds).toBe(7200)
	expect((await call("list_time_entries", { to: end })).entries).toMatchObject([{ id: early.id }])
	expect((await call("list_time_entries", { from: end })).entries).toMatchObject([{ id: later.id }])
	expect((await call("find_time_gaps", { from: start, to: after })).gaps).toHaveLength(0)
	expect((await call("find_time_overlaps", { from: start, to: after })).overlaps).toHaveLength(0)
	const edit = { entry_id: early.id, expected_updated_at: futureVersion, changes: { description: "Corrected" } }
	const changed = await call("update_time_entry", edit)
	expect(Date.parse(changed.updated_at)).toBeGreaterThan(Date.parse(futureVersion))
	expect(await rejected("update_time_entry", edit)).toContain("has changed")
}, db => {
	db.run("INSERT INTO projects (id, name, color, created_at, updated_at) VALUES (1,'Imported','#123456',?,?)", [start, start])
	db.run("INSERT INTO time_entries (id, project_id, user_id, started_at, ended_at, created_at, updated_at) VALUES (1,1,1,?,?,?,?)",
		["2026-03-16T15:00:00+07:00", "2026-03-16T16:00:00+07:00", start, futureVersion])
})

scenario("team read and write permissions remain independent from each other and personal access", async () => {
	const guest = await account()
	const project_id = await project()
	const guestToken = (await connect("time:read time:write", guest.cookie)).access_token
	const { id: entry_id } = await manual(project_id, { description: "Guest details" }, guestToken)
	const user_id = guest.id
	const reader = (await connect("time:read_all")).access_token
	const writer = (await connect("time:write_all time:read")).access_token
	const edit = { user_id, entry_id, changes: { ended_at: after } }
	await forbidden(reader, "update_time_entry", edit, "time:write_all")
	await forbidden(writer, "get_time_entry", { user_id, entry_id }, "time:read_all")
	expect(await call("update_time_entry", edit, writer)).toEqual({ id: entry_id, success: true })
	expect(await call("get_time_entry", { user_id, entry_id }, reader)).toMatchObject({ description: "Guest details", duration_seconds: 7200 })
	expect((await call("list_time_entries", {}, reader)).entries).toHaveLength(0)
	expect((await call("list_time_entries", { all_users: true }, reader)).entries).toHaveLength(1)
	expect(await call("bulk_update_time_entries", { user_id, entry_ids: [entry_id], changes: { ended_at: end } }, writer)).toEqual({ updated_count: 1 })
	expect((await call("get_time_entry", { entry_id }, guestToken)).ended_at).toBe(end)
	await rejected("get_time_entry", { entry_id }, reader)
	await rejected("delete_time_entry", { entry_id }, writer)
	expect((await rest(`time-entries/${entry_id}`, guest.cookie)).id).toBe(entry_id)
})

scenario("stopping an assigned timer cannot move it to a different project", async () => {
	const first = await project("Planning")
	const second = await project("Development")
	const timer = await call("start_timer", { project_id: first, started_at: start })
	const stop = { entry_id: timer.id, ended_at: end }
	expect(await rejected("stop_timer", { ...stop, project_id: second })).toContain("already has a project")
	expect((await call("get_running_timer")).running).toMatchObject({ id: timer.id, project_id: first, ended_at: null })
	await call("stop_timer", { ...stop, project_id: first })
	expect(await rest(`time-entries/${timer.id}`)).toMatchObject({ project_id: first, ended_at: end })
})

scenario("merges into archived targets leave source records and their links intact", async () => {
	const source = await call("create_client", { name: "Original" })
	const target = await call("create_client", { name: "Archived" })
	const { id: source_id } = await call("create_project", { name: "Planning", client_id: source.id })
	const target_id = await project("Closed")
	const { id } = await manual(source_id)
	await call("archive_client", { client_id: target.id })
	await call("archive_project", { project_id: target_id })
	expect(await rejected("merge_clients", { source_id: source.id, target_id: target.id })).toContain("Restore the target client")
	expect(await rejected("merge_projects", { source_id, target_id })).toContain("Restore the target project")
	expect((await rest(`clients/${source.id}`)).archived_at).toBeNull()
	expect(await rest(`projects/${source_id}`)).toMatchObject({ client_id: source.id, archived_at: null })
	expect((await rest(`time-entries/${id}`)).project_id).toBe(source_id)
})

scenario("archive_source false keeps clients and projects active while moving their links", async () => {
	const source = await call("create_client", { name: "Original" })
	const target = await call("create_client", { name: "Destination" })
	const { id: source_id } = await call("create_project", { name: "Planning", client_id: source.id })
	const target_id = await project("Delivery")
	const entry = await manual(source_id)
	const clients = await call("merge_clients", { source_id: source.id, target_id: target.id, archive_source: false })
	expect(clients).toMatchObject({ source_archived: false, source_deleted: false, moved_project_count: 1 })
	expect((await rest(`clients/${source.id}`)).archived_at).toBeNull()
	expect((await rest(`projects/${source_id}`)).client_id).toBe(target.id)
	const projects = await call("merge_projects", { source_id, target_id, archive_source: false })
	expect(projects).toMatchObject({ source_archived: false, source_deleted: false, moved_time_entry_count: 1 })
	expect((await rest(`projects/${source_id}`)).archived_at).toBeNull()
	expect((await rest(`time-entries/${entry.id}`)).project_id).toBe(target_id)
})

scenario("calendar reports handle leap days, fractional offsets, repeated hours and years before 1970", async () => {
	const days = await call("get_daily_time_report", { from: "2024-02-01", to: "2024-03-01", timezone: "Asia/Kathmandu" })
	expect(days.days).toHaveLength(29)
	expect(days.days.at(-1)).toMatchObject({ date: "2024-02-29", from: "2024-02-28T18:15:00.000Z", to: "2024-02-29T18:15:00.000Z" })
	const october = await call("get_time_report", { timezone: "Australia/Lord_Howe", from: "2026-10-04", to: "2026-10-05" })
	expect(Date.parse(october.period.to) - Date.parse(october.period.from)).toBe(23.5 * 3600000)
	expect(october.full_days).toBe(1)
	const fold = { timezone: "Europe/Helsinki", from: "2026-10-25T03:30:00+03:00", to: "2026-10-25T03:30:00+02:00" }
	const repeated = await call("get_time_report", fold)
	expect(repeated).toMatchObject({ full_days: 0, average_seconds_per_day: null })
	expect(Date.parse(repeated.period.to) - Date.parse(repeated.period.from)).toBe(3600000)
	expect((await call("get_daily_time_report", fold)).days).toMatchObject([{ date: "2026-10-25", from: repeated.period.from, to: repeated.period.to }])
	const project_id = await project()
	const early = await call("create_time_entry", { project_id, started_at: "1969-12-31T23:59:59.250Z", duration_seconds: 2 })
	expect(early).toMatchObject({ started_at: "1969-12-31T23:59:59.250Z", ended_at: "1970-01-01T00:00:01.250Z", duration_seconds: 2 })
	const epoch = await call("get_time_report", { from: "1969-12-31", to: "1970-01-02" })
	expect(epoch).toMatchObject({ full_days: 2, total_seconds: 2, average_seconds_per_day: 1 })
	expect((await call("get_daily_time_report", { from: "0099-12-31", to: "0100-01-02" })).days.map((day: any) => day.date)).toEqual(["0099-12-31", "0100-01-01"])
	await rejected("get_time_report", { timezone: "Asia/Tokyo", from: "2026-12-31", to: "2026-12-29" })
	expect((await call("get_time_report", { from: "2026-12-29", to: "2026-12-31" })).period.from).toBe("2026-12-29T00:00:00.000Z")
})

scenario("report presets, Monday weeks and partial days use the server clock", async () => {
	const day = 86_400_000
	for (const range of ["today", "this_week", "last_14_days", "last_30_days", "this_month", "this_year"]) {
		const { period } = await call("get_time_report", { range })
		const anchor = new Date(period.to)
		const today = Date.UTC(anchor.getUTCFullYear(), anchor.getUTCMonth(), anchor.getUTCDate())
		const expected: Record<string, number> = {
			today, this_week: today - (anchor.getUTCDay() + 6) % 7 * day,
			last_14_days: today - 13 * day, last_30_days: today - 29 * day,
			this_month: Date.UTC(anchor.getUTCFullYear(), anchor.getUTCMonth(), 1), this_year: Date.UTC(anchor.getUTCFullYear(), 0, 1),
		}
		expect(Date.parse(period.from), range).toBe(expected[range]!)
	}
	for (const [range, current] of [["yesterday", "today"], ["last_week", "this_week"], ["last_month", "this_month"], ["last_year", "this_year"]] as const) {
		const { previous, current: recent } = await call("compare_time_periods", { current: { range: current }, previous: { range } })
		expect(previous.period.to, range).toBe(recent.period.from)
		expect(previous.full_days * day).toBe(Date.parse(previous.period.to) - Date.parse(previous.period.from))
	}
	const now = Date.parse((await call("get_running_timer")).as_of)
	await call("start_timer", { started_at: new Date(now + day).toISOString() })
	const window = { from: new Date(now - day).toISOString(), to: new Date(now + 2 * day).toISOString() }
	expect((await call("find_time_gaps", window)).gaps).toEqual([{ ...window, duration_seconds: 3 * day / 1000 }])
	expect((await call("get_time_report", window)).total_seconds).toBe(0)
})

scenario("daily pagination reaches the final supported day without requesting year 10000", async () => {
	const from = "9999-12-30T23:59:59.999Z"
	const to = "9999-12-31T23:59:59.999Z"
	const project_id = await project()
	await manual(project_id, { started_at: from, ended_at: to })
	const range = { from, to, timezone: "UTC", limit: 1 }
	const first = await call("get_daily_time_report", range)
	expect(first.days).toMatchObject([{ date: "9999-12-30", total_seconds: 0.001 }])
	expect(first.next_cursor).toBe("9999-12-31")
	const last = await call("get_daily_time_report", { ...range, cursor: first.next_cursor })
	expect(last.days).toMatchObject([{ date: "9999-12-31", total_seconds: 86399.999 }])
	expect(last.next_cursor).toBeNull()
})

scenario("pre-epoch split, history filter and report windows agree at minus one millisecond", async () => {
	const project_id = await project()
	const iso = (ms: number) => new Date(ms).toISOString()
	const [a, b, c, d] = [iso(-2), iso(-1), iso(0), iso(1)] as const
	const { id } = await manual(project_id, { started_at: a, ended_at: d })
	const halves = await call("split_time_entry", { entry_id: id, split_at: b })
	expect(halves.entries.map((row: any) => row.duration_seconds)).toEqual([0.001, 0.002])
	const history = await rest("time-entries?view=history&before=" + b)
	expect(history.entries.map((row: any) => row.id)).toEqual([id])
	const range = { from: b, to: d }
	const mcp = await call("get_time_report", { ...range, timezone: "UTC" })
	expect(mcp.total_seconds).toBe(0.002)
	const report = await rest("time-report?" + new URLSearchParams(range))
	expect(report.period).toMatchObject(range)
	expect(report.total_seconds).toBe(mcp.total_seconds)
	const days = await rest("time-report?view=days&boundaries=" + encodeURIComponent(JSON.stringify([a, b, c, d])))
	expect(days.map((day: any) => day.total_seconds)).toEqual([0.001, 0.001, 0.001])
	expect((await rest("time-report?range=all")).total_seconds).toBe(0.003)
})

scenario("history and MCP cursors traverse ties, sparse IDs and the Unix epoch exactly once", async () => {
	const project_id = await project()
	const rows: { id: number, ms: number, description: string }[] = []
	for (let i = 0; i < 57; i++) {
		const ms = i === 0 ? 0 : i === 1 ? 1 : i === 2 ? -86400001 : -1
		const description = i % 3 ? "keep" : "other"
		const { id } = await manual(project_id, { started_at: new Date(ms).toISOString(), ended_at: new Date(ms + 1000).toISOString(), description })
		if (i % 13 === 7) await call("delete_time_entry", { entry_id: id })
		else rows.push({ id, ms, description })
	}
	const history = await rest("time-entries?view=history")
	expect(history.entries).toHaveLength(50)
	expect(history.next_cursor).toBeString()
	const tail = await rest("time-entries?view=history&cursor=" + encodeURIComponent(history.next_cursor))
	expect(tail.next_cursor).toBeNull()
	const ordered = rows.toSorted((a, b) => b.ms - a.ms || b.id - a.id)
	expect([...history.entries, ...tail.entries].map(row => row.id)).toEqual(ordered.map(row => row.id))

	const expected = rows.filter(row => row.description === "keep").reverse().map(row => row.id)
	for (const offset of [0, 7, 14, 21, 28, 35, expected.length, 1000000]) {
		const page = await rest(`time-entries?q=keep&sort=id&order=desc&offset=${offset}&limit=7`)
		expect(page.map((row: { id: number }) => row.id)).toEqual(expected.slice(offset, offset + 7))
	}
	for (const limit of [1, 7, expected.length, 100]) {
		let cursor: number | null = null
		const ids: number[] = []
		do {
			const page = await call("list_time_entries", { limit, query: "keep", ...(cursor ? { before_id: cursor } : {}) })
			expect(page.entries.length).toBeLessThanOrEqual(limit)
			ids.push(...page.entries.map((row: any) => row.id))
			cursor = page.next_before_id
			expect(cursor).toBe(ids.length < expected.length ? ids.at(-1)! : null)
			expect(ids.length).toBeLessThanOrEqual(expected.length)
		} while (cursor)
		expect(ids).toEqual(expected)
	}
})

scenario("50,000 intervals fit one report and narrowing an oversized scan recovers", async () => {
	const range = { from: "2026-03-01", to: "2026-04-01" }
	const summary = await call("get_time_report", range)
	expect(summary).toMatchObject({ total_seconds: 1_000_000, entry_count: 50_000, full_days: 31, average_seconds_per_day: 32258.06 })
	const daily = await call("get_daily_time_report", range)
	expect(daily.days).toHaveLength(31)
	expect(daily.days.reduce((sum: number, d: any) => sum + d.total_seconds, 0)).toBe(summary.total_seconds)
	expect((await call("find_time_overlaps", range)).overlaps).toEqual([])
	expect((await call("find_time_gaps", { ...range, offset: 49998 })).gaps.map((gap: any) => gap.duration_seconds)).toEqual([30, 178430])
	expect((await call("list_time_quick_actions")).quick_actions).toHaveLength(8)
	expect((await call("suggest_time_descriptions", { project_id: 1 })).descriptions).toHaveLength(10)
	await call("create_time_entry", { project_id: 1, started_at: "2026-03-01T00:00:00Z", duration_seconds: 3600 })
	expect(await rejected("find_time_overlaps", range)).toContain("Too many entries")
	expect((await call("find_time_overlaps", { ...range, to: "2026-03-02", limit: 1 })).next_offset).toBe(1)
}, db => {
	const first = "2026-03-01T00:00:00.000Z"
	db.run("INSERT INTO projects (id, name, color, created_at, updated_at) VALUES (1,'Scale','#123456',?,?)", [first, first])
	// Twenty seconds of work every fifty seconds, with a final gap to midnight.
	db.run(`WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM n WHERE i<49999)
		INSERT INTO time_entries (project_id,user_id,description,started_at,ended_at,created_at,updated_at)
		SELECT 1,1,'row'||(i%10),strftime('%Y-%m-%dT%H:%M:%fZ',?, '+'||(i*50)||' seconds'),
			strftime('%Y-%m-%dT%H:%M:%fZ',?, '+'||(i*50+20)||' seconds'),?,? FROM n`, [first, first, first, first])
})

scenario("dense overlaps stay paged and the report group limit applies before serialization", async () => {
	const window = { from: start, to: end }
	expect(await rejected("get_time_report", window)).toContain("Too many report groups")
	expect((await call("get_time_report", { ...window, project_id: 1 })).total_seconds).toBe(3600)
	const page = await call("find_time_overlaps", { ...window, limit: 3, offset: 1 })
	expect(page.overlaps.map((row: any) => row.entry_ids)).toEqual([[1, 3], [2, 3], [1, 4]])
	expect(page.next_offset).toBe(4)
	expect(await rejected("find_time_overlaps", { ...window, limit: 10, offset: 100_000 })).toContain("Too many matches")
	expect((await call("find_time_gaps", window)).gaps).toEqual([])
}, db => {
	db.run(`WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<2001)
		INSERT INTO projects (id, name, color, created_at, updated_at)
		SELECT i,'Project '||i,'#123456',?,? FROM n`, [start, start])
	db.run(`INSERT INTO time_entries (project_id,user_id,started_at,ended_at,created_at,updated_at)
		SELECT id,1,?,?,?,? FROM projects ORDER BY id`, [start, end, start, start])
})

scenario("pending and running imports block client deletion while completed and failed jobs allow it", async () => {
	for (const client_id of [1, 2]) {
		expect(await rejected("delete_client", { client_id })).toContain("import depends on this client")
		expect((await call("get_client", { client_id })).id).toBe(client_id)
	}
	for (const client_id of [3, 4]) expect(await call("delete_client", { client_id })).toEqual({ id: client_id, deleted: true })
}, db => {
	for (const status of [1, 2, 3, 4]) {
		db.run("INSERT INTO clients (id, name, color, created_at, updated_at) VALUES (?,?,'#123456',?,?)", [status, "Job " + status, start, start])
		db.run("INSERT INTO jobs (type, status, params_json, created_at, updated_at) VALUES (1,?,?,?,?)", [status, JSON.stringify({ target_client_id: status }), start, start])
	}
})

scenario("description suggestions resolve equal start times by frequency and name before taking twelve", async () => {
	const project_id = await project()
	for (const description of ["Common", "Common", ...Array.from({ length: 14 }, (_, i) => `Item ${String(i).padStart(2, "0")}`)]) {
		await manual(project_id, { description })
	}
	await manual(project_id, { description: "Latest", started_at: end, ended_at: after })
	const { descriptions } = await call("suggest_time_descriptions", { project_id })
	expect(descriptions).toHaveLength(12)
	expect(descriptions.slice(0, 3)).toEqual([
		{ text: "Latest", latest: end, count: 1 },
		{ text: "Common", latest: start, count: 2 },
		{ text: "Item 00", latest: start, count: 1 },
	])
	expect(descriptions.at(-1).text).toBe("Item 09")
	expect(descriptions).toEqual(await rest(`time-entries?view=descriptions&user_id=1&project_id=${project_id}`))
})
