// The server prefixes this file with a revision derived from the shell assets.
const cacheName = "pupler-flex-shell-" + revision
const files = ["/offline", "/style.css", "/favicon.png", "/device.js", "/device-store.js", "/device-model.js"]
self.addEventListener("install", event => event.waitUntil((async () => {
	const cache = await caches.open(cacheName)
	await cache.addAll(files.map(path => new Request(path, { cache: "reload", credentials: "omit" })))
	await self.skipWaiting()
})()))
self.addEventListener("activate", event => event.waitUntil((async () => {
	for (const key of await caches.keys()) {
		if (key.startsWith("pupler-flex-shell-") && key !== cacheName) await caches.delete(key)
	}
	await self.clients.claim()
})()))
self.addEventListener("fetch", event => {
	const { request } = event
	const url = new URL(request.url)
	if (request.method !== "GET" || url.origin !== location.origin) return
	const navigation = request.mode === "navigate"
	const shell = files.includes(url.pathname) && !url.search
	const allowed = /^\/(?:time(?:\/.*)?|time-entries(?:\/.*)?|shoppinglist|shopping-lists?(?:\/.*)?|shopping-list-items(?:\/.*)?)?$/.test(url.pathname)
	if (!shell && (!navigation || !allowed)) return
	event.respondWith((async () => {
		const cache = await caches.open(cacheName)
		if (shell) return await cache.match(url.pathname) || fetch(request)
		try { return await fetch(request) }
		catch { return await cache.match("/offline") || Response.error() }
	})())
})
