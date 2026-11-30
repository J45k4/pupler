import { useCallback, useEffect, useRef, useState } from "react"
import { apiFetch } from "../api"
import type { TimeEntry } from "../lib"
import type { TimePageData } from "./use-time-page"

type Page = { entries: TimeEntry[]; next_cursor?: string | null }
type Request = { year: number | null; controller: AbortController; pages: number; cursor: string | null; busy: boolean }
type History = { year: number | null; entries: TimeEntry[]; cursor: string | null; loading: boolean; error: string | null }
const emptyHistory = { entries: [], cursor: null, loading: true, error: null } satisfies Omit<History, "year">

const loadPage = (request: Request, cursor: string | null) => {
	const params = new URLSearchParams({ view: "history" })
	if (request.year !== null) {
		const boundary = new Date(0)
		boundary.setFullYear(request.year + 1, 0, 1)
		boundary.setHours(0, 0, 0, 0)
		params.set("before", boundary.toISOString())
	}
	if (cursor) params.set("cursor", cursor)
	return apiFetch<Page>(`/api/time-entries?${params}`, { signal: request.controller.signal })
}

const mergeEntries = (current: TimeEntry[], older: TimeEntry[]) => {
	const entries = new Map(current.map(entry => [entry.id, entry]))
	for (const entry of older) if (!entries.has(entry.id)) entries.set(entry.id, entry)
	return [...entries.values()]
}

export const useTimeHistory = (head: TimePageData | null) => {
	const [year, setYear] = useState<number | null>(null)
	const [retry, setRetry] = useState(0)
	const [history, setHistory] = useState<History>({ ...emptyHistory, year: null })
	const request = useRef<Request | null>(null)
	const current = history.year === year ? history : { ...history, year, cursor: null, loading: true, error: null }

	useEffect(() => {
		if (!head) return
		const pages = request.current?.year === year ? request.current.pages : 1
		const active: Request = { year, controller: new AbortController(), pages, cursor: null, busy: true }
		request.current = active
		setHistory(previous => ({ ...previous, year, cursor: previous.year === year ? previous.cursor : null, error: null, loading: true }))
		void (async () => {
			try {
				const page = year === null ? head : await loadPage(active, null)
				let entries = page.entries
				let cursor = page.next_cursor ?? null
				let count = 1
				// Keep the same amount of history visible when an edit refreshes the feed.
				while (cursor && count < pages && !active.controller.signal.aborted) {
					const older = await loadPage(active, cursor)
					entries = mergeEntries(entries, older.entries)
					cursor = older.next_cursor ?? null
					count++
				}
				if (active.controller.signal.aborted) return
				active.cursor = cursor
				active.pages = count
				setHistory({ year, entries, cursor, loading: false, error: null })
			} catch (error) {
				if (!active.controller.signal.aborted) setHistory(previous => ({ ...previous, loading: false, error: error instanceof Error ? error.message : "Could not load time entries." }))
			} finally {
				active.busy = false
			}
		})()
		return () => active.controller.abort()
	}, [head, year, retry])

	const loadMore = useCallback(async () => {
		const active = request.current
		if (!active || active.year !== year || active.busy || active.controller.signal.aborted) return
		if (!active.cursor) {
			if (current.error) setRetry(value => value + 1)
			return
		}
		active.busy = true
		setHistory(previous => ({ ...previous, loading: true, error: null }))
		try {
			const page = await loadPage(active, active.cursor)
			if (active.controller.signal.aborted) return
			active.cursor = page.next_cursor ?? null
			active.pages++
			setHistory(previous => ({ ...previous, entries: mergeEntries(previous.entries, page.entries), cursor: active.cursor, loading: false }))
		} catch (error) {
			if (!active.controller.signal.aborted) setHistory(previous => ({ ...previous, loading: false, error: error instanceof Error ? error.message : "Could not load older time entries." }))
		} finally {
			active.busy = false
		}
	}, [year, current.error])

	return { ...current, setYear, loadMore }
}
