import { createSyncStore } from "../../flexscript/libs/monolith/sync-store.js"
import { deviceModel } from "./device-model.js"

// Keep explicitly opened history outside the standard device window.
function snapshotPath(snapshot) {
	const query = new URLSearchParams()
	for (const [name, attr] of [["entries", "data-keep-entry"], ["items", "data-keep-item"]]) {
		const opened = [...document.querySelectorAll("[" + attr + "]")].map(el => Number(el.getAttribute(attr)))
		const history = snapshot?.["kept_" + name] ?? []
		const keep = Array.from(new Set([...opened, ...history])).slice(0, 100)
		if (keep.length) query.set(name, keep.join(","))
	}
	return query.size ? "snapshot?" + query : "snapshot"
}

export const { start, activeAccount, deactivate, readState, refreshSnapshot, sync, save, retry, discard } = createSyncStore({
	name: "pupler-flex",
	model: deviceModel,
	snapshotPath,
	onSynced: () => window.dispatchEvent(new Event("pupler-synced")),
})
