import { createSyncStore, syncTransport } from "../../flexscript/libs/monolith/sync-store.js"
import { accessUpdate, deviceModel } from "./device-model.js"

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

const request = syncTransport()
const store = createSyncStore({
	name: "pupler-flex",
	model: deviceModel,
	request,
	snapshotPath,
	onSynced: () => window.dispatchEvent(new Event("pupler-synced")),
})

export const { start, activeAccount, deactivate, readState, sync, save, retry, discard } = store

export async function refreshSnapshot(expectedAccess) {
	if (!navigator.onLine) return
	const before = await readState()
	if (!before?.queue.length) return store.refreshSnapshot()
	if (expectedAccess && before.snapshot.access_revision === expectedAccess) return
	const snapshot = await request(snapshotPath(before.snapshot))
	if (snapshot.account === before.snapshot.account && snapshot.access_revision !== before.snapshot.access_revision) {
		await save(accessUpdate, null, { snapshot, revision: before.revision })
	}
}
