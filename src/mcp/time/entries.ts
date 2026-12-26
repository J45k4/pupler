import { z } from "zod"
import { HttpError } from "../../api/core"
import { Prisma } from "../../generated/prisma/client"
import { audience, checkVersion, description, id, ownerField, ownerOf, page, projectFilters, timestamp, utc, type Register } from "./context"
import { changes, duration, editEntry, endTime, entryById, entryKey, entryResult, includeEntry, insertEntry, version } from "./entry-data"
import { entryFilter } from "./entry-filter"
import { entryWindow, periodFields, timezone } from "./periods"
import { registerBatchTools } from "./batch"
import { registerTimers } from "./timers"

export const registerEntryTools = (tool: Register) => {
	registerTimers(tool)
	registerBatchTools(tool)

	tool("list_time_entries", "Search entries by description, project, client, running status and overlapping [from, to) range. Use dates with timezone, ISO timestamps or a calendar preset. Defaults to all entries. Newest IDs first. Pass next_before_id as before_id.", "time:read", z.object({
		...page, ...audience, ...projectFilters, query: z.string().trim().max(300).optional(), running: z.boolean().optional(),
		...periodFields, timezone,
	}).strict(), async (ctx, input) => {
		const { from, to } = entryWindow(input, input.timezone, ctx.now)
		const conditions = [entryFilter(ctx, input)]
		if (input.before_id) conditions.push(Prisma.sql`e.id < ${input.before_id}`)
		if (input.query) conditions.push(Prisma.sql`INSTR(LOWER(e.description), LOWER(${input.query})) > 0`)
		if (input.running !== undefined) conditions.push(input.running ? Prisma.sql`e.ended_at IS NULL` : Prisma.sql`e.ended_at IS NOT NULL`)
		if (from) conditions.push(Prisma.sql`julianday(COALESCE(e.ended_at, ${ctx.now})) > julianday(${from})`)
		if (to) conditions.push(Prisma.sql`julianday(e.started_at) < julianday(${to})`)
		const rows = await ctx.tx.$queryRaw<Array<{ id: bigint }>>`
			SELECT e.id FROM time_entries e LEFT JOIN projects p ON p.id = e.project_id
			WHERE ${Prisma.join(conditions, " AND ")} ORDER BY e.id DESC LIMIT ${input.limit + 1}
		`
		const ids = rows.slice(0, input.limit).map(row => Number(row.id))
		const entries = await ctx.tx.timeEntry.findMany({ where: { id: { in: ids } }, orderBy: { id: "desc" }, include: includeEntry(ctx) })
		return { entries: entries.map(entry => entryResult(ctx, entry)), next_before_id: rows.length > input.limit ? ids.at(-1) : null }
	})
	tool("get_time_entry", "Get one time entry with duration and permitted project and client details.", "time:read", z.object(entryKey).strict(), async (ctx, input) => {
		return entryResult(ctx, await entryById(ctx, ownerOf(ctx, input.user_id), input.entry_id))
	})
	tool("create_time_entry", "Log completed work with a project, start time and either ended_at or duration_seconds. Use start_timer for ongoing work.", "time:write", z.object({
		...ownerField, project_id: id, description: description.optional(), started_at: timestamp, ended_at: timestamp.optional(), duration_seconds: duration.optional(),
	}).strict(), async (ctx, input) => {
		const owner = ownerOf(ctx, input.user_id, true)
		const start = utc(input.started_at)
		const end = endTime(start, input)
		if (!end) throw new HttpError(400, "Provide ended_at or duration_seconds")
		return entryResult(ctx, await insertEntry(ctx, owner, input, start, end))
	})
	tool("update_time_entry", "Edit a running or finished entry. Set description to null to clear it. Duration is measured from the resulting start time.", "time:write", z.object({
		...entryKey, ...version, changes,
	}).strict(), async (ctx, input) => {
		const entry = await entryById(ctx, ownerOf(ctx, input.user_id, true), input.entry_id)
		return entryResult(ctx, await editEntry(ctx, entry, input.changes, input.expected_updated_at))
	})
	tool("delete_time_entry", "Permanently remove a time entry, including a running timer. Stop it instead to keep tracked time.", "time:write", z.object({
		...entryKey, ...version,
	}).strict(), async (ctx, input) => {
		const entry = await entryById(ctx, ownerOf(ctx, input.user_id, true), input.entry_id)
		checkVersion(entry, input.expected_updated_at)
		await ctx.tx.timeEntry.delete({ where: { id: entry.id } })
		return { id: entry.id, deleted: true }
	}, true)
}
