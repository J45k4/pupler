import { defineSync, OFFLINE, OPTIMISTIC } from "../../flexscript/libs/monolith/sync.js"

const mode = OPTIMISTIC | OFFLINE
const model = defineSync({
	resources: {
		entries: {
			path: "/api/time-entries", mode, group: "timer", create: ["start"], member: ["stop"],
			references: { expected_running_id: "entries" },
		},
		lists: { path: "/api/shopping-lists", mode, group: "shopping" },
		items: { path: "/api/shopping-list-items", mode, group: "shopping", references: { "body.shopping_list_id": "lists" } },
	},
	prepare,
	apply,
})

// Monolith normally keeps the confirmed snapshot fixed until the outbox
// drains. An access change must also reach a blocked or uncertain outbox.
// Use its existing account/epoch-locked local transaction without creating
// a network operation or rewriting an attempt, base version or local ID.
export const accessUpdate = Symbol("refresh device permissions")
export const deviceModel = {
	...model,
	enqueue(state, path, method, input, ...args) {
		if (path !== accessUpdate) return model.enqueue(state, path, method, input, ...args)
		const { snapshot, revision } = input
		if (state.revision !== revision || state.snapshot.account !== snapshot.account ||
			state.snapshot.user.id !== snapshot.user.id || !snapshot.access_revision ||
			state.snapshot.access_revision === snapshot.access_revision) return false
		// Titles may have been copied from a now-private item or project.
		// Keep the user's own changes and any exact retry payload intact.
		for (const op of state.queue) delete op.title
		state.snapshot = snapshot
		return true
	},
}
export const { eligible, newState, viewOf, enqueue, nextChange, attempt, acknowledge } = deviceModel

// Pre-upgrade snapshots have no permissions. The server checks every
// operation against live grants when the device reconnects.
export function deviceAccess(snapshot, feature) {
	return snapshot.permissions ? snapshot.permissions[feature] || "none" : "edit"
}

function permitted(snapshot, key, id, existing, method, body) {
	if (deviceAccess(snapshot, key === "entries" ? "time" : "shopping_lists") !== "edit") return false
	if (id && !existing) return false
	if (key === "entries") return true
	if (key === "lists") {
		if (!id || existing.role === "manager") return true
		return method === "PATCH" && Object.keys(body).length === 1 && typeof body.hidden === "boolean"
	}
	const parent = existing?.shopping_list_id ?? body.shopping_list_id
	if (id && "shopping_list_id" in body && body.shopping_list_id !== parent) return false
	const role = snapshot.lists.find(list => list.id === parent)?.role
	if (role === "manager" || role === "editor") return true
	return role === "contributor" && method === "PATCH" && !existing?.removed_at &&
		Object.keys(body).length === 1 && typeof body.done === "boolean"
}

function apply(snapshot, operation, result, { name: key, id: target }) {
	const { body, method, local_id, id } = operation
	const recordId = target ?? local_id
	const existing = snapshot[key].find(row => row.id === recordId)
	// A send or preview may race a permission downgrade. Never reinsert
	// previously readable data into the new snapshot.
	if (!permitted(snapshot, key, target, existing, method, body)) return
	const row = result ?? {
		...key === "entries" ? { ended_at: null, user_id: snapshot.user.id } :
			key === "items" ? { done: false, removed_at: null, unit: "pcs", quantity: 1 } : { hidden: false, role: "manager" },
		...existing, ...body, id: recordId, deviceOperation: id,
	}
	if (!result && key === "items") {
		if (body.removed || method === "DELETE") {
			row.removed_at = operation.time
			row.done = false
		} else if (body.done || body.removed === false) row.removed_at = null
	}
	snapshot[key] = snapshot[key].filter(value => value.id !== recordId && value.id !== row.id)
	if (result?.deleted || (method === "DELETE" && key !== "items")) {
		if (key === "lists") snapshot.items = snapshot.items.filter(value => value.shopping_list_id !== recordId)
		return
	}
	let revision
	if (key === "entries" && !row.ended_at) {
		// During preview keep the old version. Only a matching switch
		// receipt can advance the stopped timer and its pending edits.
		const stopped = result?.stopped
		if (stopped !== undefined) delete row.stopped
		for (const previous of snapshot.entries) {
			if (previous.ended_at) continue
			previous.ended_at = row.started_at
			if (stopped?.id === previous.id && previous.id === operation.expected_running_id &&
				stopped.previous_updated_at === previous.updated_at && Date.parse(stopped.updated_at) > Date.parse(previous.updated_at)) {
				revision = { id: previous.id, before: previous.updated_at, after: stopped.updated_at }
				previous.updated_at = stopped.updated_at
			}
		}
	}
	snapshot[key].unshift(row)
	if (revision) return { revision }
}

function prepare(snapshot, entry, { name: key, id }) {
	const { path, method, body, time: now } = entry
	const existing = snapshot[key].find(row => row.id === id)
	if (id && !existing) throw new Error("That record is unavailable on this device. Open it online to refresh.")
	if (!permitted(snapshot, key, id, existing, method, body)) throw new Error("You don’t have permission to make that change.")
	const running = snapshot.entries.find(row => !row.ended_at)
	const timer = key === "entries"
	if (path.endsWith("/start")) body.started_at ??= now
	if (path.endsWith("/stop")) body.ended_at ??= now
	const row = { ...existing, ...body }
	if (method !== "DELETE") {
		if (timer) {
			if (row.user_id && row.user_id !== snapshot.user.id) throw new Error("Other accounts require a connection.")
			if (row.ended_at && !row.project_id) throw new Error("Choose a project before stopping the timer.")
			if (!row.ended_at && running && running.id !== id && !running.project_id) throw new Error("Assign the running timer to a project first.")
			if (!Number.isFinite(Date.parse(row.started_at)) || (row.ended_at && !(Date.parse(row.ended_at) > Date.parse(row.started_at)))) throw new Error("Check the start and end times.")
			if (!row.ended_at && running && running.id !== id && Date.parse(row.started_at) <= Date.parse(running.started_at)) throw new Error("Start after the current timer.")
		} else if (!row.name?.trim()) throw new Error("Enter a name.")
	}
	const base = existing ?? (timer && !row.ended_at ? running : null)
	let title = row.name || row.description || snapshot.projects?.find(p => p.id === row.project_id)?.name || "Time entry"
	if (path.endsWith("/stop")) title = "Stop · " + title
	else if (path.endsWith("/start")) title = "Start · " + title
	else if (body.removed !== undefined) title = (body.removed ? "Remove · " : "Restore · ") + title
	else if (body.done !== undefined) title = (body.done ? "Bought · " : "To buy · ") + title
	entry.title = title
	entry.expected_running_id = timer ? running?.id ?? null : null
	entry.expected_updated_at = base?.updated_at ?? null
	entry.base_operation_id = base?.deviceOperation ?? null
}

export function fromFields(fields) {
	const body = {}
	for (const [key, value] of fields) {
		if (["action", "token", "id", "_method", "_lookup"].includes(key)) continue
		if (["done", "removed", "hidden"].includes(key)) body[key] = value === "true"
		else if (key.endsWith("_id") || key === "quantity") body[key] = value ? Number(value) : null
		else body[key] = value || null
	}
	return body
}

// Construct local midnights separately. Adding 24 hours would move the
// boundary twice a year in time zones with daylight saving time.
export function calendarBounds(value, monthly) {
	const day = new Date(value)
	const y = day.getFullYear()
	const m = day.getMonth()
	const d = monthly ? 1 : day.getDate() - (day.getDay() + 6) % 7
	// setFullYear preserves 0001–0099 instead of adding 1900.
	const midnight = (month, date) => {
		const boundary = new Date(value)
		boundary.setFullYear(y, month, date)
		boundary.setHours(0, 0, 0, 0)
		return boundary
	}
	const count = monthly ? midnight(m + 1, 0).getDate() : 7
	return Array.from({ length: count + 1 }, (_, i) => +midnight(m, d + i))
}

// Accumulate clipped intervals as integer milliseconds, just like the server.
export function deviceReport(snapshot, bounds, now = Date.now()) {
	const from = bounds[0]
	const to = Math.min(now, bounds.at(-1))
	const projects = new Map(snapshot.projects.map(row => [row.id, row]))
	const clients = new Map(snapshot.clients.map(row => [row.id, row]))
	const totals = new Map()
	const byClient = new Map()
	const days = bounds.slice(1).map((end, i) => ({ start: bounds[i], end, ms: 0 }))
	const entries = []
	const complete = snapshot.incomplete_before === null || from >= Date.parse(snapshot.incomplete_before)
	let total = 0
	const add = (groups, id, name, ms) => {
		const group = groups.get(id) ?? { id, name, ms: 0, count: 0 }
		group.ms += ms
		group.count++
		groups.set(id, group)
	}
	for (const row of snapshot.entries) {
		if (row.user_id !== snapshot.user.id) continue
		const start = Math.max(from, Date.parse(row.started_at))
		const end = row.ended_at ? Math.min(to, Date.parse(row.ended_at)) : to
		const elapsed = end - start
		if (!(elapsed > 0)) continue
		const project = projects.get(row.project_id)
		const client = clients.get(project?.client_id)
		const name = project?.name || "No project"
		total += elapsed
		entries.push({ row, name, seconds: elapsed / 1000, start, end })
		add(totals, row.project_id ?? null, name, elapsed)
		add(byClient, project?.client_id ?? null, client?.name || "No client", elapsed)
		for (const day of days) {
			const ms = Math.min(day.end, end) - Math.max(day.start, start)
			if (ms > 0) day.ms += ms
		}
	}
	const ordered = groups => [...groups.values()]
		.sort((a, b) => b.ms - a.ms || a.name.localeCompare(b.name))
		.map(({ id, name, ms, count }) => ({ id, name, count, seconds: ms / 1000 }))
	const byDay = days.map(({ start, end, ms }) => ({ start, end, seconds: ms / 1000 }))
	entries.sort((a, b) => b.start - a.start || b.row.id - a.row.id)
	return { total: total / 1000, complete, days: byDay, entries, projects: ordered(totals), clients: ordered(byClient) }
}
