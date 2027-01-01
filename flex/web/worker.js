// The server embeds Monolith's worker and a revision of all public assets.
monoSyncShell({
	name: "pupler-flex",
	revision,
	files: [
		"/offline", "/style.css", "/favicon.png", "/device.js", "/offline/device-store.js", "/offline/device-model.js", "/offline/timer-picker.js",
		"/flexscript/libs/monolith/sync.js", "/flexscript/libs/monolith/sync-store.js", "/flexscript/libs/monolith/sync-decisions.js",
	],
	fallback: "/offline",
	navigate: url => /^\/(?:time(?:\/.*)?|time-entries(?:\/.*)?|shoppinglist|shopping-lists?(?:\/.*)?|shopping-list-items(?:\/.*)?)?$/.test(url.pathname),
})
