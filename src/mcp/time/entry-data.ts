import { z } from "zod"
import { HttpError } from "../../api/core"
import { assertChronologicalRange, assertProjectBeforeStop, normalizeDescription } from "../../api/time-entries"
import type { TimeEntry } from "../../generated/prisma/client"
import { checkVersion, clientSummary, description, id, ownerField, projectSummary, requireProject, timestamp, utc, type Context, type Owner } from "./context"

export const entryKey = { ...ownerField, entry_id: id }
export const version = { expected_updated_at: timestamp.optional().describe("Reject the edit if the entry has changed since this timestamp.") }
export const work = { project_id: id.nullable().optional(), description: description.optional() }
export const duration = z.number().int().positive().max(315_576_000).describe("Duration in seconds from started_at, instead of ended_at.")
export const changes = z.object({
	...work, started_at: timestamp.optional(), ended_at: timestamp.optional(), duration_seconds: duration.optional(),
}).strict()

export const includeEntry = (ctx: Context) => ctx.can("projects:read")
	? { project: { select: { ...projectSummary, ...(ctx.can("clients:read") && { client: { select: clientSummary } }) } } }
	: {}

export const entryById = async (ctx: Context, owner: Owner, entryId: number) => {
	const row = await ctx.tx.timeEntry.findFirst({ where: { user_id: owner, id: entryId }, include: includeEntry(ctx) })
	if (!row) throw new HttpError(404, "Time entry not found")
	return row
}

export const canRead = (ctx: Context, owner: Owner) => ctx.can(owner === ctx.userId ? "time:read" : "time:read_all")
export const entryResult = (ctx: Context, row: TimeEntry) => {
	if (!canRead(ctx, row.user_id)) return { id: row.id, success: true }
	const seconds = Math.floor((Date.parse(row.ended_at ?? ctx.now) - Date.parse(row.started_at)) / 1000)
	return { ...row, running: row.ended_at === null, duration_seconds: Math.max(0, seconds) }
}

export const endTime = (start: string, input: { ended_at?: string; duration_seconds?: number }) => {
	if (input.ended_at && input.duration_seconds !== undefined) throw new HttpError(400, "Provide ended_at or duration_seconds, not both")
	if (input.duration_seconds !== undefined) {
		const end = new Date(Date.parse(start) + input.duration_seconds * 1000)
		if (end.getUTCFullYear() > 9999) throw new HttpError(400, "End time is outside the supported range")
		return end.toISOString()
	}
	return input.ended_at ? utc(input.ended_at) : undefined
}

export const insertEntry = async (ctx: Context, owner: Owner, input: { project_id?: number | null; description?: string | null }, startedAt: string, endedAt: string | null) => {
	assertChronologicalRange(startedAt, endedAt)
	if (endedAt !== null) assertProjectBeforeStop(input.project_id)
	await requireProject(ctx, input.project_id, endedAt === null)
	if (owner !== null && owner !== ctx.userId && !await ctx.tx.user.findUnique({ where: { id: owner }, select: { id: true } })) throw new HttpError(404, "User not found")
	return ctx.tx.timeEntry.create({
		data: {
			user_id: owner, project_id: input.project_id ?? null, description: normalizeDescription(input.description ?? null),
			started_at: startedAt, ended_at: endedAt, created_at: ctx.now, updated_at: ctx.now,
		}, include: includeEntry(ctx),
	})
}

export const editEntry = async (ctx: Context, entry: TimeEntry, input: z.output<typeof changes>, expected?: string) => {
	checkVersion(entry, expected)
	if (!Object.keys(input).length) throw new HttpError(400, "Provide changes")
	const startedAt = input.started_at ? utc(input.started_at) : entry.started_at
	const endedAt = endTime(startedAt, input) ?? entry.ended_at
	const projectId = input.project_id === undefined ? entry.project_id : input.project_id
	assertChronologicalRange(startedAt, endedAt)
	if (endedAt !== null) assertProjectBeforeStop(projectId)
	if (projectId !== entry.project_id) await requireProject(ctx, projectId, endedAt === null)
	// Even two writes in the same millisecond must have different versions.
	const updatedAt = Date.parse(ctx.now) > Date.parse(entry.updated_at) ? ctx.now : new Date(Date.parse(entry.updated_at) + 1).toISOString()
	return ctx.tx.timeEntry.update({
		where: { id: entry.id },
		data: {
			project_id: projectId, started_at: startedAt, ended_at: endedAt, updated_at: updatedAt,
			...(input.description !== undefined && { description: normalizeDescription(input.description) }),
		}, include: includeEntry(ctx),
	})
}
