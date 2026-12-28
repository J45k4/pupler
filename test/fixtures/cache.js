// Run the packaged worker against an isolated cache and a disconnected
// network. The native driver verifies each requested asset on the server.
import install from "/shell.js"

const handlers = new Map()
const requests = []
const removed = []
const cache = {
	addAll(batch) {
		for (const { url, redirect, credentials, cache } of batch) {
			const { origin, pathname } = new URL(url)
			requests.push({ origin, pathname, redirect, credentials, cache })
		}
	},
	match: path => requests.some(request => request.pathname === path) ? path : undefined,
}

export async function activate() {
	let active
	install({
		location,
		addEventListener: (name, handler) => handlers.set(name, handler),
		skipWaiting() {},
		clients: { claim() {} },
		caches: {
			open(key) {
				active = key
				return cache
			},
			keys: () => [active, "pupler-flex-shell-old", "another-app-shell-test"],
			delete: key => removed.push(key),
		},
		fetch: async () => { throw new TypeError("Disconnected") },
	}, Request)
	for (const name of ["install", "activate"]) {
		let pending
		handlers.get(name)({ waitUntil(task) { pending = task } })
		await pending
	}
	return { requests, removed }
}

export function dispatch(path, mode = "navigate", method = "GET") {
	let response
	const request = { url: new URL(path, location.origin).href, mode, method }
	handlers.get("fetch")({ request, respondWith(value) { response = value } })
	return response
}
