import { afterEach, expect, test } from "bun:test"
import { mkdtempSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { openDatabase, closeDatabase } from "../src/api/core"
import { applyTestSchema } from "./support/test-db"
import { fetchTimePage, fetchTimeDescriptions, fetchTimeHistory } from "../src/api/time-page"

let db: ReturnType<typeof openDatabase>
let directory: string
const url = (query = "") => new URL(`http://localhost/api/time-entries?${query}`)
afterEach(async () => {
	if (db) await closeDatabase(db)
	if (directory) rmSync(directory, { recursive: true, force: true })
})
const setup = async () => {
	directory = mkdtempSync(join(tmpdir(), "pupler-page-"))
	const path = join(directory, "test.sqlite")
	applyTestSchema(path)
	db = openDatabase(path, join(directory, "files"))
	const timestamps = { created_at: "2026-09-01T00:00:00.000Z", updated_at: "2026-09-01T00:00:00.000Z" }
	const user = await db.client.user.create({ data: { name: "Owner", ...timestamps } })
	const other = await db.client.user.create({ data: { name: "Other", ...timestamps } })
	const project = await db.client.project.create({ data: { name: "Project", color: "#123456", ...timestamps } })
	await db.client.timeEntry.createMany({ data: Array.from({ length: 123 }, (_, index) => ({
		...timestamps, user_id: user.id, project_id: project.id, description: index < 60 ? "Older repeated work" : `Task ${index}`,
		started_at: new Date(Date.UTC(2026, 8, 1, index)).toISOString(), ended_at: new Date(Date.UTC(2026, 8, 1, index + 1)).toISOString(),
	})) })
	const running = await db.client.timeEntry.create({ data: { ...timestamps, user_id: user.id, project_id: project.id, description: "Running", started_at: timestamps.created_at } })
	await db.client.timeEntry.create({ data: { ...timestamps, user_id: other.id, project_id: project.id, description: "Private", started_at: timestamps.created_at, ended_at: timestamps.created_at } })
	return { user, other, project, running }
}

test("timer history returns independent pages of at most 50 and keeps the running timer separate", async () => {
	const { user, running } = await setup()
	const first = await fetchTimePage(db, user, url(), {})
	const second = await fetchTimePage(db, user, url("offset=50"), {})
	const last = await fetchTimePage(db, user, url("offset=100"), {})
	expect([first.entries.length, second.entries.length, last.entries.length]).toEqual([50, 50, 23])
	expect(first.total).toBe(123)
	expect(new Set([...first.entries, ...second.entries, ...last.entries].map(entry => entry.id)).size).toBe(123)
	for (const page of [first, second, last]) expect(page.running?.id).toBe(running.id)
	expect(first.entries.every(entry => entry.ended_at !== null)).toBe(true)
	expect((await fetchTimePage(db, user, url("offset=500"), {})).offset).toBe(100)
})

test("history cursors use actual instants and ID ties without skipping rows after concurrent insertions and deletions", async () => {
	const { user, other, running } = await setup()
	const stamps = { created_at: running.created_at, updated_at: running.updated_at, project_id: running.project_id, user_id: user.id, ended_at: "2026-09-20T00:00:00Z" }
	const tied = await db.client.timeEntry.create({ data: { ...stamps, started_at: "2026-09-04T03:00:00+02:00" } })
	const first = await fetchTimePage(db, user, url("view=timer"), {})
	const expectedSecond = await fetchTimePage(db, user, url("view=timer&offset=50"), {})
	expect(first.entries.at(-1)?.id).toBe(tied.id)
	expect(first.next_cursor).not.toBeNull()
	await db.client.timeEntry.delete({ where: { id: tied.id } })
	await db.client.timeEntry.create({ data: { ...stamps, started_at: "2026-09-19T23:00:00Z" } })
	const second = await fetchTimeHistory(db, user, url(`view=history&cursor=${first.next_cursor}`), {})
	expect(second.entries.map(entry => entry.id)).toEqual(expectedSecond.entries.map(entry => entry.id))
	await expect(fetchTimeHistory(db, user, url("view=history&cursor=invalid"), {})).rejects.toMatchObject({ status: 400 })
	await expect(fetchTimeHistory(db, user, url(`view=history&user_id=${other.id}`), {})).rejects.toMatchObject({ status: 403 })
})

test("the year range is scoped to completed history and an exclusive date cutoff jumps directly to older entries", async () => {
	const { user, other, running } = await setup()
	const stamps = { created_at: running.created_at, updated_at: running.updated_at, project_id: running.project_id, ended_at: "2026-01-02T00:00:00Z" }
	const prior = await db.client.timeEntry.create({ data: { ...stamps, user_id: user.id, started_at: "2026-01-01T01:00:00+02:00" } })
	await db.client.timeEntry.create({ data: { ...stamps, user_id: other.id, started_at: "2023-06-01T00:00:00Z" } })
	const page = await fetchTimePage(db, user, url("view=timer"), {})
	expect(page.history_years.map(year => year.first.slice(0, 4))).toEqual(["2025", "2026"])
	const older = await fetchTimeHistory(db, user, url("view=history&before=2026-01-01T00:00:00.000Z"), {})
	expect(older.entries.map(entry => entry.id)).toEqual([prior.id])
	expect(older.next_cursor).toBeNull()
})

test("full-history summaries and suggestions are scoped to the owner independently of the loaded page", async () => {
	const { user, project } = await setup()
	const page = await fetchTimePage(db, user, url(), {})
	expect(page.entries.some(entry => entry.description === "Older repeated work")).toBe(false)
	expect(page.quick_actions[0]?.description).toBe("Older repeated work")
	expect(page.quick_actions[0]?.entry_count).toBe(60)
	expect(page.quick_actions[0]?.total_seconds).toBe(60 * 3600)
	expect(page.project_usage[0]?.entry_count).toBe(124)
	const descriptions = await fetchTimeDescriptions(db, user, url(`project_id=${project.id}&q=older`))
	expect(descriptions.map(value => [value.text, value.count])).toEqual([["Older repeated work", 60]])
	expect((await fetchTimeDescriptions(db, user, url(`project_id=${project.id}`))).length).toBe(12)
	expect(await fetchTimeDescriptions(db, user, url(`project_id=${project.id}&q=private`))).toEqual([])
})

test("pagination rejects invalid offsets and access to another owner's entries", async () => {
	const { user, other } = await setup()
	for (const offset of ["-1", "1.5", "no", "9007199254740992"]) {
		await expect(fetchTimePage(db, user, url(`offset=${offset}`), {})).rejects.toMatchObject({ status: 400 })
	}
	await expect(fetchTimePage(db, user, url(`user_id=${other.id}`), {})).rejects.toMatchObject({ status: 403 })
	await expect(fetchTimeDescriptions(db, user, url(`user_id=${other.id}&project_id=1`))).rejects.toMatchObject({ status: 403 })
})

test("previous end is scoped to the running timer's owner even in an admin's combined history", async () => {
	const { user, other, project, running } = await setup()
	const stamps = { created_at: running.created_at, updated_at: running.updated_at, project_id: project.id }
	await db.client.timeEntry.update({ where: { id: running.id }, data: { started_at: "2026-09-10T10:00:00Z" } })
	await db.client.timeEntry.create({ data: { ...stamps, user_id: user.id, started_at: "2026-09-10T10:00:00+03:00", ended_at: "2026-09-10T11:00:00+03:00" } })
	const previous = await db.client.timeEntry.create({ data: { ...stamps, user_id: user.id, started_at: "2026-09-10T08:00:00Z", ended_at: "2026-09-10T09:00:45.123Z" } })
	await db.client.timeEntry.create({ data: { ...stamps, user_id: other.id, started_at: "2026-09-11T08:00:00Z", ended_at: "2026-09-11T09:00:00Z" } })
	for (const query of ["", "offset=50"]) {
		const page = await fetchTimePage(db, { ...user, is_admin: true }, url(query), {})
		expect(page.running?.id).toBe(running.id)
		expect(page.previous_ended_at).toBe(previous.ended_at)
	}
	expect((await fetchTimePage(db, user, url(), {})).previous_ended_at).toBe(previous.ended_at)

	await db.client.timeEntry.create({ data: { ...stamps, user_id: null, started_at: "2026-09-12T12:00:00Z", ended_at: null } })
	await db.client.timeEntry.create({ data: { ...stamps, user_id: null, started_at: "2026-09-12T10:00:00Z", ended_at: "2026-09-12T11:00:00Z" } })
	const legacy = await fetchTimePage(db, { ...user, is_admin: true }, url(), {})
	expect(legacy.running?.user_id).toBeNull()
	expect(legacy.previous_ended_at).toBe("2026-09-12T11:00:00Z")
})
