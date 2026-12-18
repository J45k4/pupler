// The last confirmed server snapshot is immutable while a request is in
// flight. Replay the queue on a separate copy for display and validation.
export function family(path) {
	if (path.startsWith("/api/time-entries")) return "entries"
	if (path.startsWith("/api/shopping-list-items")) return "items"
	if (path.startsWith("/api/shopping-lists")) return "lists"
}

export function eligible(path, method) {
	if (method === "POST") return /^\/api\/(time-entries(?:\/start|\/-?\d+\/stop)?|shopping-list-items|shopping-lists)$/.test(path)
	return ["PATCH", "DELETE"].includes(method) && /^\/api\/(time-entries|shopping-list-items|shopping-lists)\/-?\d+$/.test(path)
}

export function newState(snapshot) {
	return { snapshot, client: crypto.randomUUID(), queue: [], next: -1, error: "" }
}

function target(path) {
	return Number(path.match(/\/(-?\d+)(?:\/stop)?$/)?.[1]) || null
}

function apply(snapshot, operation, result) {
	const { path, body, method, local_id, id } = operation
	const key = family(path)
	const recordId = target(path) ?? local_id
	const existing = snapshot[key].find(row => row.id === recordId)
	const row = result ?? {
		...key === "entries" ? { ended_at: null, user_id: snapshot.user.id } :
			key === "items" ? { done: false, removed_at: null, unit: "pcs", quantity: 1 } : { hidden: false, role: "editor" },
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
	if (key === "entries" && !row.ended_at) {
		for (const previous of snapshot.entries) {
			if (!previous.ended_at) previous.ended_at = row.started_at
		}
	}
	snapshot[key].unshift(row)
}

export function viewOf(state) {
	const snapshot = structuredClone(state.snapshot)
	for (const entry of state.queue) apply(snapshot, entry)
	return snapshot
}

export function enqueue(state, path, method, input, now = new Date().toISOString()) {
	if (!eligible(path, method)) throw new Error("This change needs a connection.")
	const key = family(path)
	const snapshot = viewOf(state)
	const id = target(path)
	const existing = snapshot[key].find(row => row.id === id)
	if (id && !existing) throw new Error("That record is unavailable on this device. Open it online to refresh.")
	const body = { ...input }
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
	if (key === "items" && snapshot.lists.find(list => list.id === row.shopping_list_id)?.role !== "editor") throw new Error("Only editors can change items.")
	const base = timer && (existing ?? running)
	let title = row.name || row.description || snapshot.projects?.find(p => p.id === row.project_id)?.name || "Time entry"
	if (path.endsWith("/stop")) title = "Stop · " + title
	else if (path.endsWith("/start")) title = "Start · " + title
	else if (body.removed !== undefined) title = (body.removed ? "Remove · " : "Restore · ") + title
	else if (body.done !== undefined) title = (body.done ? "Bought · " : "To buy · ") + title
	const entry = {
		title, id: crypto.randomUUID(), path, method, body, time: now,
		local_id: id ? null : state.next--,
		expected_running_id: timer ? running?.id ?? null : null,
		expected_updated_at: base?.updated_at ?? null,
		base_operation_id: base?.deviceOperation ?? null,
	}
	if (state.queue.length >= 10000 || new TextEncoder().encode(JSON.stringify(entry)).length > 180000) throw new Error("Sync your saved changes before adding more.")
	state.queue.push(entry)
	return entry
}

// Attempt one operation at a time so an acknowledged local ID can be
// rewritten before its dependents are first sent. Never rewrite a retry.
export function nextChange(state) {
	const blocked = new Set()
	for (const entry of state.queue) {
		const group = family(entry.path) === "entries" ? "timer" : "shopping"
		if (entry.error) blocked.add(group)
		if (!blocked.has(group)) return entry
	}
}

export function attempt(state, session) {
	const entry = nextChange(state)
	if (!entry) return
	if (!entry.attempt) {
		const { time, error, title, ...payload } = entry
		entry.attempt = { account: state.snapshot.account, user_id: state.snapshot.user.id, client_id: state.client, sync_session: session, operations: [structuredClone(payload)] }
	}
	return entry.attempt
}

export function acknowledge(state, answer) {
	const entry = state.queue.find(row => row.id === answer.id)
	if (!entry) return
	if (answer.status !== 200 || !answer.result) {
		entry.error = answer.error || "Review this change before retrying."
		return
	}
	const row = answer.result
	apply(state.snapshot, entry, row)
	state.queue = state.queue.filter(item => item !== entry)
	for (const later of state.queue) {
		if (later.attempt) continue
		const local = entry.local_id
		if (local) {
			if (target(later.path) === local) later.path = later.path.replace("/" + local, "/" + row.id)
			if (later.body.shopping_list_id === local) later.body.shopping_list_id = row.id
			if (later.expected_running_id === local) later.expected_running_id = row.id
		}
		if (later.base_operation_id === entry.id) {
			later.base_operation_id = null
			later.expected_updated_at = row.updated_at ?? null
		}
	}
	state.error = ""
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
	const count = monthly ? new Date(y, m + 1, 0).getDate() : 7
	return Array.from({ length: count + 1 }, (_, i) => +new Date(y, m, d + i))
}

// Match the server's clip-then-round rule for each entry, both for the
// whole period and independently for each day, including running timers.
export function deviceReport(snapshot, bounds, now = Date.now()) {
	const from = bounds[0]
	const to = Math.min(now, bounds.at(-1))
	const projects = new Map(snapshot.projects.map(row => [row.id, row]))
	const clients = new Map(snapshot.clients.map(row => [row.id, row]))
	const totals = new Map()
	const byClient = new Map()
	const days = bounds.slice(1).map((end, i) => ({ start: bounds[i], end, seconds: 0 }))
	const entries = []
	const complete = snapshot.incomplete_before === null || from >= Date.parse(snapshot.incomplete_before)
	let total = 0
	const add = (groups, id, name, seconds) => {
		const group = groups.get(id) ?? { id, name, seconds: 0, count: 0 }
		group.seconds += seconds
		group.count++
		groups.set(id, group)
	}
	for (const row of snapshot.entries) {
		if (row.user_id !== snapshot.user.id) continue
		const start = Math.max(from, Date.parse(row.started_at))
		const end = row.ended_at ? Math.min(to, Date.parse(row.ended_at)) : to
		const seconds = Math.floor((end - start) / 1000)
		if (!(seconds > 0)) continue
		const project = projects.get(row.project_id)
		const client = clients.get(project?.client_id)
		const name = project?.name || "No project"
		total += seconds
		entries.push({ row, name, seconds, start, end })
		add(totals, row.project_id ?? null, name, seconds)
		add(byClient, project?.client_id ?? null, client?.name || "No client", seconds)
		for (const day of days) {
			const ms = Math.min(day.end, end) - Math.max(day.start, start)
			if (ms > 0) day.seconds += Math.floor(ms / 1000)
		}
	}
	const ordered = groups => [...groups.values()].sort((a, b) => b.seconds - a.seconds || a.name.localeCompare(b.name))
	entries.sort((a, b) => b.start - a.start || b.row.id - a.row.id)
	return { total, complete, days, entries, projects: ordered(totals), clients: ordered(byClient) }
}
