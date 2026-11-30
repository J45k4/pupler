import { expect, test } from "bun:test"
import { endForTimeEntryDuration, formatTimeEntryRange, getTimeHistoryYears, groupTimeEntriesByDay, previousTimeEntryEnd } from "../src/react/pages/time-entry-data"
import type { TimeEntry } from "../src/react/lib"

const entry = (id: number, user_id: number | null, ended_at: string | null) => ({ id, user_id, ended_at }) as TimeEntry

test("past entries are grouped by their local start date in history order", () => {
	const later = { ...entry(1, 7, null), started_at: new Date(2026, 8, 25, 9).toISOString() }
	const overnight = { ...entry(2, 7, new Date(2026, 8, 25, 1).toISOString()), started_at: new Date(2026, 8, 24, 23).toISOString() }
	const earlier = { ...entry(3, 7, null), started_at: new Date(2026, 8, 24, 17).toISOString() }
	expect([...groupTimeEntriesByDay([later, overnight, earlier])]).toEqual([
		["25.9.2026", [later]],
		["24.9.2026", [overnight, earlier]],
	])
})

test("a compact time range shows the local end date when the date changes", () => {
	const started_at = new Date(2026, 11, 31, 23, 15).toISOString()
	expect(formatTimeEntryRange({ started_at, ended_at: new Date(2026, 11, 31, 23, 45).toISOString() })).toEqual({ times: "23.15–23.45", endDate: null })
	expect(formatTimeEntryRange({ started_at, ended_at: new Date(2027, 0, 1, 0, 15).toISOString() })).toEqual({ times: "23.15–00.15", endDate: "1.1.2027" })
})

test("timeline years follow local dates and leave out years with no entries", () => {
	const beforeNewYear = new Date(2024, 11, 31, 23, 30).toISOString()
	const afterNewYear = new Date(2025, 0, 1, 0, 30).toISOString()
	const older = new Date(2019, 6, 1).toISOString()
	expect(getTimeHistoryYears([{ first: beforeNewYear, last: afterNewYear }, { first: older, last: older }])).toEqual([2019, 2024, 2025])
})

test("a duration sets the end by elapsed seconds and preserves the start's precision", () => {
	expect(endForTimeEntryDuration("2026-10-24T23:59:45.250Z", 30)).toBe("2026-10-25T00:00:15.250Z")
	expect(endForTimeEntryDuration("2026-10-25T03:59:45.250+03:00", 95)).toBe("2026-10-25T01:01:20.250Z")
})

test("a duration requires a valid start and a positive whole number of seconds", () => {
	const start = "2026-10-25T00:00:00Z"
	for (const seconds of [0, -30, 1.5, NaN, Infinity, Number.MAX_SAFE_INTEGER]) expect(endForTimeEntryDuration(start, seconds)).toBeNull()
	expect(endForTimeEntryDuration("", 30)).toBeNull()
})

test("previous end belongs to the edited timer's owner and compares actual instants", () => {
	const running = entry(1, 7, null)
	const older = entry(2, 7, "2026-10-25T12:00:00+03:00")
	const previous = entry(3, 7, "2026-10-25T10:00:45.123Z")
	const other = entry(4, 8, "2026-10-25T14:00:00Z")
	expect(previousTimeEntryEnd([running, other, previous, older], running)).toBe(previous.ended_at)
	expect(previousTimeEntryEnd([other, entry(5, 7, "invalid")], running)).toBeNull()
	expect(previousTimeEntryEnd([previous], undefined)).toBeNull()
})

test("legacy unassigned timers use only unassigned previous entries and exclude themselves", () => {
	const current = entry(1, null, "2026-10-25T14:00:00Z")
	const previous = entry(2, null, "2026-10-25T10:00:00Z")
	expect(previousTimeEntryEnd([current, entry(3, 7, "2026-10-25T13:00:00Z"), previous], current)).toBe(previous.ended_at)
	expect(previousTimeEntryEnd([current], current)).toBeNull()
})
