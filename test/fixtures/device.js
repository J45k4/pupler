// Bridge for the application's JavaScript modules. The Flexscript runner owns
// scenarios and assertions. This worker never sees a Pupler login cookie.
import { accessUpdate, deviceModel, deviceReport, fromFields, calendarBounds } from "/device-model.js"
import { savedTimerOptions, timerChoices } from "/timer-picker.js"
import { selectedRange, calendarLanes } from "/calendar.js"
import * as policy from "/flexscript/libs/monolith/sync-decisions.js"
import { defineSync, OFFLINE, OPTIMISTIC } from "/flexscript/libs/monolith/sync.js"
import { storeActions } from "./store.js"

const mode = OFFLINE | OPTIMISTIC
const books = defineSync({
	resources: {
		books: { path: "/books", mode },
		notes: { path: "/notes", references: { "body.book_id": "books" }, mode },
		drafts: { path: "/drafts", mode: OPTIMISTIC },
		audit: { path: "/audit", methods: ["POST"], mode: OFFLINE },
	},
	prepare(snapshot, op, rule) {
		const base = snapshot[rule.name].find(row => row.id === rule.id)
		op.base_operation_id = base?.pending ?? null
	},
	apply(snapshot, op, result, rule) {
		const key = rule.id ?? op.local_id
		const rows = snapshot[rule.name]
		const row = result ?? { ...rows.find(row => row.id === key), ...op.body, id: key, pending: op.id }
		snapshot[rule.name] = [...rows.filter(row => row.id !== key), row]
	},
})

const revisions = defineSync({
	resources: { books: { path: "/books", mode }, notes: { path: "/notes", mode } },
	apply(snapshot, entry, result) {
		if (!result) return
		snapshot.committed = result.id
		return { revision: result.related }
	},
})

let model, state, source
const endpoint = "/" + location.search.slice(1)
const actions = {
	...storeActions(endpoint),
	activate: async () => (await import("./cache.js")).activate(),
	dispatch: async (...args) => (await import("./cache.js")).dispatch(...args),
	calendarBounds,
	calendarLanes,
	selectedRange,
	deviceReport,
	timerOptions: options => savedTimerOptions(model.viewOf(state), options),
	timerChoices,
	fromFields: fields => fromFields(new URLSearchParams(fields)),
	policy: calls => calls.map(([name, ...args]) => policy["mono_sync_" + name](...args)),
	init(snapshot, name = "device") {
		model = { device: deviceModel, books, revisions }[name]
		source = snapshot
		state = model.newState(snapshot)
		return state
	},
	source: () => source,
	state: () => state,
	accessUpdate: (snapshot, revision) => model.enqueue(state, accessUpdate, null, { snapshot, revision }),
	clearError() { delete state.queue[0].error },
	load(value) { state = value },
	view: () => model.viewOf(state),
	next: () => model.nextChange(state),
	eligible: (...args) => model.eligible(...args),
	enqueue: (path, method, body, time, online) => model.enqueue(state, path, method, body, time ?? undefined, online),
	ack: (...args) => model.acknowledge(state, ...args),
	attempt: session => model.attempt(state, session),
	cloneAttempt: session => model.attempt(structuredClone(state), session),
	editAttempt(session, id) { model.attempt(state, session).operations[0].id = id },
}

let reply = { value: "ready" }
for (;;) {
	const response = await fetch(endpoint, { method: "POST", body: JSON.stringify(reply) })
	if (response.status === 204) break
	const { name, args } = await response.json()
	try {
		reply = { value: await actions[name](...args) }
	} catch (error) {
		reply = { error: String(error), stack: error.stack }
	}
}
