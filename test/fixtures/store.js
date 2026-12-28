// Real browser storage and transport with controllable failure points.
// Instances share the worker's storage, just as tabs share an origin.
import { createSyncStore, syncTransport } from "/flexscript/libs/monolith/sync-store.js"
import { deviceModel } from "/device-model.js"

function seed(name, state) {
	return new Promise((resolve, reject) => {
		const open = indexedDB.open(name, 1)
		open.onupgradeneeded = () => open.result.createObjectStore("data")
		open.onerror = () => reject(open.error)
		open.onsuccess = () => {
			const tx = open.result.transaction("data", "readwrite")
			const account = state.snapshot.account
			tx.objectStore("data").put(account, "active")
			tx.objectStore("data").put(state, account)
			tx.onabort = () => reject(tx.error)
			tx.oncomplete = () => {
				open.result.close()
				resolve()
			}
		}
	})
}

// Affect only this isolated worker. Let the individual put succeed before
// aborting the surrounding transaction to test the commit boundary.
function abortNextPut() {
	const put = IDBObjectStore.prototype.put
	IDBObjectStore.prototype.put = function (...args) {
		IDBObjectStore.prototype.put = put
		const write = put.apply(this, args)
		write.addEventListener("success", () => this.transaction.abort())
		return write
	}
}

export function storeActions(endpoint) {
	const clients = new Map()
	const retired = new Map()
	const platform = { indexedDB, navigator: { onLine: true } }
	const history = { sent: [], persisted: [], wire: [], statuses: [], locks: [] }
	let drop = false
	let pause, waiting, release, refresh, pair
	const tab = key => clients.get(key)

	function open(key, name, actor) {
		const transport = syncTransport(`${endpoint}/${actor}/`)
		async function request(path, body) {
			if (body) {
				history.sent.push(body)
				history.wire.push(JSON.stringify(body))
				history.persisted.push(JSON.stringify((await tab(key).readState()).queue[0].attempt))
				if (pair) {
					if (history.sent.length === 2) pair.resolve()
					await pair.promise
				}
			}
			const response = await transport(path, body)
			if (body) {
				history.statuses.push(response.results[0].status)
				if (drop) {
					drop = false
					platform.navigator.onLine = false
					throw new TypeError("Reply lost after commit")
				}
			}
			if ((pause === "reply" && body) || (pause === "refresh" && path === "snapshot")) {
				waiting.resolve()
				await release.promise
			}
			return response
		}
		retired.set(key, Promise.withResolvers())
		clients.set(key, createSyncStore({ name, model: deviceModel, request, platform, interval: 0 }))
	}

	return {
		open, seed, abortNextPut,
		broadcast() { platform.BroadcastChannel = BroadcastChannel },
		locks() {
			platform.navigator.locks = {
				request(name, callback) {
					history.locks.push(name)
					return navigator.locks.request(name, callback)
				},
			}
		},
		history: () => history,
		clearHistory() { for (const list of Object.values(history)) list.length = 0 },
		online(value) { platform.navigator.onLine = value },
		dropReply() { drop = true },
		pairSends() { pair = Promise.withResolvers() },
		pause(phase) {
			pause = phase
			waiting = Promise.withResolvers()
			release = Promise.withResolvers()
		},
		held: () => waiting.promise,
		async refreshLater(key) {
			refresh = tab(key).refreshSnapshot()
			await waiting.promise
		},
		async release() {
			pause = null
			release.resolve()
			await refresh
		},
		start: (key, account) => tab(key).start(account, state => {
			if (!state) retired.get(key).resolve(true)
		}),
		waitForLogout: key => Promise.race([
			retired.get(key).promise,
			new Promise(resolve => setTimeout(() => resolve(false), 2000)),
		]),
		call: (key, method, ...args) => tab(key)[method](...args),
		drain: (...keys) => Promise.all(keys.map(key => tab(key).sync())),
		storeView: async key => deviceModel.viewOf(await tab(key).readState()),
	}
}
