import { HttpError } from "../../api/core"
import type { Context, Filters } from "./context"
import { entryFilter } from "./entry-filter"
import type { Period } from "./periods"

type Interval = { id: number; start: number; end: number }
const maxIntervals = 50_000
export const maxOffset = 100_000

export const readIntervals = async (ctx: Context, input: Filters, period: Period) => {
	const rows = await ctx.tx.$queryRaw<Array<{ id: bigint; started_at: string; ended_at: string | null }>>`
		SELECT e.id, e.started_at, e.ended_at FROM time_entries e
		LEFT JOIN projects p ON p.id = e.project_id
		WHERE ${entryFilter(ctx, input)}
			AND julianday(e.started_at) < julianday(${period.to})
			AND julianday(COALESCE(e.ended_at, ${ctx.now})) > julianday(${period.from})
		ORDER BY julianday(e.started_at), e.id LIMIT ${maxIntervals + 1}
	`
	if (rows.length > maxIntervals) throw new HttpError(413, "Too many entries. Narrow the period.")
	const lower = Date.parse(period.from)
	const upper = Date.parse(period.to)
	return rows.map(row => ({
		id: Number(row.id), start: Math.max(lower, Date.parse(row.started_at)), end: Math.min(upper, Date.parse(row.ended_at ?? ctx.now)),
	})).filter(row => row.end > row.start)
}

const span = (start: number, end: number) => ({
	from: new Date(start).toISOString(), to: new Date(end).toISOString(), duration_seconds: Math.floor((end - start) / 1000),
})

// Move the boundary only forward. A nested entry must not introduce a false gap.
export function* gaps(rows: Interval[], period: Period, minimum: number) {
	let covered = Date.parse(period.from)
	for (const { start, end } of rows) {
		if (start - covered >= minimum) yield span(covered, start)
		covered = Math.max(covered, end)
	}
	const end = Date.parse(period.to)
	if (end - covered >= minimum) yield span(covered, end)
}

// Only retain intervals that could still produce a match. Emit one pair at
// a time so even a densely overlapping history only materializes one page.
export function* overlaps(rows: Interval[], minimum: number) {
	const active = new Set<Interval>()
	for (const current of rows) {
		if (current.end - current.start < minimum) continue
		for (const other of active) {
			if (other.end - current.start < minimum) active.delete(other)
			else yield { entry_ids: [other.id, current.id], ...span(current.start, Math.min(current.end, other.end)) }
		}
		active.add(current)
	}
}

export const intervalPage = <T>(matches: Iterable<T>, offset: number, limit: number) => {
	const values: T[] = []
	let skip = offset
	for (const item of matches) {
		if (skip > 0) {
			skip--
			continue
		}
		if (values.length === limit) {
			if (offset + limit > maxOffset) throw new HttpError(413, "Too many matches. Narrow the period or increase min_seconds.")
			return { values, next_offset: offset + limit }
		}
		values.push(item)
	}
	return { values, next_offset: null }
}
