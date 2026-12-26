import { z } from "zod"
import { readQuickActions, readTimeDescriptions, setQuickAction } from "../../api/time-page"
import { description, id, ownerField, ownerOf, page, type Register } from "./context"

const target = z.object({ project_id: id.nullable(), description: description.optional() }).strict()

export const registerQuickActions = (tool: Register) => {
	tool("list_time_quick_actions", "List your starred shortcuts followed by frequent timers, in the same order as the Timer page. Pass a combination to start_timer.", "time:read", z.object({
		limit: page.limit, offset: z.number().int().min(0).max(2_147_483_647).default(0),
	}).strict(), async (ctx, { limit, offset }) => {
		const rows = await readQuickActions(ctx.tx, ctx.userId, { all: 0, owner: ctx.userId, where: { user_id: ctx.userId } }, ctx.now, limit + 1, offset)
		return { quick_actions: rows.slice(0, limit), next_offset: rows.length > limit ? offset + limit : null }
	})
	for (const star of [true, false]) {
		tool(star ? "star_time_quick_action" : "unstar_time_quick_action", star ? "Pin a project and description to your timer shortcuts. Use null for no project." : "Unpin a personal timer shortcut. It can still appear as a frequent timer.", "time:write", target, async (ctx, input) => {
			await setQuickAction(ctx.tx, ctx.userId, input.project_id, input.description ?? "", star)
			return { starred: star }
		})
	}
	tool("suggest_time_descriptions", "Suggest up to 12 past descriptions in a project by recency and frequency. Filter with query.", "time:read", z.object({
		...ownerField, project_id: id, query: z.string().trim().max(300).default(""),
	}).strict(), async (ctx, input) => {
		const owner = ownerOf(ctx, input.user_id)
		const rows = await readTimeDescriptions(ctx.tx, { all: 0, owner, where: { user_id: owner } }, input.project_id, input.query.toLowerCase())
		return { descriptions: rows }
	})
}
