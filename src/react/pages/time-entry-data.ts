import { timeEntryDurationSeconds, type Project, type TimeEntry } from "../lib"
import { formatDate, formatTime } from "../../date-format"

export type ProjectUsage = { project_id: number; entry_count: number; total_seconds: number; latest_started_at: string }

export const groupTimeEntriesByDay = (entries: TimeEntry[]) => {
	const groups = new Map<string, TimeEntry[]>()
	for (const entry of entries) {
		const day = formatDate(entry.started_at)
		const group = groups.get(day)
		if (group) group.push(entry)
		else groups.set(day, [entry])
	}
	return groups
}

export const getTimeHistoryYears = (bounds: Array<{ first: string; last: string }>) => {
	const years = new Set<number>()
	for (const { first, last } of bounds) {
		const start = new Date(first).getFullYear()
		const end = new Date(last).getFullYear()
		for (let year = start; year <= end; year++) years.add(year)
	}
	return [...years].sort((a, b) => a - b)
}

export const formatTimeEntryRange = ({ started_at, ended_at }: Pick<TimeEntry, "started_at" | "ended_at">) => {
	const start = formatTime(started_at)
	if (!ended_at) return { times: start, endDate: null }
	const endDate = formatDate(ended_at)
	return { times: `${start}–${formatTime(ended_at)}`, endDate: endDate === formatDate(started_at) ? null : endDate }
}

export const endForTimeEntryDuration = (start: string, seconds: number) => {
	if (!Number.isSafeInteger(seconds) || seconds <= 0) return null
	const end = new Date(Date.parse(start) + seconds * 1000)
	const year = end.getFullYear()
	return year >= 1 && year <= 9999 ? end.toISOString() : null
}

export const previousTimeEntryEnd = (entries: TimeEntry[], current: TimeEntry | undefined) => {
	if (!current) return null
	let previous: string | null = null
	for (const entry of entries) {
		if (entry.id === current.id || entry.user_id !== current.user_id || !entry.ended_at) continue
		if (Number.isFinite(Date.parse(entry.ended_at)) && (previous === null || Date.parse(entry.ended_at) > Date.parse(previous))) previous = entry.ended_at
	}
	return previous
}

export const rankTimeProjects = (projects: Project[], entries: TimeEntry[], totals?: ProjectUsage[]) => {
	const usage = new Map<number, { count: number; seconds: number; latest: string }>()
	for (const entry of entries) {
		if (entry.project_id === null) continue
		const value = usage.get(entry.project_id) ?? { count: 0, seconds: 0, latest: "" }
		value.count++
		value.seconds += timeEntryDurationSeconds(entry)
		if (entry.started_at > value.latest) value.latest = entry.started_at
		usage.set(entry.project_id, value)
	}
	if (totals) {
		usage.clear()
		for (const value of totals) usage.set(value.project_id, { count: value.entry_count, seconds: value.total_seconds, latest: value.latest_started_at })
	}
	return projects.filter(project => project.archived_at === null).sort((a, b) => {
		const first = usage.get(a.id)
		const second = usage.get(b.id)
		return (second?.count ?? 0) - (first?.count ?? 0) || (second?.seconds ?? 0) - (first?.seconds ?? 0) || (second?.latest ?? "").localeCompare(first?.latest ?? "") || a.name.localeCompare(b.name)
	})
}
