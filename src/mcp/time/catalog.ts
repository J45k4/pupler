import { z } from "zod"
import { defaultClientColor } from "../../api/clients"
import { HttpError } from "../../api/core"
import { JobStatus } from "../../api/job-types"
import { defaultProjectColor, mergeProjects } from "../../api/projects"
import { MissingScopeError } from "../../oauth/core"
import { clientSummary, id, page, type Context, type Register } from "./context"

const fields = { name: z.string().trim().min(1).max(300), color: z.string().trim().regex(/^#[0-9a-fA-F]{6}$/).optional() }
const projectFields = { ...fields, client_id: id.nullable().optional() }
const search = {
	...page, query: z.string().trim().max(300).default(""),
	status: z.enum(["active", "archived", "all"]).default("active"),
}
const clientKey = z.object({ client_id: id }).strict()
const projectKey = z.object({ project_id: id }).strict()
const mergeKeys = { source_id: id, target_id: id }
const merge = z.object({ ...mergeKeys, archive_source: z.boolean().optional(), delete_source: z.boolean().default(false) }).strict()

const filters = (input: z.output<z.ZodObject<typeof search>>) => ({
	...(input.query && { name: { contains: input.query } }),
	...(input.before_id && { id: { lt: input.before_id } }),
	...(input.status !== "all" && { archived_at: input.status === "active" ? null : { not: null } }),
})
const next = (rows: { id: number }[], limit: number) => rows.length > limit ? rows[limit - 1]!.id : null
const result = <T extends { id: number }>(row: T, readable: boolean) => readable ? row : { id: row.id, success: true }
const clientInclude = (ctx: Context) => ctx.can("clients:read") ? { client: { select: clientSummary } } : {}

const clientById = async (ctx: Context, clientId: number) => {
	const client = await ctx.tx.client.findUnique({ where: { id: clientId } })
	if (!client) throw new HttpError(404, "Client not found")
	return client
}
const projectById = async (ctx: Context, projectId: number) => {
	const project = await ctx.tx.project.findUnique({ where: { id: projectId }, include: clientInclude(ctx) })
	if (!project) throw new HttpError(404, "Project not found")
	return project
}

const checkClientDelete = async ({ tx }: Context, clientId: number) => {
	if (await tx.project.findFirst({ where: { client_id: clientId }, select: { id: true } })) {
		throw new HttpError(409, "Move the client's projects first, or archive it instead")
	}
	// Clockify stores a target client inside JSON, outside the project foreign key.
	const linked = await tx.$queryRaw`
		SELECT 1 FROM import_schedules WHERE json_extract(params_json, '$.target_client_id') = ${clientId}
		UNION ALL SELECT 1 FROM jobs WHERE status IN (${JobStatus.Pending}, ${JobStatus.Running})
			AND json_extract(params_json, '$.target_client_id') = ${clientId}
		LIMIT 1
	` as unknown[]
	if (linked.length) throw new HttpError(409, "An import depends on this client. Archive it instead.")
}
const checkProjectDelete = async ({ tx }: Context, projectId: number) => {
	const dependency = await tx.project.findFirst({
		where: { id: projectId, OR: [{ time_entries: { some: {} } }, { time_quick_actions: { some: {} } }, { clockify_project_links: { some: {} } }] },
		select: { id: true },
	})
	if (dependency) throw new HttpError(409, "This project is still in use. Archive it instead.")
}

const mergeOptions = (input: z.output<typeof merge>) => {
	if (input.source_id === input.target_id) throw new HttpError(400, "Source and target must differ")
	if (input.archive_source && input.delete_source) throw new HttpError(400, "Choose archive_source or delete_source")
	return { archive: input.archive_source ?? !input.delete_source, remove: input.delete_source }
}

const projectUsage = async (ctx: Context, projectId: number) => {
	const [row] = await ctx.tx.$queryRaw<Array<{ count: bigint; seconds: bigint; latest: string | null }>>`
		SELECT COUNT(*) AS count, strftime('%Y-%m-%dT%H:%M:%fZ', MAX(julianday(started_at))) AS latest,
			COALESCE(SUM(CAST(MAX(0, ROUND((julianday(COALESCE(ended_at, ${ctx.now})) - julianday(started_at)) * 86400000)) / 1000 AS INTEGER)), 0) AS seconds
		FROM time_entries WHERE project_id = ${projectId} AND user_id = ${ctx.userId}
	`
	return { entry_count: Number(row!.count), total_seconds: Number(row!.seconds), latest_started_at: row!.latest }
}

export const registerCatalogTools = (tool: Register) => {
	tool("list_clients", "Search shared clients by name and status. Active by default. Page with next_before_id.", "clients:read", z.object(search).strict(), async (ctx, input) => {
		const rows = await ctx.tx.client.findMany({ where: filters(input), orderBy: { id: "desc" }, take: input.limit + 1 })
		return { clients: rows.slice(0, input.limit), next_before_id: next(rows, input.limit) }
	})
	tool("get_client", "Get a shared client. With projects:read, include a page of its active and archived projects.", "clients:read", clientKey.extend(page), async (ctx, input) => {
		const client = await clientById(ctx, input.client_id)
		if (!ctx.can("projects:read")) return client
		const projects = await ctx.tx.project.findMany({
			where: { client_id: client.id, ...(input.before_id && { id: { lt: input.before_id } }) },
			orderBy: { id: "desc" }, take: input.limit + 1,
		})
		return { ...client, projects: projects.slice(0, input.limit), next_before_id: next(projects, input.limit) }
	})
	tool("create_client", "Create a shared client with an optional #RRGGBB color. Search clients first.", "clients:write", z.object(fields).strict(), async (ctx, input) => {
		const client = await ctx.tx.client.create({ data: { name: input.name, color: input.color ?? defaultClientColor(input.name), created_at: ctx.now, updated_at: ctx.now } })
		return result(client, ctx.can("clients:read"))
	})
	tool("update_client", "Rename or recolor a shared client.", "clients:write", clientKey.extend({ changes: z.object(fields).partial().strict() }), async (ctx, { client_id, changes }) => {
		if (!Object.keys(changes).length) throw new HttpError(400, "Provide changes")
		await clientById(ctx, client_id)
		const client = await ctx.tx.client.update({ where: { id: client_id }, data: { ...changes, updated_at: ctx.now } })
		return result(client, ctx.can("clients:read"))
	})
	for (const archive of [true, false]) {
		tool(archive ? "archive_client" : "restore_client", archive ? "Archive a client without changing its projects." : "Restore an archived client.", "clients:write", clientKey, async (ctx, { client_id }) => {
			const client = await clientById(ctx, client_id)
			const updated = Boolean(client.archived_at) === archive ? client : await ctx.tx.client.update({ where: { id: client_id }, data: { archived_at: archive ? ctx.now : null, updated_at: ctx.now } })
			return result(updated, ctx.can("clients:read"))
		})
	}
	tool("delete_client", "Permanently delete an unused client. Linked projects or imports block deletion. Prefer archiving.", "clients:write", clientKey, async (ctx, { client_id }) => {
		await clientById(ctx, client_id)
		await checkClientDelete(ctx, client_id)
		await ctx.tx.client.delete({ where: { id: client_id } })
		return { id: client_id, deleted: true }
	}, true)
	tool("merge_clients", "Move all projects to the target client. Archive the source by default, keep it with archive_source=false or remove it with delete_source=true.", ["clients:write", "projects:write"], merge, async (ctx, input) => {
		const { archive, remove } = mergeOptions(input)
		const source = await clientById(ctx, input.source_id)
		const target = await clientById(ctx, input.target_id)
		if (target.archived_at) throw new HttpError(409, "Restore the target client first")
		const moved = await ctx.tx.project.updateMany({ where: { client_id: source.id }, data: { client_id: target.id, updated_at: ctx.now } })
		await ctx.tx.client.update({ where: { id: target.id }, data: { updated_at: ctx.now } })
		if (remove) {
			await checkClientDelete(ctx, source.id)
			await ctx.tx.client.delete({ where: { id: source.id } })
		} else if (archive && !source.archived_at) {
			await ctx.tx.client.update({ where: { id: source.id }, data: { archived_at: ctx.now, updated_at: ctx.now } })
		}
		return { source_id: source.id, target_id: target.id, source_deleted: remove, source_archived: archive, ...(ctx.can("projects:read") && { moved_project_count: moved.count }) }
	}, true)

	tool("list_projects", "Search shared projects by name, status or client_id (null for no client). Active by default. Page with next_before_id.", "projects:read", z.object({ ...search, client_id: id.nullable().optional() }).strict(), async (ctx, input) => {
		const rows = await ctx.tx.project.findMany({
			where: { ...filters(input), client_id: input.client_id }, include: clientInclude(ctx),
			orderBy: { id: "desc" }, take: input.limit + 1,
		})
		return { projects: rows.slice(0, input.limit), next_before_id: next(rows, input.limit) }
	})
	tool("get_project", "Get a project, its client with clients:read, and your own usage with time:read.", "projects:read", projectKey, async (ctx, { project_id }) => {
		const project = await projectById(ctx, project_id)
		return { ...project, ...(ctx.can("time:read") && { usage: await projectUsage(ctx, project.id) }) }
	})
	tool("create_project", "Create a shared project with an optional client and #RRGGBB color. Search projects first.", "projects:write", z.object(projectFields).strict(), async (ctx, input) => {
		if (input.client_id) await clientById(ctx, input.client_id)
		const project = await ctx.tx.project.create({
			data: { name: input.name, color: input.color ?? defaultProjectColor(input.name), client_id: input.client_id ?? null, created_at: ctx.now, updated_at: ctx.now },
			include: clientInclude(ctx),
		})
		return result(project, ctx.can("projects:read"))
	})
	tool("update_project", "Rename, recolor or assign a project. Set client_id to null to detach it.", "projects:write", projectKey.extend({ changes: z.object(projectFields).partial().strict() }), async (ctx, { project_id, changes }) => {
		if (!Object.keys(changes).length) throw new HttpError(400, "Provide changes")
		await projectById(ctx, project_id)
		if (changes.client_id) await clientById(ctx, changes.client_id)
		const project = await ctx.tx.project.update({ where: { id: project_id }, data: { ...changes, updated_at: ctx.now }, include: clientInclude(ctx) })
		return result(project, ctx.can("projects:read"))
	})
	for (const archive of [true, false]) {
		tool(archive ? "archive_project" : "restore_project", archive ? "Archive a project and keep all recorded time." : "Restore an archived project.", "projects:write", projectKey, async (ctx, { project_id }) => {
			const project = await projectById(ctx, project_id)
			const updated = Boolean(project.archived_at) === archive ? project : await ctx.tx.project.update({ where: { id: project_id }, data: { archived_at: archive ? ctx.now : null, updated_at: ctx.now }, include: clientInclude(ctx) })
			return result(updated, ctx.can("projects:read"))
		})
	}
	tool("delete_project", "Permanently delete an unused project. Recorded time, shortcuts and imports block deletion. Prefer archiving.", "projects:write", projectKey, async (ctx, { project_id }) => {
		await projectById(ctx, project_id)
		await checkProjectDelete(ctx, project_id)
		await ctx.tx.project.delete({ where: { id: project_id } })
		return { id: project_id, deleted: true }
	}, true)
	tool("preview_project_merge", "Preview moving entries from source to target, including running timers. Counts cover only authorized time. Use time:read_all for the full team.", ["projects:read", "time:read"], z.object(mergeKeys).strict(), async (ctx, { source_id, target_id }) => {
		if (source_id === target_id) throw new HttpError(400, "Source and target must differ")
		const source = await projectById(ctx, source_id)
		const target = await projectById(ctx, target_id)
		const all = ctx.can("time:read_all")
		const where = { project_id: source_id, ...(all ? {} : { user_id: ctx.userId }) }
		const count = await ctx.tx.timeEntry.count({ where })
		const running = await ctx.tx.timeEntry.count({ where: { ...where, ended_at: null } })
		return { source, target, time_entry_count: count, running_count: running, includes_all_users: all, target_archived: Boolean(target.archived_at) }
	})
	tool("merge_projects", "Move all time entries to the target. Other users' or unassigned entries require time:write_all. Archive source by default, keep with archive_source=false or remove with delete_source=true. Preview first.", ["projects:write", "time:write"], merge, async (ctx, input) => {
		const { archive, remove } = mergeOptions(input)
		const target = await projectById(ctx, input.target_id)
		if (target.archived_at) throw new HttpError(409, "Restore the target project first")
		if (!ctx.can("time:write_all") && await ctx.tx.timeEntry.findFirst({
			where: { project_id: input.source_id, OR: [{ user_id: null }, { user_id: { not: ctx.userId } }] }, select: { id: true },
		})) throw new MissingScopeError("time:write_all")
		// Defer removal until after moving entries so the dependency check still protects shortcuts and imports.
		const merged = await mergeProjects(ctx.tx, target.id, input.source_id, archive, false)
		if (remove) {
			await checkProjectDelete(ctx, input.source_id)
			await ctx.tx.project.delete({ where: { id: input.source_id } })
		}
		const showCount = ctx.can("time:read_all") || (!ctx.can("time:write_all") && ctx.can("time:read"))
		return { source_id: input.source_id, target_id: target.id, source_deleted: remove, source_archived: archive, ...(showCount && { moved_time_entry_count: merged.moved_time_entry_count }) }
	}, true)
}
