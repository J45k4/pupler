import { z } from "zod"
import { audience, ownerField, page, projectFilters, type Context, type Filters, type Register } from "./context"
import { entryFilter } from "./entry-filter"
import { gaps, intervalPage, maxOffset, overlaps, readIntervals } from "./intervals"
import { dailyWindows, periodFields, periodSchema, resolvePeriod, timezone, type Period, type PeriodInput } from "./periods"
import { percentage, readTotals, report, summarize } from "./totals"

const reportFields = { ...periodFields, timezone, ...audience, ...projectFilters }
const intervalFields = z.object({
	...periodFields, timezone, ...ownerField, ...projectFilters, limit: page.limit,
	offset: z.number().int().min(0).max(maxOffset).default(0), min_seconds: z.number().int().positive().max(315_576_000).default(1),
}).strict()
const periodFor = async (ctx: Context, input: Filters & { timezone: string }, dates: PeriodInput, fallback?: Period["range"]) => {
	let earliest: string | undefined
	if (dates.range === "all") {
		const [row] = await ctx.tx.$queryRaw<Array<{ started_at: string }>>`
			SELECT e.started_at FROM time_entries e LEFT JOIN projects p ON p.id = e.project_id
			WHERE ${entryFilter(ctx, input)} AND julianday(e.started_at) IS NOT NULL
			ORDER BY julianday(e.started_at), e.id LIMIT 1
		`
		earliest = row?.started_at
	}
	return resolvePeriod(dates, input.timezone, ctx.now, earliest, fallback)
}

export const registerReports = (tool: Register) => {
	tool("get_time_report", "Total seconds, counts, percentages and full-day averages by project and client. Defaults to today. Use a preset or [from, to), with timezone for local dates. Running time counts through now.", "time:read", z.object(reportFields).strict(), async (ctx, input) => {
		return report(ctx, input, await periodFor(ctx, input, input))
	})
	tool("get_daily_time_report", "Day-by-day project and client totals in a timezone. Defaults to this week. Includes empty days. Repeat with next_cursor as cursor for the next page.", "time:read", z.object({
		...reportFields, limit: z.number().int().min(1).max(31).default(31), cursor: z.iso.date().optional(),
	}).strict(), async (ctx, input) => {
		const period = await periodFor(ctx, input, input, "this_week")
		const { windows, next_cursor } = dailyWindows(period, input.limit, input.cursor)
		const rows = await readTotals(ctx, input, windows)
		return { period, days: windows.map((day, i) => ({ ...day, ...summarize(rows[i]!) })), next_cursor }
	})
	tool("compare_time_periods", "Compare two periods using the same timezone and filters. Supply current and previous as presets or custom periods. Change is current minus previous.", "time:read", z.object({
		current: periodSchema, previous: periodSchema, timezone, ...audience, ...projectFilters,
	}).strict(), async (ctx, input) => {
		const current = await report(ctx, input, await periodFor(ctx, input, input.current))
		const previous = await report(ctx, input, await periodFor(ctx, input, input.previous))
		const difference = current.total_seconds - previous.total_seconds
		return { current, previous, difference_seconds: difference, change_percent: percentage(difference, previous.total_seconds) }
	})
	tool("find_time_gaps", "Find uncovered intervals in one user's [from, to) range, including the edges. Defaults to today so far. Restrict to working hours or set min_seconds to ignore short gaps.", "time:read", intervalFields, async (ctx, input) => {
		const period = await periodFor(ctx, input, input)
		const rows = await readIntervals(ctx, input, period)
		const { values, next_offset } = intervalPage(gaps(rows, period, input.min_seconds * 1000), input.offset, input.limit)
		return { period, gaps: values, next_offset }
	})
	tool("find_time_overlaps", "Find pairs of overlapping entries for one user. Includes the intersection and both entry IDs. Touching entries do not overlap.", "time:read", intervalFields, async (ctx, input) => {
		const period = await periodFor(ctx, input, input)
		const rows = await readIntervals(ctx, input, period)
		const { values, next_offset } = intervalPage(overlaps(rows, input.min_seconds * 1000), input.offset, input.limit)
		return { period, overlaps: values, next_offset }
	})
}
