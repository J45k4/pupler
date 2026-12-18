import { acknowledge, attempt, enqueue, nextChange, newState } from "./device-model.js"

let opening
let key
let busy
let loading
let generation = 0
let channel
let notify = () => {}
const database = () => opening ??= new Promise((resolve, reject) => {
	const request = indexedDB.open("pupler-flex", 1)
	request.onupgradeneeded = () => request.result.createObjectStore("data")
	request.onsuccess = () => resolve(request.result)
	request.onerror = () => reject(request.error)
})

async function transaction(run) {
	const db = await database()
	return new Promise((resolve, reject) => {
		const tx = db.transaction("data", "readwrite")
		let result, error
		tx.oncomplete = () => resolve(result)
		tx.onabort = () => reject(error || tx.error || new Error("Device storage unavailable."))
		const store = tx.objectStore("data")
		function read(id, next) {
			const request = store.get(id)
			request.onsuccess = () => {
				try { result = next(request.result) }
				catch (e) { error = e; tx.abort() }
			}
		}
		run(store, read)
	})
}

export async function activeAccount() {
	return transaction((store, read) => read("active", active => active))
}

export async function deactivate() {
	generation++
	if (window.indexedDB) await transaction(store => store.delete("active"))
	channel?.postMessage({ signedOut: true })
	key = null
}

async function change(mutator, announce = true) {
	const expected = key
	if (!expected) return
	const result = await transaction((store, read) => read("active", active => {
		if (active !== expected) return
		read(expected, state => {
			if (!state) return
			const value = mutator(state)
			store.put(state, expected)
			return { state, value }
		})
	}))
	if (result && key === expected && announce) {
		generation++
		notify(result.state)
		channel?.postMessage({ key })
	}
	return result
}

export async function readState() {
	const expected = key
	if (!expected) return
	return transaction((store, read) => read("active", active => {
		if (active === expected) read(expected, data => data)
	}))
}

async function api(path, body) {
	const response = await fetch("/api/offline/" + path, {
		cache: "no-store",
		signal: AbortSignal.timeout(12000),
		...body && { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) },
	})
	if (response.status === 401) throw new Error("Sign in again to sync this account.")
	if (!response.ok) throw new Error((await response.json()).error || "Could not sync changes.")
	return response.json()
}

async function loadSnapshot(expected, activate) {
	const revision = generation
	const saved = await readState()
	if (saved?.queue.length) return saved
	const query = new URLSearchParams()
	for (const [name, attr] of [["entries", "data-keep-entry"], ["items", "data-keep-item"]]) {
		const opened = [...document.querySelectorAll("[" + attr + "]")].map(el => Number(el.getAttribute(attr)))
		const history = saved?.snapshot["kept_" + name] ?? []
		const keep = Array.from(new Set([...opened, ...history])).slice(0, 100)
		if (keep.length) query.set(name, keep.join(","))
	}
	const snapshot = await api(query.size ? "snapshot?" + query : "snapshot")
	if (snapshot.account !== expected || revision !== generation) return
	const state = await transaction((store, read) => read("active", active => {
		if (!activate && active !== expected) return
		if (activate) store.put(expected, "active")
		read(expected, saved => {
			// A pending timer is based on this exact snapshot. Its expected
			// version must survive refreshes and updates in another tab.
			if (saved?.queue.length) return saved
			const data = saved ?? newState(snapshot)
			data.snapshot = snapshot
			data.error = ""
			store.put(data, expected)
			return data
		})
	}))
	if (state && key === expected) notify(state)
	return state
}

export function refreshSnapshot(activate = false) {
	if (!key || !navigator.onLine || busy) return
	if (!loading) loading = loadSnapshot(key, activate).finally(() => { loading = null })
	return loading
}

async function send() {
	const expected = key
	let session
	let applied = false
	while (expected && key === expected && navigator.onLine) {
		const state = await readState()
		if (!state) break
		const next = nextChange(state)
		if (!next) break
		if (!session && !next.attempt) session = (await api("sync")).sync_session
		// Commit the exact attempted payload before the first network send.
		const pending = await change(current => attempt(current, next.attempt?.sync_session || session), false)
		const request = pending?.value
		if (!request || expected !== key) break
		const response = await api("sync", request)
		const answer = response.results?.[0]
		if (answer?.id !== request.operations[0].id) throw new Error("Could not confirm the saved change.")
		if (answer.status >= 500) throw new Error(answer.error || "Server unavailable.")
		if (expected !== key) break
		await change(current => acknowledge(current, answer))
		if (answer.status === 200) applied = true
	}
	if (applied) window.dispatchEvent(new Event("pupler-synced"))
}

export async function sync() {
	if (busy || !key || !navigator.onLine) return busy
	const work = navigator.locks ? navigator.locks.request("pupler-flex-" + key, send) : send()
	busy = work.catch(async error => {
		const message = error.name === "TypeError" ? "Connection lost. Changes are saved here." : error.message
		await change(current => { current.error = message })
	}).finally(() => { busy = null })
	return busy
}

export async function save(path, method, body) {
	const saved = await change(state => enqueue(state, path, method, body))
	if (!saved) throw new Error("Open Pupler online to refresh this account.")
	// A sync already finishing may have checked for new work before the save.
	void sync().then(async () => {
		const state = await readState()
		if (state && !state.error && nextChange(state)) await sync()
	})
	return saved.value
}

export async function retry() {
	await change(current => {
		for (const op of current.queue) delete op.error
		current.error = ""
	})
	await sync()
}

export async function discard() {
	const clear = () => change(current => { current.queue = []; current.error = "" })
	if (navigator.locks) await navigator.locks.request("pupler-flex-" + key, clear)
	else { await busy; await clear() }
	await refreshSnapshot()
	window.dispatchEvent(new Event("pupler-synced"))
}

export async function start(account, listener) {
	if (!("indexedDB" in window)) return
	key = account || await activeAccount()
	if (!key) return
	notify = listener
	if ("BroadcastChannel" in window) {
		channel = new BroadcastChannel("pupler-flex-device")
		channel.onmessage = async ({ data }) => {
			generation++
			if (data.signedOut || data.key !== key || await activeAccount() !== key) {
				key = null
				notify(null)
			} else notify(await readState())
		}
	}
	const previous = await readState()
	if (previous) notify(previous)
	try {
		const state = await refreshSnapshot(Boolean(account))
		if (state) channel?.postMessage({ key })
	} catch (error) {
		if (!previous) throw error
	}
	const resume = () => { if (!document.hidden) void sync() }
	window.addEventListener("online", resume)
	window.addEventListener("pageshow", resume)
	document.addEventListener("visibilitychange", resume)
	setInterval(resume, 30000)
	await sync()
}
