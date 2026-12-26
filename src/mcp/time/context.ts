import { z } from "zod"
import { HttpError } from "../../api/core"
import type { Prisma } from "../../generated/prisma/client"
import { MissingScopeError, type Scope } from "../../oauth/core"
import { idSchema } from "../receipts"

export type Context = {
	tx: Prisma.TransactionClient
	userId: number
	now: string
	can: (scope: Scope) => boolean
}

export type Register = <S extends z.ZodType>(
	name: string, description: string, scopes: Scope | Scope[], schema: S,
	handler: (context: Context, input: z.output<S>) => Promise<unknown>, destructive?: boolean,
) => void

export const id = idSchema.max(2_147_483_647)
export const page = { limit: z.number().int().min(1).max(100).default(30), before_id: id.optional() }
export const timestamp = z.iso.datetime({ offset: true }).refine(value => {
	const year = new Date(value).getUTCFullYear()
	return year >= 1 && year <= 9999
}, "Use an ISO timestamp with an offset and a supported year")
export const description = z.string().trim().max(2000).nullable()
export const ownerField = { user_id: id.nullable().optional().describe("Defaults to you. Other users or null (unassigned) require administrator time access.") }
export const audience = { ...ownerField, all_users: z.boolean().optional().describe("Include all users and unassigned entries. Requires time:read_all.") }
export const projectFilters = { project_id: id.nullable().optional(), client_id: id.nullable().optional() }

export type Owner = number | null
export type Audience = { user_id?: Owner; all_users?: boolean }
export type Filters = Audience & { project_id?: number | null; client_id?: number | null }

export const ownerOf = (ctx: Context, requested: Owner | undefined, write = false): Owner => {
	if (requested === undefined || requested === ctx.userId) return ctx.userId
	const permission = write ? "time:write_all" : "time:read_all"
	if (!ctx.can(permission)) throw new MissingScopeError(permission)
	return requested
}

export const reportOwner = (ctx: Context, input: Audience) => {
	if (!input.all_users) return ownerOf(ctx, input.user_id)
	if (input.user_id !== undefined) throw new HttpError(400, "Choose user_id or all_users, not both")
	if (!ctx.can("time:read_all")) throw new MissingScopeError("time:read_all")
	return undefined
}

export const utc = (value: string) => new Date(value).toISOString()
export const projectSummary = { id: true, name: true, color: true, archived_at: true, client_id: true } as const
export const clientSummary = { id: true, name: true, color: true, archived_at: true } as const

export const requireProject = async (ctx: Context, projectId: number | null | undefined, active = false) => {
	if (projectId == null) return
	const project = await ctx.tx.project.findUnique({ where: { id: projectId }, select: { archived_at: true } })
	if (!project || (active && project.archived_at)) throw new HttpError(404, active ? "Active project not found" : "Project not found")
}

export const checkVersion = (row: { updated_at: string }, expected?: string) => {
	if (expected && Date.parse(expected) !== Date.parse(row.updated_at)) throw new HttpError(409, "The entry has changed. Read it again before editing.")
}
