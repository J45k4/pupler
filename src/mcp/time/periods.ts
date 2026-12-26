import { z } from "zod"
import { HttpError } from "../../api/core"
import { instantForZonedParts, isValidTimezone, zonedParts } from "../../api/import-schedule-time"
import { timestamp, utc } from "./context"

export const timezone = z.string().trim().min(1).max(100).refine(isValidTimezone, "Invalid timezone").default("UTC").describe("IANA timezone for calendar days and weeks, for example Europe/Helsinki")
const calendarDate = z.iso.date().refine(day => !day.startsWith("0000-"), "Use a calendar year from 0001 to 9999")
const dateOrInstant = z.union([calendarDate, timestamp])
export const periodFields = {
	range: z.enum(["today", "yesterday", "this_week", "last_week", "last_14_days", "last_30_days", "this_month", "last_month", "this_year", "last_year", "custom", "all"]).optional(),
	from: dateOrInstant.optional().describe("Inclusive local date or ISO timestamp with offset"),
	to: dateOrInstant.optional().describe("Exclusive local date or ISO timestamp with offset"),
}
export const periodSchema = z.object(periodFields).strict().refine(input => input.range || input.from, "Specify a range or a start date for each comparison period")
export type PeriodInput = z.output<typeof periodSchema>
export type Period = { range: NonNullable<PeriodInput["range"]>; from: string; to: string; timezone: string }

// UTC here is just a calendar for arithmetic on dates. Convert each boundary
// to the requested zone independently so midnight can move across DST.
const dayKey = (date: Date) => {
	if (date.getUTCFullYear() < 1 || date.getUTCFullYear() > 9999) throw new HttpError(400, "Date outside the supported range")
	return date.toISOString().slice(0, 10)
}
export const localDate = (iso: string, zone: string) => {
	const { year, month, day } = zonedParts(new Date(iso), zone)
	const date = new Date(0)
	date.setUTCFullYear(year, month - 1, day)
	return dayKey(date)
}
export const addDays = (day: string, delta: number) => {
	const date = new Date(day)
	date.setUTCDate(date.getUTCDate() + delta)
	return dayKey(date)
}
export const startOfDay = (day: string, zone: string) => {
	const date = new Date(day)
	const midnight = instantForZonedParts({
		year: date.getUTCFullYear(), month: date.getUTCMonth() + 1, day: date.getUTCDate(),
		hour: 0, minute: 0, second: 0, millisecond: 0,
	}, zone, 0)
	if (midnight.getUTCFullYear() < 1 || midnight.getUTCFullYear() > 9999) throw new HttpError(400, "Date outside the supported range")
	return midnight.toISOString()
}

const boundary = (value: string, zone: string) => value.length === 10 ? startOfDay(value, zone) : utc(value)

// Entry searches also support a single open-ended boundary and no range at all.
export const entryWindow = (input: PeriodInput, zone: string, now: string) => {
	if (input.range && input.range !== "all") return resolvePeriod(input, zone, now)
	if (input.range === "all" && input.from) throw new HttpError(400, "An all-time search cannot also specify from")
	const from = input.from && boundary(input.from, zone)
	const to = input.to && boundary(input.to, zone)
	if (from && to && from >= to) throw new HttpError(400, "from must be earlier than to")
	return { from, to }
}

export const resolvePeriod = (input: PeriodInput, zone: string, now: string, earliest?: string | null, fallback: Period["range"] = "today"): Period => {
	const range = input.range ?? (input.from || input.to ? "custom" : fallback)
	const date = localDate(now, zone)
	const midnight = (key: string) => startOfDay(key, zone)
	let from = midnight(date)
	let to = now
	if (range === "custom") {
		if (!input.from) throw new HttpError(400, "A custom period requires from")
		from = boundary(input.from, zone)
		if (input.to) to = boundary(input.to, zone)
	} else if (range === "all") {
		if (input.from) throw new HttpError(400, "An all-time report cannot also specify from")
		if (input.to) to = boundary(input.to, zone)
		from = earliest && Date.parse(earliest) < Date.parse(to) ? midnight(localDate(earliest, zone)) : to
	} else {
		if (input.from || input.to) throw new HttpError(400, "Choose a preset range or custom boundaries")
		const anchor = new Date(date)
		switch (range) {
			case "yesterday":
				to = from
				from = midnight(addDays(date, -1))
				break
			case "last_14_days":
			case "last_30_days":
				from = midnight(addDays(date, range === "last_14_days" ? -13 : -29))
				break
			case "this_week":
			case "last_week": {
				const monday = addDays(date, -(anchor.getUTCDay() + 6) % 7)
				if (range === "last_week") to = midnight(monday)
				from = midnight(range === "last_week" ? addDays(monday, -7) : monday)
				break
			}
			case "this_month":
			case "last_month":
				anchor.setUTCDate(1)
				if (range === "last_month") {
					to = midnight(dayKey(anchor))
					anchor.setUTCMonth(anchor.getUTCMonth() - 1)
				}
				from = midnight(dayKey(anchor))
				break
			case "this_year":
			case "last_year":
				anchor.setUTCMonth(0, 1)
				if (range === "last_year") {
					to = midnight(dayKey(anchor))
					anchor.setUTCFullYear(anchor.getUTCFullYear() - 1)
				}
				from = midnight(dayKey(anchor))
				break
		}
	}
	if (from > to || (from === to && range === "custom")) throw new HttpError(400, "from must be earlier than to")
	return { range, from, to, timezone: zone }
}

// Match the Overview page: omit partially covered days from the average.
export const fullDays = ({ from, to, timezone }: Period) => {
	let first = localDate(from, timezone)
	const last = localDate(to, timezone)
	if (startOfDay(first, timezone) < from) first = addDays(first, 1)
	const count = Math.max(0, (Date.parse(last) - Date.parse(first)) / 86_400_000)
	return { from: startOfDay(first, timezone), to: startOfDay(last, timezone), count }
}

export const dailyWindows = (period: Period, limit: number, cursor?: string) => {
	const { from, to, timezone } = period
	const first = localDate(from, timezone)
	let date = cursor ?? first
	if (cursor && (cursor < first || startOfDay(cursor, timezone) >= to)) throw new HttpError(400, "Cursor outside the requested period")
	const windows: Array<{ date: string; from: string; to: string }> = []
	if (from === to) return { windows, next_cursor: null }
	let start = startOfDay(date, timezone)
	while (start < to && windows.length < limit) {
		const next = addDays(date, 1)
		const end = startOfDay(next, timezone)
		if (end > start) windows.push({ date, from: start < from ? from : start, to: end > to ? to : end })
		date = next
		start = end
	}
	return { windows, next_cursor: start < to ? date : null }
}
