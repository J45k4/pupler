import { expect, test } from "bun:test"
import { gaps, overlaps } from "../src/mcp/time/intervals"
import { dailyWindows, entryWindow, fullDays, resolvePeriod, type Period } from "../src/mcp/time/periods"

test("date presets use the selected local day, Monday and calendar boundaries even across a new year", () => {
	const now = "2024-12-31T22:15:00.000Z" // Wednesday, New Year's Day in Helsinki
	const zone = "Europe/Helsinki"
	const cases: [Period["range"], string, string][] = [
		["today", "2024-12-31T22:00:00.000Z", now],
		["yesterday", "2024-12-30T22:00:00.000Z", "2024-12-31T22:00:00.000Z"],
		["this_week", "2024-12-29T22:00:00.000Z", now],
		["last_week", "2024-12-22T22:00:00.000Z", "2024-12-29T22:00:00.000Z"],
		["this_month", "2024-12-31T22:00:00.000Z", now],
		["last_month", "2024-11-30T22:00:00.000Z", "2024-12-31T22:00:00.000Z"],
		["this_year", "2024-12-31T22:00:00.000Z", now],
		["last_year", "2023-12-31T22:00:00.000Z", "2024-12-31T22:00:00.000Z"],
		["last_14_days", "2024-12-18T22:00:00.000Z", now],
		["last_30_days", "2024-12-02T22:00:00.000Z", now],
	]
	for (const [range, from, to] of cases) {
		expect(resolvePeriod({ range }, zone, now)).toEqual({ range, from, to, timezone: zone })
		expect(entryWindow({ range }, zone, now)).toMatchObject({ from, to })
	}
	expect(entryWindow({ to: "2025-01-01" }, zone, now)).toEqual({ from: undefined, to: "2024-12-31T22:00:00.000Z" })
	expect(entryWindow({ from: "2025-01-01" }, zone, now)).toEqual({ from: "2024-12-31T22:00:00.000Z", to: undefined })
	expect(dailyWindows(resolvePeriod({ range: "all" }, zone, now), 31)).toEqual({ windows: [], next_cursor: null })
	expect(resolvePeriod({ from: "0095-01-01", to: "0095-01-02" }, "UTC", now).from).toBe("0095-01-01T00:00:00.000Z")
	expect(fullDays(resolvePeriod({ range: "last_year" }, zone, now)).count).toBe(366)
	expect(resolvePeriod({ range: "today" }, "America/New_York", now).from).toBe("2024-12-31T05:00:00.000Z")
	expect(resolvePeriod({ range: "this_week" }, "UTC", "2024-12-29T23:59:59.000Z").from).toBe("2024-12-23T00:00:00.000Z")
	expect(resolvePeriod({ range: "this_week" }, "UTC", "2024-12-30T00:00:01.000Z").from).toBe("2024-12-30T00:00:00.000Z")
})

test("calendar windows preserve leap days, half-hour daylight changes and both occurrences of a repeated hour", () => {
	const february = resolvePeriod({ range: "last_month" }, "Asia/Kathmandu", "2024-03-05T00:00:00.000Z")
	const { windows } = dailyWindows(february, 31)
	expect(windows).toHaveLength(29)
	expect(windows.at(-1)).toEqual({ date: "2024-02-29", from: "2024-02-28T18:15:00.000Z", to: "2024-02-29T18:15:00.000Z" })
	const october = resolvePeriod({ from: "2026-10-04", to: "2026-10-05" }, "Australia/Lord_Howe", "2026-12-31T12:00:00.000Z")
	expect((Date.parse(october.to) - Date.parse(october.from)) / 3600000).toBe(23.5)
	expect(fullDays(october).count).toBe(1)
	const repeated = resolvePeriod({ from: "2026-10-25T03:30:00+03:00", to: "2026-10-25T03:30:00+02:00" }, "Europe/Helsinki", "2026-12-31T12:00:00.000Z")
	expect(Date.parse(repeated.to) - Date.parse(repeated.from)).toBe(3600000)
	expect(fullDays(repeated).count).toBe(0)
	expect(dailyWindows(repeated, 1).windows).toEqual([{ date: "2026-10-25", from: repeated.from, to: repeated.to }])
})

test("gap and overlap sweeps match per-second coverage and pairwise intersections across dense and sparse intervals", () => {
	let seed = 12
	const random = (n: number) => {
		seed = (1664525 * seed + 1013904223) >>> 0
		return seed % n
	}
	const period = resolvePeriod({ from: "2026-01-01T00:00:00Z", to: "2026-01-01T00:01:00Z" }, "UTC", "2026-01-02T01:00:00Z")
	const from = Date.parse(period.from)
	for (let example = 0; example < 60; example++) {
		const rows = Array.from({ length: random(15) }, (_, id) => {
			const at = random(60)
			return { id, start: from + at * 1000, end: from + (at + 1 + random(60 - at)) * 1000 }
		}).sort((a, b) => a.start - b.start)
		const missing = Array.from({ length: 60 }, (_, i) => from + i * 1000).filter(t => !rows.some(row => row.start <= t && t < row.end))
		const actual = [...gaps(rows, period, 1000)].flatMap(gap => Array.from({ length: gap.duration_seconds }, (_, i) => Date.parse(gap.from) + i * 1000))
		expect(actual).toEqual(missing)
		const minimum = (1 + random(7)) * 1000
		const pairs = []
		for (const [i, row] of rows.entries()) {
			for (const other of rows.slice(0, i)) {
				const duration = Math.min(row.end, other.end) - row.start
				if (duration >= minimum) pairs.push([other.id, row.id, duration / 1000])
			}
		}
		expect([...overlaps(rows, minimum)].map(pair => [...pair.entry_ids, pair.duration_seconds])).toEqual(pairs)
	}
})
