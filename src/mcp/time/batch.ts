import { z } from "zod"
import { HttpError } from "../../api/core"
import { checkVersion, description, id, ownerField, ownerOf, timestamp, utc, type Context, type Register } from "./context"
import { canRead, changes, editEntry, entryById, entryKey, entryResult, insertEntry, version } from "./entry-data"

const requireDistinct = (ids: number[]) => {
	if (new Set(ids).size !== ids.length) throw new HttpError(400, "Provide each entry ID only once")
}

const checkImportLinks = async (ctx: Context, ids: number[]) => {
	if (await ctx.tx.clockifyTimeEntryLink.findFirst({ where: { time_entry_id: { in: ids } }, select: { id: true } })) {
		throw new HttpError(409, "Cannot split or combine entries linked to Clockify")
	}
}

export const registerBatchTools = (tool: Register) => {
	tool("split_time_entry", "Split a finished time entry at an interior timestamp. The first part retains the ID. Both parts keep the same project and description.", "time:write", z.object({
		...entryKey, ...version, split_at: timestamp,
	}).strict(), async (ctx, input) => {
		const owner = ownerOf(ctx, input.user_id, true)
		const entry = await entryById(ctx, owner, input.entry_id)
		checkVersion(entry, input.expected_updated_at)
		const split = utc(input.split_at)
		if (!entry.ended_at || Date.parse(split) <= Date.parse(entry.started_at) || Date.parse(split) >= Date.parse(entry.ended_at)) {
			throw new HttpError(400, "Split time must be strictly inside a finished entry")
		}
		await checkImportLinks(ctx, [entry.id])
		const first = await editEntry(ctx, entry, { ended_at: split })
		const second = await insertEntry(ctx, owner, entry, split, entry.ended_at)
		return { entries: [entryResult(ctx, first), entryResult(ctx, second)] }
	}, true)
	tool("merge_time_entries", "Combine 2–100 touching or overlapping finished entries for the same project and user. Keeps the earliest ID and removes the rest. Provide description if the descriptions differ.", "time:write", z.object({
		...ownerField, entry_ids: z.array(id).min(2).max(100), description: description.optional(),
	}).strict(), async (ctx, input) => {
		const owner = ownerOf(ctx, input.user_id, true)
		requireDistinct(input.entry_ids)
		const rows = await ctx.tx.timeEntry.findMany({ where: { user_id: owner, id: { in: input.entry_ids } } })
		if (rows.length !== input.entry_ids.length) throw new HttpError(404, "Time entry not found")
		rows.sort((a, b) => Date.parse(a.started_at) - Date.parse(b.started_at) || a.id - b.id)
		const first = rows[0]!
		let end = Date.parse(first.started_at)
		for (const row of rows) {
			if (!row.ended_at || row.project_id !== first.project_id || Date.parse(row.started_at) > end) {
				throw new HttpError(400, "Choose finished entries for one project without gaps")
			}
			if (input.description === undefined && row.description !== first.description) throw new HttpError(400, "Provide a description for the combined entry")
			end = Math.max(end, Date.parse(row.ended_at))
		}
		await checkImportLinks(ctx, input.entry_ids)
		const combined = await editEntry(ctx, first, { ended_at: new Date(end).toISOString(), description: input.description })
		const removed = rows.slice(1).map(row => row.id)
		await ctx.tx.timeEntry.deleteMany({ where: { user_id: owner, id: { in: removed } } })
		return { ...entryResult(ctx, combined), removed_entry_ids: removed }
	}, true)
	tool("bulk_update_time_entries", "Edit up to 100 entries of one user atomically. Provide entry_ids and shared changes, or an updates array with a separate changes object for each entry.", "time:write", z.object({
		...ownerField, entry_ids: z.array(id).min(1).max(100).optional(), changes: changes.optional(),
		updates: z.array(z.object({ entry_id: id, changes, ...version }).strict()).min(1).max(100).optional(),
	}).strict(), async (ctx, input) => {
		const owner = ownerOf(ctx, input.user_id, true)
		let edits = input.updates
		if (!edits && input.entry_ids && input.changes) {
			const shared = input.changes
			edits = input.entry_ids.map(entry_id => ({ entry_id, changes: shared }))
		} else if (!edits || input.changes || input.entry_ids) {
			throw new HttpError(400, "Provide updates or both entry_ids and changes")
		}
		const ids = edits.map(edit => edit.entry_id)
		requireDistinct(ids)
		const rows = await ctx.tx.timeEntry.findMany({ where: { user_id: owner, id: { in: ids } } })
		if (rows.length !== ids.length) throw new HttpError(404, "Time entry not found")
		const byId = new Map(rows.map(row => [row.id, row]))
		const entries = []
		for (const edit of edits) {
			const row = byId.get(edit.entry_id)!
			entries.push(entryResult(ctx, await editEntry(ctx, row, edit.changes, edit.expected_updated_at)))
		}
		return { updated_count: edits.length, ...(canRead(ctx, owner) && { entries }) }
	}, true)
}
