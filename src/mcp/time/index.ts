import type { z } from "zod"
import { HttpError, utcNow } from "../../api/core"
import { effectiveScope, hasScope, requireScope, transaction, type McpIdentity, type Scope } from "../../oauth/core"
import { registerCatalogTools } from "./catalog"
import type { Register } from "./context"
import { registerEntryTools } from "./entries"
import { registerQuickActions } from "./quick-actions"
import { registerReports } from "./reports"

type McpRegister = <S extends z.ZodType>(name: string, description: string, scope: Scope | Scope[], schema: S, handler: (args: z.output<S>) => Promise<unknown>, image?: boolean, destructive?: boolean) => void

export const registerTimeTools = (register: McpRegister, identity: McpIdentity) => {
	const tool: Register = (name, description, scopes, schema, handle, destructive) => {
		register(name, description, scopes, schema, input => transaction(async tx => {
			// Check access in the same snapshot as the rows being read or written.
			const grant = await tx.oAuthGrant.findUnique({
				where: { id: identity.id },
				select: { scope: true, user_id: true, revoked_at: true, user: { select: { is_admin: true } } },
			})
			if (!grant || grant.revoked_at || grant.user_id !== identity.user_id) throw new HttpError(401, "Connection was revoked")
			const current = { scope: effectiveScope(grant.scope, grant.user.is_admin) }
			for (const scope of Array.isArray(scopes) ? scopes : [scopes]) requireScope(current, scope)
			return handle({ tx, userId: grant.user_id, now: utcNow(), can: scope => hasScope(current, scope) }, input)
		}), false, destructive)
	}
	registerCatalogTools(tool)
	registerEntryTools(tool)
	registerQuickActions(tool)
	registerReports(tool)
}
