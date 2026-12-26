import { Prisma } from "../../generated/prisma/client"
import { reportOwner, type Context, type Filters } from "./context"

// All entry queries use aliases e (time_entries) and p (its optional project).
// Compare instants, since imported timestamps may use different UTC offsets.
export const entryFilter = (ctx: Context, input: Filters) => {
	const owner = reportOwner(ctx, input)
	const conditions: Prisma.Sql[] = []
	if (owner !== undefined) conditions.push(Prisma.sql`e.user_id IS ${owner}`)
	if (input.project_id !== undefined) conditions.push(Prisma.sql`e.project_id IS ${input.project_id}`)
	if (input.client_id !== undefined) conditions.push(Prisma.sql`p.client_id IS ${input.client_id}`)
	return conditions.length ? Prisma.join(conditions, " AND ") : Prisma.sql`1`
}
