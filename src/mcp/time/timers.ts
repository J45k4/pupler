import { z } from "zod"
import { HttpError } from "../../api/core"
import { checkVersion, id, ownerField, ownerOf, timestamp, utc, type Context, type Owner, type Register } from "./context"
import { canRead, editEntry, entryById, entryKey, entryResult, includeEntry, insertEntry, version, work } from "./entry-data"

const start = { ...ownerField, ...work, started_at: timestamp.optional() }
const current = { ...ownerField, ...version, entry_id: id.optional().describe("Expected running timer ID. Supply it to avoid stopping a different timer.") }

const running = (ctx: Context, owner: Owner) => ctx.tx.timeEntry.findFirst({
	where: { user_id: owner, ended_at: null }, orderBy: [{ started_at: "desc" }, { id: "desc" }], include: includeEntry(ctx),
})
const requireIdle = async (ctx: Context, owner: Owner) => {
	if (await running(ctx, owner)) throw new HttpError(409, "A timer is already running. Stop it or use switch_timer.")
}

const finish = async (ctx: Context, owner: Owner, input: { entry_id?: number; expected_updated_at?: string }, end?: string, projectId?: number) => {
	const entry = await running(ctx, owner)
	if (!entry) throw new HttpError(404, "No running timer")
	if (input.entry_id !== undefined && input.entry_id !== entry.id) throw new HttpError(409, "The running timer has changed")
	if (entry.project_id && projectId && entry.project_id !== projectId) throw new HttpError(400, "The timer already has a project. Use update_time_entry to reassign it.")
	const ended_at = end ? utc(end) : ctx.now
	return editEntry(ctx, entry, { ended_at, project_id: projectId ?? entry.project_id }, input.expected_updated_at)
}

export const registerTimers = (tool: Register) => {
	tool("get_running_timer", "Get the current timer including elapsed seconds, or null if idle. Defaults to your own timer.", "time:read", z.object(ownerField).strict(), async (ctx, input) => {
		const entry = await running(ctx, ownerOf(ctx, input.user_id))
		return { running: entry ? entryResult(ctx, entry) : null, as_of: ctx.now }
	})
	tool("start_timer", "Start a timer now or at started_at. A project can be assigned later. If one is already running, use switch_timer explicitly.", "time:write", z.object(start).strict(), async (ctx, input) => {
		const owner = ownerOf(ctx, input.user_id, true)
		await requireIdle(ctx, owner)
		return entryResult(ctx, await insertEntry(ctx, owner, input, input.started_at ? utc(input.started_at) : ctx.now, null))
	})
	tool("stop_timer", "Stop the running timer at ended_at or now. Supply project_id if it has no project.", "time:write", z.object({ ...current, project_id: id.optional(), ended_at: timestamp.optional() }).strict(), async (ctx, input) => {
		const owner = ownerOf(ctx, input.user_id, true)
		return entryResult(ctx, await finish(ctx, owner, input, input.ended_at, input.project_id))
	})
	tool("switch_timer", "Stop the current timer and start another at the same instant, atomically. Use previous_project_id if the old timer has no project. project_id is for the new timer.", "time:write", z.object({
		...current, ...start, previous_project_id: id.optional(),
	}).strict(), async (ctx, input) => {
		const owner = ownerOf(ctx, input.user_id, true)
		const stopped = await finish(ctx, owner, input, input.started_at, input.previous_project_id)
		const next = await insertEntry(ctx, owner, input, stopped.ended_at!, null)
		if (!canRead(ctx, owner)) return { id: next.id, success: true }
		return { stopped: entryResult(ctx, stopped), running: entryResult(ctx, next) }
	})
	tool("restart_timer", "Start a new timer using the project and description of a finished entry. The original entry is unchanged. Requires an idle timer.", "time:write", z.object({
		...entryKey, started_at: timestamp.optional(),
	}).strict(), async (ctx, input) => {
		const owner = ownerOf(ctx, input.user_id, true)
		const entry = await entryById(ctx, owner, input.entry_id)
		await requireIdle(ctx, owner)
		return entryResult(ctx, await insertEntry(ctx, owner, entry, input.started_at ? utc(input.started_at) : ctx.now, null))
	})
}
