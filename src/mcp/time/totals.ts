import { HttpError } from "../../api/core"
import { Prisma } from "../../generated/prisma/client"
import type { Context, Filters } from "./context"
import { entryFilter } from "./entry-filter"
import { fullDays, type Period } from "./periods"

type Window = Pick<Period, "from" | "to">
type TotalRow = {
	bucket: bigint
	project_id: bigint | null
	project_name: string | null
	client_id: bigint | null
	client_name: string | null
	total_seconds: bigint
	entry_count: bigint
}
type Group = { total_seconds: number; entry_count: number }
type ProjectTotal = Group & { project_id: number | null; project_name?: string; client_id: number | null }
type ClientTotal = Group & { client_id: number | null; client_name?: string; no_project: boolean; project_count: number }
const empty = () => ({
	total_seconds: 0, entry_count: 0, projects: new Map<number | null, ProjectTotal>(), clients: new Map<number | null | "no_project", ClientTotal>(),
})
type Totals = ReturnType<typeof empty>
const maxGroups = 2000

// Aggregate in SQLite. Clip each entry to each window and round to whole
// milliseconds before dropping subsecond remainders, as in the REST report.
export const readTotals = async (ctx: Context, input: Filters, windows: Window[]) => {
	if (!windows.length) return []
	const values = windows.map((window, index) => Prisma.sql`(${index}, julianday(${window.from}), julianday(${window.to}))`)
	const rows = await ctx.tx.$queryRaw<TotalRow[]>`
		WITH windows(bucket, start_day, end_day) AS (VALUES ${Prisma.join(values)}),
		slices AS (
			SELECT w.bucket, e.project_id, p.name AS project_name, p.client_id, c.name AS client_name,
				CAST(ROUND((
					MIN(julianday(COALESCE(e.ended_at, ${ctx.now})), w.end_day)
					- MAX(julianday(e.started_at), w.start_day)
				) * 86400000) / 1000 AS INTEGER) AS seconds
			FROM time_entries e
			LEFT JOIN projects p ON p.id = e.project_id
			LEFT JOIN clients c ON c.id = p.client_id
			JOIN windows w ON julianday(e.started_at) < w.end_day AND julianday(COALESCE(e.ended_at, ${ctx.now})) > w.start_day
			WHERE ${entryFilter(ctx, input)}
		)
		SELECT bucket, project_id, project_name, client_id, client_name, SUM(seconds) AS total_seconds, COUNT(*) AS entry_count
		FROM slices WHERE seconds > 0 GROUP BY bucket, project_id LIMIT ${maxGroups + 1}
	`
	if (rows.length > maxGroups) throw new HttpError(413, "Too many report groups. Narrow the period or filter by project or client.")
	const totals = windows.map(empty)
	for (const row of rows) {
		const period = totals[Number(row.bucket)]!
		const projectId = row.project_id === null ? null : Number(row.project_id)
		const clientId = row.client_id === null ? null : Number(row.client_id)
		const clientKey = projectId === null ? "no_project" : clientId
		const seconds = Number(row.total_seconds)
		const count = Number(row.entry_count)
		period.total_seconds += seconds
		period.entry_count += count
		period.projects.set(projectId, {
			project_id: projectId, client_id: clientId, total_seconds: seconds, entry_count: count,
			...(ctx.can("projects:read") && { project_name: row.project_name ?? "No project" }),
		})
		const client = period.clients.get(clientKey) ?? {
			client_id: clientId, no_project: projectId === null, total_seconds: 0, entry_count: 0, project_count: 0,
			...(ctx.can("clients:read") && { client_name: row.client_name ?? (projectId === null ? "No project" : "No client") }),
		}
		client.total_seconds += seconds
		client.entry_count += count
		if (projectId !== null) client.project_count++
		period.clients.set(clientKey, client)
	}
	return totals
}

const rounded = (n: number) => Math.round(n * 100) / 100
export const percentage = (amount: number, total: number) => total ? rounded(amount * 100 / total) : null

export const summarize = (totals: Totals, average?: { totals: Totals; days: number }) => {
	const perDay = (seconds: number) => average?.days ? rounded(seconds / average.days) : null
	const groups = <K, T extends Group>(values: Map<K, T>, baseline?: Map<K, T>) =>
		[...values].map(([key, item]) => ({
			...item, percentage: percentage(item.total_seconds, totals.total_seconds),
			...(average && { average_seconds_per_day: perDay(baseline?.get(key)?.total_seconds ?? 0) }),
		})).sort((a, b) => b.total_seconds - a.total_seconds)
	return {
		total_seconds: totals.total_seconds, entry_count: totals.entry_count,
		...(average && { full_days: average.days, average_seconds_per_day: perDay(average.totals.total_seconds) }),
		project_totals: groups(totals.projects, average?.totals.projects),
		client_totals: groups(totals.clients, average?.totals.clients),
	}
}

export const report = async (ctx: Context, input: Filters, period: Period) => {
	const full = fullDays(period)
	const separate = full.count > 0 && (period.from !== full.from || period.to !== full.to)
	const [totals, baseline] = await readTotals(ctx, input, separate ? [period, full] : [period])
	return { period, ...summarize(totals!, { totals: baseline ?? totals!, days: full.count }) }
}
