import { calendarBounds, deviceAccess, deviceReport, eligible, fromFields, viewOf } from "./offline/device-model.js"
import { deactivate, discard, readState, refreshSnapshot, retry, save, start, sync } from "./offline/device-store.js"
import { mountProjectPicker, mountTimerPicker, savedTimerOptions } from "./offline/timer-picker.js"

const device = document.querySelector("#device")
let account = document.querySelector("[data-account]")?.dataset.account
let deviceRevision
const status = document.querySelector("#device-status")
const panel = document.querySelector("#device-view")
const message = document.querySelector("#message")
let state
let timer
let currentList
let editing = Number(location.pathname.match(/^\/time-entries\/(\d+)$/)?.[1]) || null
let creating = location.pathname === "/time-entries/new"
let expanded = 30
let ready

function element(parent, tag, className = "", text = "") {
	const node = document.createElement(tag)
	if (className) node.className = className
	if (text) node.textContent = text
	parent.append(node)
	return node
}

function showError(error) {
	clearTimeout(timer)
	message.hidden = false
	message.textContent = error.message || "Device storage is unavailable."
	message.classList.add("error")
	timer = setTimeout(() => { message.hidden = true }, 6500)
}

function handler(node, event, action) {
	node.addEventListener(event, async e => {
		e.preventDefault()
		if (node.dataset.busy) return
		node.dataset.busy = "true"
		try { await action() }
		catch (error) { showError(error) }
		finally { delete node.dataset.busy }
	})
	return node
}

function button(parent, text, action, style = "quiet small") {
	const node = element(parent, "button", style, text)
	node.type = "button"
	return handler(node, "click", action)
}

function field(parent, hint, value = "") {
	const node = element(parent, "input")
	node.placeholder = hint
	node.setAttribute("aria-label", hint)
	node.value = value || ""
	return node
}

function section() {
	if (location.hash) return location.hash.slice(1)
	if (location.pathname === "/time/monthly") return "monthly"
	if (location.pathname === "/time/weekly" || location.pathname === "/time/overview") return "reports"
	return location.pathname.startsWith("/shopping") ? "shopping" : "timer"
}

function statusText() {
	if (!state) return "Device copy"
	const count = state.queue.length
	if (state.queue.some(op => op.error)) return count + " to review"
	if (count) return count + " pending"
	return navigator.onLine ? "Saved on device" : "Offline"
}

function updateStatus() {
	for (const link of document.querySelectorAll("[data-device]")) {
		link.textContent = statusText()
		link.classList.toggle("unsynced", Boolean(state?.queue.length))
		link.href = "/offline#" + (state?.queue.length ? "pending" : section())
	}
	if (!device || !state) return
	status.replaceChildren()
	const heading = element(status, "div", "card-heading")
	element(heading, "strong", "", statusText())
	element(heading, "small", "muted", state.snapshot.user.name)
	const blocked = state.queue.find(op => op.error)
	const description = blocked?.error || state.error || (navigator.onLine ?
		"Last saved " + dateTime(state.snapshot.saved_at) : "Changes are saved on this device and will sync when you reconnect.")
	element(status, "small", blocked || state.error ? "device-error" : "muted", description)
}

function duration(ms) {
	const sec = Math.max(0, Math.floor(ms / 1000))
	return [Math.floor(sec / 3600), Math.floor(sec / 60) % 60, sec % 60].map(n => String(n).padStart(2, "0")).join(":")
}

function dateTime(iso) {
	if (!iso) return ""
	const d = new Date(iso)
	const clock = d.toLocaleTimeString("fi-FI", { hour: "2-digit", minute: "2-digit", hourCycle: "h23" }).replace(".", ":")
	return d.toLocaleDateString("fi-FI") + " " + clock + (d.getSeconds() ? ":" + String(d.getSeconds()).padStart(2, "0") : "")
}

function readTime(input, original) {
	if (input.value.trim() === dateTime(original)) return original
	if (!input.value.trim()) return null
	const parts = /^(\d{1,2})\.(\d{1,2})\.(\d{4})\s+(\d{1,2})[:.](\d{2})(?::(\d{2}))?$/.exec(input.value.trim())
	if (!parts) throw new Error("Use d.m.yyyy hh:mm for the date and time.")
	const [, d, m, y, h, min, s] = parts.map(part => Number(part || 0))
	const value = new Date(0)
	value.setFullYear(y, m - 1, d)
	value.setHours(h, min, s, 0)
	if (!y || value.getDate() !== d || value.getMonth() + 1 !== m || value.getFullYear() !== y || value.getHours() !== h || value.getMinutes() !== min || value.getSeconds() !== s) throw new Error("Check the date and time.")
	return value.toISOString()
}

function tick() {
	for (const node of device.querySelectorAll("[data-timer]")) node.textContent = duration(Date.now() - Date.parse(node.dataset.timer))
}

async function loadTimerOptions(query, signal) {
	if (navigator.onLine) {
		const path = "/api/time-entries?view=timer-options&" + new URLSearchParams(query)
		const response = await fetch(path, { signal, cache: "no-store" }).catch(() => null)
		if (response?.ok) return response.json()
		if (response || signal.aborted) throw new Error("Search unavailable")
	}
	if (!state || state.snapshot.account !== account || !sameAccess()) throw new Error("No saved data")
	return savedTimerOptions(viewOf(state), query)
}

function mountOnlinePickers() {
	for (const picker of document.querySelectorAll("[data-timer-picker]")) mountTimerPicker(picker, loadTimerOptions)
	for (const project of document.querySelectorAll("select[data-merge-target]")) mountProjectPicker(project, loadTimerOptions)
}

function timeForm(parent, data, entry) {
	const form = element(parent, "form", "stack")
	const picker = entry ? element(form, "div", "entry-picker") : form
	picker.dataset.timerPicker = ""
	const description = field(picker, "Client, project or description", entry?.description)
	description.name = "description"
	const project = element(picker, "input")
	project.type = "hidden"
	project.name = "project_id"
	const controls = element(picker, "div", "timer-controls")
	let from, to
	if (entry) {
		if (entry.project_id) {
			const row = data.projects.find(p => p.id === entry.project_id)
			const client = data.clients.find(c => c.id === row?.client_id)
			project.value = entry.project_id
			project.dataset.label = [row?.name, client?.name].filter(Boolean).join(" · ") || "#" + entry.project_id
		}
		from = field(form, "Start · d.m.yyyy hh:mm", dateTime(entry.started_at))
		to = field(form, "End · d.m.yyyy hh:mm", dateTime(entry.ended_at))
	} else form.dataset.timerStart = ""
	const actions = entry ? element(form, "div", "actions") : controls
	element(actions, "button", "primary", entry ? entry.id ? "Save changes" : "Add entry" : "Start timer")
	if (entry) button(actions, "Cancel", () => { editing = null; creating = false; render() })
	mountTimerPicker(picker, query => savedTimerOptions(data, query))
	handler(form, "submit", async () => {
		const body = { project_id: Number(project.value) || null, description: description.value.trim() || null }
		if (entry) {
			body.started_at = readTime(from, entry.started_at)
			body.ended_at = readTime(to, entry.ended_at)
			if (entry.id) await save("/api/time-entries/" + entry.id, "PATCH", body)
			else {
				if (!body.ended_at) throw new Error("Enter an end time for this entry.")
				await save("/api/time-entries", "POST", body)
			}
			editing = null
			creating = false
		} else await save("/api/time-entries/start", "POST", body)
		render()
	})
}

function timerPage(data) {
	const edit = deviceAccess(data, "time") === "edit"
	const running = data.entries.find(row => !row.ended_at)
	const card = element(panel, "section", "card timer" + (running ? " running" : ""))
	const name = row => data.projects.find(p => p.id === row.project_id)?.name ?? "Choose a project"
	element(card, "h2", "", running ? "Running" : "Timer")
	const elapsed = element(card, "div", "elapsed", "00:00:00")
	if (running) elapsed.dataset.timer = running.started_at
	if (!running) {
		if (edit) timeForm(card, data)
		else element(card, "small", "muted", "View only")
	} else if (edit && editing === running.id) timeForm(card, data, running)
	else {
		element(card, "strong", "", name(running))
		element(card, "span", "muted", running.description)
		const actions = element(card, "div", "actions")
		if (edit && running.project_id) button(actions, "Stop timer", () => save("/api/time-entries/" + running.id + "/stop", "POST", {}), "primary")
		if (edit) button(actions, "Edit", () => { editing = running.id; render() })
	}
	const history = element(panel, "section", "card")
	const heading = element(history, "div", "card-heading")
	element(heading, "h2", "", "Recent entries")
	if (edit) button(heading, "+ Entry", () => { editing = null; creating = true; render() })
	const entries = data.entries.filter(row => row.ended_at).sort((a, b) => Date.parse(b.started_at) - Date.parse(a.started_at))
	if (edit && creating) {
		const params = new URLSearchParams(location.search)
		const now = Math.floor(Date.now() / 60000) * 60000
		const instant = (name, fallback) => {
			const stamp = Date.parse(params.get(name))
			return new Date(Number.isFinite(stamp) ? stamp : fallback).toISOString()
		}
		timeForm(history, data, { started_at: instant("started_at", now - 3600000), ended_at: instant("ended_at", now) })
	} else if (edit && editing && editing !== running?.id) {
		const selected = entries.find(row => row.id === editing)
		if (selected) timeForm(history, data, selected)
		else element(history, "p", "device-error", "This entry is outside the saved history. Open it online to refresh.")
	}
	const day = new Date()
	day.setHours(0, 0, 0, 0)
	const total = entries.reduce((sum, row) => sum + Math.max(0, Math.min(Date.now(), Date.parse(row.ended_at)) - Math.max(+day, Date.parse(row.started_at))), 0)
	element(history, "small", "muted", "Finished today · " + duration(total))
	for (const row of entries.slice(0, expanded)) {
		if (edit && row.id === editing) continue
		const line = element(history, "div", "record")
		const info = element(line, "div", "row-main")
		element(info, "strong", "", name(row))
		element(info, "small", "muted", [dateTime(row.started_at), row.description].filter(Boolean).join(" · "))
		element(line, "span", "number", duration(Date.parse(row.ended_at) - Date.parse(row.started_at)))
		if (edit) button(line, "Edit", () => {
			creating = false
			editing = row.id
			render()
			panel.querySelector(".card:not(.timer) form")?.scrollIntoView({ block: "nearest" })
		})
	}
	if (entries.length > expanded) button(history, "More entries", () => { expanded += 30; render() })
	tick()
}

const localDate = ms => new Date(ms).toLocaleDateString("fi-FI")
const localDay = ms => new Date(ms).toLocaleDateString("fi-FI", { weekday: "short", day: "numeric", month: "numeric" })

function dayParam() {
	const value = new URLSearchParams(location.search).get("date")
	if (/^\d{4}-\d{2}-\d{2}$/.test(value)) {
		const ms = Date.parse(value + "T12:00:00")
		if (Number.isFinite(ms)) return ms
	}
	return Date.now()
}

function changePeriod(value, monthly) {
	const day = new Date(value)
	const url = new URL(location.href)
	url.searchParams.set("date", [day.getFullYear(), day.getMonth() + 1, day.getDate()].map((x, i) => String(x).padStart(i ? 2 : 4, "0")).join("-"))
	url.hash = monthly ? "monthly" : "reports"
	history.replaceState(null, "", url)
	editing = null
	render()
}

function meters(parent, title, rows) {
	const card = element(parent, "section", "card")
	element(card, "h2", "", title)
	const max = Math.max(1, ...rows.map(row => row.seconds))
	for (const { name, seconds } of rows) {
		const line = element(card, "div", "meter-row")
		element(line, "span", "row-title", name)
		const bar = element(line, "progress")
		bar.setAttribute("aria-label", name)
		bar.max = max
		bar.value = seconds
		element(line, "strong", "number", duration(seconds * 1000))
	}
}

function reportPanel(parent, data, report, bounds, daily) {
	const card = element(parent, "section", "card")
	const head = element(card, "div", "card-heading")
	element(head, "h2", "", "My saved time")
	element(head, "strong", "number", duration(report.total * 1000))
	// Only dt_invalid(), one millisecond before year 0001, means no lower bound.
	const start = bounds[0] === -62135596800001 ? "All time" : localDate(bounds[0])
	element(card, "small", "muted", start + " – " + localDate(bounds.at(-1) - 1))
	if (!report.complete) element(card, "p", "device-error", "Partial totals. Older entries are outside this device’s saved history.")
	if (state.queue.some(change => change.path.startsWith("/api/time-entries"))) {
		element(card, "a", "text-link", "Includes pending timer changes").href = "/offline#pending"
	}
	if (!report.entries.length) { element(card, "p", "muted", "No saved entries in this period."); return }
	if (daily) meters(parent, "Daily hours", report.days.map(day => ({ name: localDay(day.start), seconds: day.seconds })))
	meters(parent, "Clients", report.clients)
	meters(parent, "Projects", report.projects)
	const history = element(parent, "section", "card")
	element(history, "h2", "", "Entries")
	for (const { row, name, seconds } of report.entries) {
		if (device && editing === row.id) { timeForm(history, data, row); continue }
		const line = element(history, "div", "record")
		const info = element(line, "div", "row-main")
		element(info, "strong", "", name)
		element(info, "small", "muted", [dateTime(row.started_at), row.description, !row.ended_at && "Running"].filter(Boolean).join(" · "))
		element(line, "span", "number", duration(seconds * 1000))
		if (device && deviceAccess(data, "time") === "edit") button(line, "Edit", () => { editing = row.id; render() })
	}
}

function reportsPage(data) {
	const monthly = section() === "monthly"
	const day = dayParam()
	const bounds = calendarBounds(day, monthly)
	const actions = element(panel, "div", "actions")
	button(actions, "← Previous", () => changePeriod(bounds[0] - 1, monthly))
	button(actions, "Today", () => changePeriod(Date.now(), monthly))
	button(actions, "Next →", () => changePeriod(bounds.at(-1), monthly))
	button(actions, monthly ? "Show week" : "Show month", () => changePeriod(day, !monthly))
	reportPanel(panel, data, deviceReport(data, bounds), bounds, true)
}

// A stale or incomplete device copy must never stand in for the whole team.
// For personal reports, overlay pending edits until the server confirms them.
function pendingReport() {
	if (device) return
	const online = document.querySelector("[data-report-owner]")
	if (!online) return
	document.getElementById("device-report")?.remove()
	online.hidden = false
	if (!sameAccess() || !state?.queue.some(change => change.path.startsWith("/api/time-entries"))) return
	const owner = Number(online.dataset.reportOwner)
	if (owner !== -1 && owner !== state.snapshot.user.id) return
	const data = viewOf(state)
	const daily = ["/time/weekly", "/time/monthly"].includes(location.pathname)
	const bounds = daily ? calendarBounds(dayParam(), location.pathname === "/time/monthly")
		: [Number(online.dataset.reportFrom), Number(online.dataset.reportTo)]
	const report = deviceReport(data, bounds)
	const local = document.createElement("section")
	local.id = "device-report"
	online.before(local)
	if (owner === -1 || !report.complete) {
		const info = element(local, "div", "card")
		element(info, "span", "", "The totals below show confirmed server data. Your device has pending timer changes.")
		element(info, "a", "text-link", "View my saved time").href = "/offline" + location.search + (location.pathname === "/time/monthly" ? "#monthly" : "#reports")
		return
	}
	online.hidden = true
	reportPanel(local, data, report, bounds, daily)
}

function shoppingPage(data) {
	const head = element(panel, "section", "card")
	element(head, "h2", "", "Shopping lists")
	const writable = deviceAccess(data, "shopping_lists") === "edit"
	if (writable) {
		const create = element(head, "form", "inline")
		const title = field(create, "New list name")
		title.required = true
		element(create, "button", "primary", "+ List")
		handler(create, "submit", async () => {
			const entry = await save("/api/shopping-lists", "POST", { name: title.value.trim() })
			currentList = entry.local_id
			render()
		})
	}
	if (!data.lists.length) return
	const pick = element(head, "select")
	pick.setAttribute("aria-label", "Shopping list")
	const list = data.lists.find(row => row.id === currentList) || data.lists.find(row => !row.hidden) || data.lists[0]
	currentList = list.id
	for (const row of data.lists) pick.add(new Option(row.name + (row.hidden ? " · hidden" : ""), row.id, false, row.id === list.id))
	pick.onchange = () => { currentList = Number(pick.value); render() }
	const card = element(panel, "section", "card")
	const edit = writable && (list.role === "manager" || list.role === "editor")
	const tick = writable && (edit || list.role === "contributor")
	element(card, "h2", "", list.name)
	if (edit) {
		const form = element(card, "form", "quick-add")
		const name = field(form, "Add an item")
		name.required = true
		const quantity = field(form, "Quantity", 1)
		quantity.name = "quantity"
		quantity.inputMode = "decimal"
		const unit = field(form, "Unit", "pcs")
		element(form, "button", "primary", "Add")
		handler(form, "submit", async () => {
			const n = Number(quantity.value.replace(",", "."))
			if (!Number.isFinite(n) || n <= 0 || !unit.value.trim()) throw new Error("Enter a quantity and unit.")
			await save("/api/shopping-list-items", "POST", { name: name.value.trim(), shopping_list_id: list.id, quantity: n, unit: unit.value.trim(), done: false })
			render()
			panel.querySelector(".quick-add input")?.focus()
		})
	} else element(card, "p", "muted", tick ? "Check and uncheck items" : "View only")
	const items = data.items.filter(item => item.shopping_list_id === list.id)
	const group = item => item.removed_at ? "Removed" : item.done ? "Bought" : "To buy"
	for (const label of ["To buy", "Bought", "Removed"]) {
		const rows = items.filter(item => group(item) === label)
		if (!rows.length && label !== "To buy") continue
		element(card, "strong", "muted", label + " · " + rows.length)
		for (const row of rows) {
			const line = element(card, "div", row.done ? "list-item done" : "list-item")
			const update = body => save("/api/shopping-list-items/" + row.id, "PATCH", body)
			if (tick && !row.removed_at) {
				const done = element(line, "input")
				done.type = "checkbox"
				done.checked = row.done
				done.setAttribute("aria-label", "Bought " + row.name)
				handler(done, "change", () => update({ done: done.checked }))
			}
			element(line, "span", "row-main", row.name)
			element(line, "small", "quantity", row.quantity + " " + row.unit)
			if (edit) button(line, row.removed_at ? "Restore" : "Remove", () => update({ removed: !row.removed_at }))
		}
	}
}

function pendingPage() {
	const card = element(panel, "section", "card")
	element(card, "h2", "", "Saved changes")
	if (!state.queue.length) {
		element(card, "p", "muted", "Everything saved on this device has synced.")
		return
	}
	for (const op of state.queue) {
		const line = element(card, "div", "device-change")
		const area = op.path.includes("time-entries") ? "Timer" : "Shopping"
		const info = op.title || op.body.name || op.body.description || "Saved change"
		element(line, "strong", "", area + " · " + info)
		element(line, "small", "muted", dateTime(op.time) + (op.attempt ? " · Sent, awaiting confirmation" : " · Saved locally"))
		if (op.error) element(line, "p", "device-error", op.error)
	}
	const actions = element(card, "div", "actions")
	button(actions, "Retry sync", retry, "primary")
	button(actions, "Download copy", () => {
		const file = new Blob([JSON.stringify(state.queue, null, "\t")], { type: "application/json" })
		const link = document.createElement("a")
		link.href = URL.createObjectURL(file)
		link.download = "pupler-pending.json"
		link.click()
		setTimeout(() => URL.revokeObjectURL(link.href), 5000)
	}, "quiet")
	button(actions, "Discard", async () => {
		if (confirm("Discard all pending changes on this device? Already confirmed changes will remain on the server.")) await discard()
	}, "danger")
}

function render() {
	updateStatus()
	if (!device) { pendingReport(); return }
	panel.replaceChildren()
	device.querySelector(".tabs").hidden = !state || !sameAccess()
	if (state && !sameAccess()) {
		status.textContent = "Refreshing access…"
		return
	}
	if (!state) {
		status.textContent = "Sign in online to prepare a device copy."
		element(status, "a", "text-link", "Sign in").href = "/login"
		return
	}
	const time = deviceAccess(state.snapshot, "time") !== "none"
	const shopping = deviceAccess(state.snapshot, "shopping_lists") !== "none"
	let page = section()
	if (page !== "pending" && !(page === "shopping" ? shopping : time)) page = time ? "timer" : shopping ? "shopping" : "pending"
	for (const tab of device.querySelectorAll(".tabs a")) {
		tab.hidden = tab.hash === "#shopping" ? !shopping : tab.hash !== "#pending" && !time
		if (tab.hash === "#" + (page === "monthly" ? "reports" : page)) tab.setAttribute("aria-current", "page")
		else tab.removeAttribute("aria-current")
	}
	if (page === "pending") pendingPage()
	else if (page === "shopping") shoppingPage(viewOf(state))
	else if (page === "reports" || page === "monthly") reportsPage(viewOf(state))
	else timerPage(viewOf(state))
}

function sameAccess() {
	const expected = device ? deviceRevision : document.querySelector("[data-account]")?.dataset.access
	return (!account || state?.snapshot.account === account) && (!expected || state?.snapshot.access_revision === expected)
}

function receive(next) {
	const changed = state && (state.snapshot.account !== next?.snapshot.account ||
		state.snapshot.access_revision !== next?.snapshot.access_revision)
	state = next
	if (changed) {
		editing = null
		creating = false
		currentList = null
	}
	if (!changed && device && state && document.activeElement?.closest("#device-view form") && !document.activeElement?.closest("form[data-busy]")) updateStatus()
	else render()
}

// Persist before sending. If the connection stalls, continue on the device
// page. Editing another user's time entries always uses the online API.
async function submit(form, fields) {
	const { action, method } = form.dataset
	if (!eligible(action, method)) return false
	if (!state && navigator.onLine) await ready
	if (!state || !sameAccess()) return false
	const body = fromFields(fields)
	if ("user_id" in body && body.user_id !== state.snapshot.user.id) return false
	if (method === "DELETE" && navigator.onLine) return false
	const id = Number(action.match(/\/(\d+)(?:\/stop)?$/)?.[1])
	if (id && action.includes("time-entries") && !state.snapshot.entries.some(e => e.id === id)) return false
	if (id && action.includes("shopping-list-items") && !state.snapshot.items.some(e => e.id === id)) return false
	const operation = await save(action, method, body)
	if (navigator.onLine) {
		await Promise.race([sync(), new Promise(resolve => setTimeout(resolve, 900))])
		const latest = await readState()
		if (latest && !latest.queue.some(op => op.id === operation.id)) {
			const dest = form.dataset.next
			if (dest) location.assign(dest.startsWith("/time/weekly?") ? dest : action.includes("shopping") ? "/shoppinglist" : "/time")
			return true
		}
	}
	location.assign("/offline#" + (action.includes("shopping") ? "shopping" : "timer"))
	return true
}

function refresh() {
	mountOnlinePickers()
	updateStatus()
	pendingReport()
	if (navigator.onLine) void refreshSnapshot(document.querySelector("[data-account]")?.dataset.access).catch(() => {})
}

// Unlike the signed-in pages the cached shell has no account in its HTML.
// Check the browser session before opening an IndexedDB copy. A network
// failure still permits the last active user to work offline.
async function deviceSession() {
	if (!navigator.onLine) return true
	const response = await fetch("/api/auth/session", { cache: "no-store", signal: AbortSignal.timeout(6000) }).catch(() => null)
	if (!response || response.status >= 500) return true
	const current = response.ok ? await response.json() : null
	if (!current?.account || (account && account !== current.account)) {
		await deactivate()
		if (current?.account) location.replace("/")
		else receive(null)
		return false
	}
	account = current.account
	deviceRevision = current.access_revision
	if (state && !sameAccess()) render()
	return true
}

let checking = false
let requested = false
async function refreshDevice() {
	requested = true
	if (checking || document.hidden) return
	checking = true
	try {
		while (requested) {
			requested = false
			if (!await deviceSession()) return
			await refreshSnapshot(deviceRevision)
		}
	} catch (error) {
		if (state && !sameAccess()) showError(error)
	} finally { checking = false }
}

async function boot() {
	mountOnlinePickers()
	if (!device && !account) {
		if (location.pathname === "/login") await deactivate()
		return
	}
	if ("serviceWorker" in navigator && navigator.onLine) {
		navigator.serviceWorker.register("/service-worker.js", { updateViaCache: "none" }).catch(showError)
	}
	if (device) {
		if (!await deviceSession()) return
		setInterval(tick, 1000)
		window.addEventListener("hashchange", () => { editing = null; creating = false; render() })
	}
	window.addEventListener("online", updateStatus)
	window.addEventListener("offline", updateStatus)
	await start(account, receive)
	if (device && state) account ??= state.snapshot.account
	if (!state) render()
	if (!device && !sameAccess()) refresh()
	// The offline shell has no server-rendered page or client.js listener.
	if (device) {
		const events = new EventSource("/events")
		events.onmessage = refreshDevice
		events.onerror = () => { if (events.readyState === EventSource.CLOSED) void refreshDevice() }
		window.addEventListener("online", refreshDevice)
		document.addEventListener("visibilitychange", refreshDevice)
		if (!sameAccess()) await refreshDevice()
	}
}

ready = boot().catch(error => {
	if (device) { render(); showError(error) }
	else if (account) {
		for (const link of document.querySelectorAll("[data-device]")) link.textContent = "Online only"
	}
})
window.puplerDevice = { submit, refresh, deactivate }
