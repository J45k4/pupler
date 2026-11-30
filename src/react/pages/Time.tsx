import { useTimePage } from "./use-time-page"
import { useTimeHistory } from "./use-time-history"
import { formatTimeEntryRange, getTimeHistoryYears, groupTimeEntriesByDay, rankTimeProjects } from "./time-entry-data"
import { EntryCreateModal, EntryEditModal, StopTimerModal, TimeWorkInput, ensureTimeProject, focusTimeWorkProject } from "./TimeEntryForms"
import { memo, useCallback, useEffect, useMemo, useRef, useState } from "react"
import { apiFetch } from "../api"
import {
	Empty,
	Status,
	formatDuration,
	timeEntryDurationSeconds,
	TickingDuration,
	useApi,
	type Client,
	type Project,
	type TimeEntry,
} from "../lib"

const TimeColor = ({ color }: { color: string }) => (
	<span className="time-color" style={{ ["--time-color" as string]: color }} />
)

type QuickActionTarget = Pick<TimeEntry, "project_id" | "description">
const quickActionKey = ({ project_id, description }: QuickActionTarget) => JSON.stringify([project_id, description?.trim() ?? ""])

type EntryActions = {
	onEdit: (entry: TimeEntry) => void
	onStartAgain: (entry: TimeEntry) => void
	onStarChange: (action: QuickActionTarget, starred: boolean) => void
}

const EntryRow = ({ entry, project, starred, savingStar, onEdit, onStartAgain, onStarChange }: EntryActions & {
	entry: TimeEntry
	project?: Project
	starred: boolean
	savingStar: boolean
}) => {
	const menu = useRef<HTMLDetailsElement>(null)
	const closeMenu = () => {
		if (!menu.current) return
		menu.current.open = false
		menu.current.querySelector("summary")?.focus()
	}
	const { times, endDate } = formatTimeEntryRange(entry)
	const projectName = project?.name ?? "No project"
	const clientName = project?.client?.name
	const description = entry.description?.trim() || "No description"

	return (
		<div className="time-entry-row">
			<div className="time-entry-row__schedule">
				<span>{times}</span>
				{endDate ? <span className="time-entry-row__end-date">({endDate})</span> : null}
			</div>
			<div className="time-entry-row__title">
				<TimeColor color={project?.color ?? "#2d7c6f"} />
				<span className="time-entry-row__project" title={clientName ? `${projectName} · ${clientName}` : projectName}>
					<strong>{projectName}</strong>
					{clientName ? <span className="time-entry-row__client"> · {clientName}</span> : null}
				</span>
			</div>
			<div className="time-entry-row__description" title={description}>{description}</div>
			<span className="time-entry-row__duration">{formatDuration(timeEntryDurationSeconds(entry))}</span>
			<details className="time-entry-row__menu" ref={menu} name="time-entry-actions" onToggle={event => {
				const details = event.currentTarget
				if (!details.open) return
				const trigger = details.getBoundingClientRect()
				const height = (details.querySelector(".time-entry-row__menu-items")?.getBoundingClientRect().height ?? 0) + 8
				const viewportTop = window.visualViewport?.offsetTop ?? 0
				const viewportBottom = viewportTop + (window.visualViewport?.height ?? window.innerHeight)
				details.classList.toggle("time-entry-row__menu--above", trigger.bottom + height > viewportBottom && trigger.top - height >= viewportTop)
			}} onKeyDown={event => {
				if (event.key === "Escape" && event.currentTarget.open) {
					event.stopPropagation()
					closeMenu()
				}
			}}>
				<summary className="secondary" aria-label="Time entry options">…</summary>
				<div className="time-entry-row__menu-items">
					<button type="button" onClick={() => { closeMenu(); onEdit(entry) }}>Edit</button>
					<button type="button" onClick={() => { closeMenu(); onStartAgain(entry) }}>Start Again</button>
					{!project?.archived_at ? <button type="button" disabled={savingStar} onClick={() => { closeMenu(); onStarChange(entry, !starred) }}>
						{starred ? "Remove star" : "Star for Quick Actions"}
					</button> : null}
				</div>
			</details>
		</div>
	)
}

const PastEntries = memo(({ history, years, projects, starredKeys, savingStar, onEdit, onStartAgain, onStarChange }: EntryActions & {
	history: ReturnType<typeof useTimeHistory>
	years: number[]
	projects: Project[] | null
	starredKeys: ReadonlySet<string>
	savingStar: boolean
}) => {
	const { entries, cursor, loading, error, year, loadMore, setYear } = history
	const projectById = useMemo(() => new Map((projects ?? []).map(project => [project.id, project])), [projects])
	const days = useMemo(() => Array.from(groupTimeEntriesByDay(entries), ([date, group]) => ({
		date, entries: group, year: new Date(group[0]!.started_at).getFullYear(),
	})), [entries])
	const list = useRef<HTMLDivElement>(null)
	const root = useRef<HTMLDivElement>(null)
	const more = useRef<HTMLDivElement>(null)
	const [visibleYear, setVisibleYear] = useState<number | null>(null)
	useEffect(() => {
		const closeOutside = (event: PointerEvent) => {
			const openMenu = list.current?.querySelector<HTMLDetailsElement>(".time-entry-row__menu[open]")
			if (openMenu && event.target instanceof Node && !openMenu.contains(event.target)) openMenu.open = false
		}
		document.addEventListener("pointerdown", closeOutside)
		return () => document.removeEventListener("pointerdown", closeOutside)
	}, [])
	useEffect(() => {
		if (!more.current || !cursor || loading || error || typeof IntersectionObserver === "undefined") return
		const observer = new IntersectionObserver(records => {
			if (records.some(record => record.isIntersecting)) void loadMore()
		}, { rootMargin: "0px 0px 300px" })
		observer.observe(more.current)
		return () => observer.disconnect()
	}, [cursor, loading, error, loadMore])
	useEffect(() => {
		const anchors = [...(list.current?.querySelectorAll<HTMLElement>("[data-history-year]") ?? [])]
		if (years.length < 2 || !anchors.length) return
		let frame: number | null = null
		const update = () => {
			frame = null
			let current = anchors[0]!
			for (const anchor of anchors) {
				if (anchor.getBoundingClientRect().top > 112) break
				current = anchor
			}
			setVisibleYear(Number(current.dataset.historyYear))
		}
		const schedule = () => { if (frame === null) frame = requestAnimationFrame(update) }
		schedule()
		window.addEventListener("scroll", schedule, { passive: true })
		window.addEventListener("resize", schedule)
		return () => {
			if (frame !== null) cancelAnimationFrame(frame)
			window.removeEventListener("scroll", schedule)
			window.removeEventListener("resize", schedule)
		}
	}, [days, years.length])

	const newest = years.at(-1)
	const activeYear = (loading && year !== null ? year : visibleYear) ?? year ?? newest
	const activeYearIndex = activeYear === undefined ? -1 : years.indexOf(activeYear)
	const jump = (destination: number) => {
		setVisibleYear(destination)
		setYear(destination === newest ? null : destination)
		root.current?.scrollIntoView({ block: "start" })
	}

	return <div className={`time-history${years.length > 1 ? " time-history--with-timeline" : ""}`} ref={root}>
		<div>
			{entries.length > 0 ? <div className="time-entry-list" ref={list}>
				<div className="time-entry-list__columns" aria-hidden="true">
					<span>Time</span><span>Project · Client</span><span>Description</span><span>Duration</span>
				</div>
				{days.map(({ date, entries, year: entryYear }, index) => (
					<section key={date} className="time-entry-day" data-history-year={days[index - 1]?.year === entryYear ? undefined : entryYear}>
						<h3>{date}</h3>
						{entries.map(entry => <EntryRow key={entry.id} entry={entry} project={entry.project ?? projectById.get(entry.project_id!)} starred={starredKeys.has(quickActionKey(entry))} savingStar={savingStar} onEdit={onEdit} onStartAgain={onStartAgain} onStarChange={onStarChange} />)}
					</section>
				))}
			</div> : !loading && !error ? <Empty message="No past entries." /> : null}
			{cursor || loading || error ? <div className="time-history__more" ref={more}>
				{error ? <div className="status error" role="alert">{error}</div> : null}
				<button className="secondary" type="button" disabled={loading} onClick={() => void loadMore()}>
					{loading ? "Loading entries…" : error ? "Try again" : "Load older entries"}
				</button>
			</div> : null}
		</div>
		{years.length > 1 && newest !== undefined ? <nav className="time-history__timeline" aria-label="Time entry timeline">
			<output className="time-history__year">{activeYear}</output>
			<button type="button" onClick={() => jump(newest)} aria-label={`Jump to ${newest}`}>{newest}</button>
			<input type="range" min="0" max={years.length - 1} step="1" value={activeYearIndex < 0 ? years.length - 1 : activeYearIndex}
				aria-label="Jump to year" aria-valuetext={String(activeYear)} onChange={event => jump(years[Number(event.target.value)]!)} />
			<button type="button" onClick={() => jump(years[0]!)} aria-label={`Jump to ${years[0]}`}>{years[0]}</button>
		</nav> : null}
	</div>
})

export const TimePage = ({ link }: { link: (p: string) => string }) => {
	const [status, setStatus] = useState("")
	const [statusError, setStatusError] = useState(false)
	const [clientText, setClientText] = useState("")
	const [projectText, setProjectText] = useState("")
	const [description, setDescription] = useState("")
	const [startError, setStartError] = useState("")
	const [createOpen, setCreateOpen] = useState(false)
	const [stopOpen, setStopOpen] = useState(false)
	const [editing, setEditing] = useState<TimeEntry | null>(null)
	const [editOpen, setEditOpen] = useState(false)
	const [savingStar, setSavingStar] = useState(false)
	const [starError, setStarError] = useState("")

	const { data: clients, reload: reloadClients } = useApi<Client[]>("/api/clients?sort=name&order=asc")
	const { data: projects, reload: reloadProjects } = useApi<Project[]>("/api/projects?sort=name&order=asc")
	const { data: page, summary, loading, error, reload: reloadEntries } = useTimePage(0)
	const history = useTimeHistory(page)
	const years = useMemo(() => getTimeHistoryYears(summary?.history_years ?? []), [summary?.history_years])
	const entries = history.entries

	const reload = useCallback(() => {
		reloadEntries()
	}, [reloadEntries])
	const editEntry = useCallback((entry: TimeEntry) => {
		setEditing(entry)
		setEditOpen(true)
	}, [])
	const changed = (msg: string, optionsChanged = false) => {
		if (optionsChanged) {
			reloadProjects()
			reloadClients()
		}
		setStatus(msg)
		setStatusError(false)
		reload()
	}

	const running = summary?.running ?? null
	const rankedProjects = useMemo(() => rankTimeProjects(projects ?? [], [], summary?.project_usage), [projects, summary?.project_usage])
	const selectedClient = (clients ?? []).find(client => client.name.trim().toLowerCase() === clientText.trim().toLowerCase())
	const selectedProject = (projects ?? []).find(project => project.archived_at === null && (!clientText.trim() || project.client_id === selectedClient?.id) && project.name.trim().toLowerCase() === projectText.trim().toLowerCase())
	const scopedProjects = clientText.trim() ? rankedProjects.filter(project => project.client_id === selectedClient?.id) : rankedProjects

	const quickActions = useMemo(() => (summary?.quick_actions ?? []).map(action => ({ ...action, project: (projects ?? []).find(project => project.id === action.project_id) })), [summary?.quick_actions, projects])

	const starredKeys = useMemo(() => new Set(quickActions.filter(action => action.starred).map(quickActionKey)), [quickActions])
	const changeStar = useCallback(async (action: QuickActionTarget, starred: boolean) => {
		if (savingStar) return
		if (!navigator.onLine) {
			setStarError("Connect to update Quick Actions.")
			return
		}
		setSavingStar(true)
		setStarError("")
		try {
			await apiFetch("/api/time-quick-actions", {
				method: starred ? "PUT" : "DELETE",
				body: JSON.stringify({ project_id: action.project_id, description: action.description }),
			})
			reload()
		} catch (error) {
			setStarError(error instanceof Error ? error.message : "Could not update Quick Actions.")
		} finally {
			setSavingStar(false)
		}
	}, [reload, savingStar])

	const start = async (event: React.FormEvent<HTMLFormElement>) => {
		event.preventDefault()
		setStartError("")
		if (clientText.trim() && !projectText.trim()) {
			setStartError("Choose or enter a project for this client.")
			focusTimeWorkProject(event.currentTarget)
			return
		}
		try {
			let projectId: number | undefined
			if (projectText.trim()) {
				const project = await ensureTimeProject(projects ?? [], clients ?? [], projectText, clientText)
				projectId = project.id
				if (!(projects ?? []).some(value => value.id === project.id)) {
					reloadProjects()
					reloadClients()
				}
			}
			await apiFetch("/api/time-entries/start", {
				method: "POST",
				body: JSON.stringify({ ...(projectId ? { project_id: projectId } : {}), description: description.trim() || null }),
			})
			setClientText("")
			setProjectText("")
			setDescription("")
			setStatus("Timer started.")
			setStatusError(false)
			reload()
		} catch (err) {
			setStartError(err instanceof Error ? err.message : "Failed to start timer.")
		}
	}

	const startForProject = useCallback(async (projectId: number | null, desc: string | null) => {
		try {
			await apiFetch("/api/time-entries/start", {
				method: "POST",
				body: JSON.stringify({ project_id: projectId, description: desc }),
			})
			setStatus("Timer started.")
			setStatusError(false)
			reload()
		} catch (err) {
			setStatus(err instanceof Error ? err.message : "Failed to start timer.")
			setStatusError(true)
		}
	}, [reload])

	const stop = async () => {
		if (!running) return
		try {
			if (running.project_id === null) {
				setStopOpen(true)
				return
			}
			await apiFetch(`/api/time-entries/${running.id}/stop`, { method: "POST", body: "{}" })
			changed("Timer stopped.")
		} catch (err) {
			setStatus(err instanceof Error ? err.message : "Failed to stop timer.")
			setStatusError(true)
		}
	}

	const startAgain = useCallback((entry: TimeEntry) => void startForProject(entry.project_id, entry.description || null), [startForProject])

	const discard = async () => {
		if (!running) return
		if (!window.confirm("Discard this running timer? This cannot be undone.")) return
		try {
			await apiFetch(`/api/time-entries/${running.id}`, { method: "DELETE" })
			changed("Timer discarded.")
		} catch (err) {
			setStatus(err instanceof Error ? err.message : "Failed to discard timer.")
			setStatusError(true)
		}
	}

	if (!summary) return <Status message={error ?? "Loading time tracking…"} error={!!error} />

	return (
		<>
			<div className="workspace time-workspace">
				<div className="time-sidebar">
					<section className={`time-block${running ? " time-block--timer-running" : ""}`}>
						<div className="section-header time-timer-header">
							<h2>{running ? "Current Timer" : "Start Timer"}</h2>
							{running ? <span className="tag">Running</span> : <span className="tag tag--neutral">Stopped</span>}
						</div>
						{running ? (
							<div className="time-running">
								<div className="time-running__project">
									<TimeColor color={running.project?.color ?? "#2d7c6f"} />
									<strong>{running.project?.name ?? "No project"}</strong>
								</div>
								<div className="time-running__duration">
									<TickingDuration startedAt={running.started_at} />
								</div>
								{running.description ? <p className="section-copy">{running.description}</p> : null}
								<div className="time-running__actions">
									<button
										className="secondary"
										type="button"
										onClick={() => {
											setEditing(running)
											setEditOpen(true)
										}}
									>
										Edit
									</button>
									<button className="primary" type="button" onClick={() => void stop()}>
										Stop
									</button>
									<button className="secondary time-running__discard" type="button" onClick={() => void discard()}>
										Discard
									</button>
								</div>
							</div>
						) : (
							<form className="time-start-form" onSubmit={start}>
								<TimeWorkInput clients={clients ?? []} projects={scopedProjects} project={selectedProject} clientName={clientText} projectName={projectText} description={description}
									onClientChange={value => { setClientText(value); setProjectText(""); setStartError("") }}
									onProjectChange={value => { setProjectText(value); setStartError("") }} onDescriptionChange={setDescription} />
								{startError ? <div className="status error" role="alert">{startError}</div> : null}
								<div className="actions">
									<button className="primary" type="submit">
										Start Timer
									</button>
								</div>
							</form>
						)}
					</section>
					<section className="time-block">
						<div className="section-header">
							<h2>Quick Actions</h2>
						</div>
						{starError ? <div className="status error" role="alert">{starError}</div> : null}
						<div
							className="time-quick-actions"
							onKeyDown={(event) => {
								if (event.key !== "ArrowDown" && event.key !== "ArrowUp") return
								const buttons = Array.from(
									event.currentTarget.querySelectorAll<HTMLButtonElement>(".time-quick-action"),
								)
								if (!buttons.length) return
								event.preventDefault()
								const current = buttons.indexOf(document.activeElement as HTMLButtonElement)
								const next =
									event.key === "ArrowDown"
										? buttons[(current + 1 + buttons.length) % buttons.length]
										: buttons[(current - 1 + buttons.length) % buttons.length]
								next?.focus()
							}}
						>
							{quickActions.length === 0 ? <Empty message="No repeated timers yet." /> : null}
							{quickActions.map((action) => (
								<div key={quickActionKey(action)} className="time-action-row">
									<div className="time-action-row__main">
										<div className="time-entry-row__title">
											<TimeColor color={action.project?.color ?? "#2d7c6f"} />
											<strong>{action.project?.name ?? (action.project_id === null ? "No project" : "Project")}</strong>
											{action.starred ? <button className="time-quick-action__star" type="button" title="Remove star" aria-label={`Remove star from ${action.description || action.project?.name || "quick action"}`} disabled={savingStar} onClick={() => void changeStar(action, false)}>★</button> : null}
										</div>
										<div className="time-entry-row__description">{action.description || "No description"}</div>
										<div className="section-copy">
											{`${action.entry_count} entr${action.entry_count === 1 ? "y" : "ies"} - ${formatDuration(action.total_seconds)}`}
										</div>
									</div>
									<button
										className="secondary time-quick-action"
										type="button"
										onClick={() => void startForProject(action.project_id, action.description || null)}
									>
										Start
									</button>
								</div>
							))}
						</div>
					</section>
				</div>
				<div className="time-main">
					<section className="time-block">
						<div className="section-header">
							<h2>Past Entries</h2>
							<div className="actions">
								<button className="primary" type="button" onClick={() => setCreateOpen(true)}>
									Add Entry
								</button>
							</div>
						</div>
						<Status message={loading ? "Loading…" : error ?? status} error={!!error || statusError} />
						{!loading && (page || !error) ? <PastEntries history={history} years={years} starredKeys={starredKeys} savingStar={savingStar} projects={projects} onEdit={editEntry} onStartAgain={startAgain} onStarChange={changeStar} /> : null}
					</section>
				</div>
			</div>
			{running ? <StopTimerModal key={String(stopOpen)} entry={running} projects={projects ?? []} clients={clients ?? []} open={stopOpen} onClose={() => setStopOpen(false)} onSaved={optionsChanged => changed("Timer stopped.", optionsChanged)} /> : null}
			<EntryCreateModal
				projects={projects ?? []}
				clients={clients ?? []}
				entries={entries ?? []}
				projectUsage={summary?.project_usage}
				open={createOpen}
				onClose={() => setCreateOpen(false)}
				onSaved={optionsChanged => changed("Entry created.", optionsChanged)}
			/>
			<EntryEditModal projectUsage={summary?.project_usage} previousEndedAt={summary?.previous_ended_at} entry={editing} clients={clients ?? []} entries={entries ?? []} projects={projects ?? []} open={editOpen} onClose={() => setEditOpen(false)} onSaved={optionsChanged => changed("Entry saved.", optionsChanged)} onDeleted={() => changed("Entry deleted.")} />
		</>
	)
}

export { TimeOverviewPage, TimeWeeklyPage, TimeMonthlyPage } from "./TimeReports"
