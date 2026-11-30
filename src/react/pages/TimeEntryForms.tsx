import { DateInput } from "../DateInput"
import type { TimeChange } from "../time-changes"
import { endForTimeEntryDuration, previousTimeEntryEnd, rankTimeProjects, type ProjectUsage } from "./time-entry-data"
import { useEffect, useId, useMemo, useState } from "react"
import { apiFetch } from "../api"
import { rememberOfflineRead, isQueuedResult } from "../offline"
import { Combobox, type ComboOption } from "../Combobox"
import { Modal, Status, toDateTimeLocalValue, formatReceiptDateTime, type Client, type Project, type TimeEntry } from "../lib"
import type { TimeEntryRangeInput } from "./time-report-data"

export const ensureTimeProject = async (projects: Project[], clients: Client[], name: string, clientName = "") => {
	const trimmed = name.trim()
	if (!trimmed) throw new Error("Project is required.")
	let client = clientName.trim() ? clients.find(value => value.name.trim().toLowerCase() === clientName.trim().toLowerCase()) : null
	if (clientName.trim() && !client) {
		client = await apiFetch<Client>("/api/clients", { method: "POST", body: JSON.stringify({ name: clientName.trim(), archived_at: null }) })
		await rememberOfflineRead("/api/clients?sort=name&order=asc", [...clients, client])
	}
	const existing = projects.find(project => project.archived_at === null && (!client || project.client_id === client.id) && project.name.trim().toLowerCase() === trimmed.toLowerCase())
	if (existing) return existing
	const created = await apiFetch<Project>("/api/projects", { method: "POST", body: JSON.stringify({ name: trimmed, client_id: client?.id ?? null, archived_at: null }) })
	await rememberOfflineRead("/api/projects?sort=name&order=asc", [...projects, created])
	return created
}

const DescriptionInput = ({ projectId, value, onChange }: { projectId: number | null; value: string; onChange: (value: string) => void }) => {
	const id = useId()
	const query = value.trim()
	const key = `${projectId}:${query}`
	const [result, setResult] = useState<{ key: string; suggestions: Array<{ text: string; count: number }> }>({ key: "", suggestions: [] })
	useEffect(() => {
		if (projectId === null) return
		const controller = new AbortController()
		const timer = window.setTimeout(() => {
			void apiFetch<Array<{ text: string; count: number }>>(`/api/time-entries?view=descriptions&project_id=${projectId}&q=${encodeURIComponent(query)}`, { signal: controller.signal }).then(suggestions => {
				if (!controller.signal.aborted) setResult({ key, suggestions })
			}).catch(() => {
				if (!controller.signal.aborted) setResult({ key, suggestions: [] })
			})
		}, 150)
		return () => { window.clearTimeout(timer); controller.abort() }
	}, [projectId, query, key])
	const suggestions = projectId !== null && result.key === key ? result.suggestions : []
	return <><input list={id} aria-label="Description" placeholder="What did you work on?" value={value} onChange={event => onChange(event.target.value)} /><datalist id={id}>{suggestions.map(option => <option key={option.text.toLocaleLowerCase()} value={option.text} label={`${option.count} previous entr${option.count === 1 ? "y" : "ies"}`} />)}</datalist></>
}

export const focusTimeWorkProject = (form: HTMLFormElement) => {
	const project = form.querySelector<HTMLInputElement>(".time-work-input__project input")
	const picker = project?.closest("details")
	if (picker) picker.open = true
	project?.focus()
}

export const TimeWorkInput = ({
	clients, projects, project, clientName, projectName, description, projectRequired, onClientChange, onProjectChange, onProjectSelect, onDescriptionChange,
}: {
	clients: Client[]
	projects: Project[]
	project?: Project
	clientName: string
	projectName: string
	description: string
	projectRequired?: boolean
	onClientChange: (name: string) => void
	onProjectChange: (name: string) => void
	onProjectSelect?: (option: ComboOption) => void
	onDescriptionChange: (description: string) => void
}) => {
	const label = [projectName.trim(), clientName.trim() || project?.client?.name].filter(Boolean).join(" · ")
	return <div className="time-work-input">
		<DescriptionInput projectId={project?.id ?? null} value={description} onChange={onDescriptionChange} />
		<details className="time-work-input__context">
			<summary><span>{label || (projectRequired ? "Choose a project" : "Project & client")}</span></summary>
			<div className="time-work-input__fields">
				<label>Client<Combobox placeholder="Type or choose a client" options={clients.filter(client => client.archived_at === null).map(client => ({ value: String(client.id), label: client.name }))} value={clientName} onChange={onClientChange} allowCreate createLabelPrefix="Create client" /></label>
				<label className="time-work-input__project">Project<Combobox placeholder="Type or choose a project" options={projects.map(project => ({ value: String(project.id), label: project.name }))} value={projectName} onChange={onProjectChange} onSelect={onProjectSelect} allowCreate createLabelPrefix="Create project" /></label>
			</div>
		</details>
	</div>
}

const Adjustments = ({ label, value, onChange }: { label: string; value: string; onChange: (value: string) => void }) => <div className="time-adjustments">{[30, 60].map(minutes => <button key={minutes} type="button" className="secondary time-adjustments__button" aria-label={`Move ${label.toLowerCase()} ${minutes} minutes into the past`} onClick={() => {
	const date = new Date(Date.parse(value || toDateTimeLocalValue()) - minutes * 60_000)
	if (Number.isNaN(date.getTime())) return
	onChange(date.toISOString())
}}>-{minutes} min</button>)}</div>

const timeEntryDateField = (value: string, includeSeconds: boolean) => {
	if (!value || /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2})?$/.test(value)) return value
	const date = new Date(value)
	return Number.isNaN(date.getTime()) ? "" : toDateTimeLocalValue(date, includeSeconds)
}

type CommonProps = { projects: Project[]; clients?: Client[]; entries?: TimeEntry[]; projectUsage?: ProjectUsage[]; previousEndedAt?: string | null; open: boolean; onClose: () => void; onSaved: (optionsChanged?: boolean, changes?: TimeChange[]) => void }

export const EntryCreateModal = ({ projects, clients = [], entries = [], projectUsage, range, open, onClose, onSaved }: CommonProps & { range?: TimeEntryRangeInput }) => <EntryForm key={open ? `create:${range?.startedAt ?? "default"}:${range?.endedAt ?? ""}` : "closed"} projects={projects} clients={clients} entries={entries} projectUsage={projectUsage} range={range} open={open} onClose={onClose} onSaved={onSaved} />
export const EntryEditModal = ({ entry, onDeleted, ...props }: CommonProps & { entry: TimeEntry | null; onDeleted: (changes?: TimeChange[]) => void }) => entry ? <EntryForm key={`${entry.id}:${props.open}`} entry={entry} {...props} onDeleted={onDeleted} /> : null

const EntryForm = ({ projects, clients = [], entries = [], projectUsage, previousEndedAt, range, entry, open, onClose, onSaved, onDeleted }: CommonProps & { range?: TimeEntryRangeInput; entry?: TimeEntry; onDeleted?: (changes?: TimeChange[]) => void }) => {
	const running = entry?.ended_at === null
	const completed = !!entry && !running
	const selectedProject = entry ? projects.find(project => project.id === entry.project_id) ?? entry.project : null
	const [clientName, setClientName] = useState(running ? selectedProject?.client?.name ?? clients.find(client => client.id === selectedProject?.client_id)?.name ?? "" : "")
	const [projectInput, setProjectInput] = useState({ name: selectedProject?.name ?? "", existing: !!selectedProject })
	const projectName = projectInput.name
	const [projectId, setProjectId] = useState(entry?.project_id === null || !entry ? "" : String(entry.project_id))
	const [description, setDescription] = useState(entry?.description ?? "")
	const [start, setStart] = useState(entry?.started_at ?? range?.startedAt ?? toDateTimeLocalValue(new Date(Date.now() - 3600000)))
	const [end, setEnd] = useState(entry ? entry.ended_at ?? "" : range?.endedAt ?? toDateTimeLocalValue())
	const [endRevision, setEndRevision] = useState(0)
	const durationInputId = useId()
	const [customDurationOpen, setCustomDurationOpen] = useState(false)
	const [customDuration, setCustomDuration] = useState("")
	const [durationError, setDurationError] = useState("")
	const [message, setMessage] = useState("")
	const [pending, setPending] = useState(false)
	const client = clients.find(client => client.name.trim().toLowerCase() === clientName.trim().toLowerCase())
	const rankedProjects = useMemo(() => rankTimeProjects(projects, entries, projectUsage), [projects, entries, projectUsage])
	const available = rankedProjects.filter(project => (!clientName.trim() || (client && project.client_id === client.id)))
	const project = entry && !running ? projects.find(project => project.id === Number(projectId)) : available.find(project => project.name.trim().toLowerCase() === projectName.trim().toLowerCase())
	const previousEnd = previousEndedAt !== undefined ? previousEndedAt : previousTimeEntryEnd(entries, entry)
	const title = !entry ? "Add Time Entry" : running ? "Edit Timer" : "Edit Entry"
	const changeClient = (value: string) => {
		setClientName(value)
		if (projectInput.existing && value.trim().toLowerCase() !== clientName.trim().toLowerCase()) {
			setProjectInput({ name: "", existing: false })
		}
	}
	const changeProject = (name: string, existing = false) => {
		setProjectInput({ name, existing })
		setMessage("")
	}
	const applyDuration = (seconds: number, form: HTMLFormElement | null) => {
		setDurationError("")
		const startInput = form?.elements.namedItem("started_at")
		if (startInput instanceof HTMLInputElement && !startInput.reportValidity()) return
		const next = endForTimeEntryDuration(start, seconds)
		if (next === null) {
			setDurationError("Enter a positive whole number of seconds within the date range.")
			return
		}
		setEnd(next)
		setEndRevision(revision => revision + 1)
	}
	const applyCustomDuration = (form: HTMLFormElement | null) => {
		const value = customDuration.trim()
		applyDuration(/^\d+$/.test(value) ? Number(value) : NaN, form)
	}
	const perform = async (action: () => Promise<void>) => {
		setPending(true)
		setMessage("")
		try {
			if (entry && entry.id > 0) await rememberOfflineRead(`/api/time-entries/${entry.id}`, entry)
			await action()
		} catch (error) { setMessage(error instanceof Error ? error.message : "Could not save entry.") } finally { setPending(false) }
	}
	const save = async () => {
		const startDate = new Date(start)
		const endDate = end.trim() ? new Date(end) : null
		if (Number.isNaN(startDate.getTime()) || (endDate && Number.isNaN(endDate.getTime()))) throw new Error("Entry times are invalid.")
		if (endDate && endDate <= startDate) throw new Error("End must be after start.")
		let id: number | null
		if (entry && !running) {
			if (!projectId) throw new Error("Project is required.")
			id = Number(projectId)
		} else if (running && !projectName.trim()) {
			if (clientName.trim()) throw new Error("Project is required when client is selected.")
			id = null
		} else id = (await ensureTimeProject(projects, clients, projectName, clientName)).id
		const saved = await apiFetch<TimeEntry>(entry ? `/api/time-entries/${entry.id}` : "/api/time-entries", { method: entry ? "PATCH" : "POST", body: JSON.stringify({ project_id: id, description: description.trim() || null, started_at: startDate.toISOString(), ended_at: running ? null : endDate?.toISOString() ?? null }) })
		onClose()
		onSaved(id !== null && !projects.some(project => project.id === id), isQueuedResult(saved) ? undefined : [{ before: entry ?? null, after: saved }])
	}
	return <Modal id={entry ? "time-entry-edit-modal" : "time-entry-create-modal"} title={title} open={open} onClose={onClose} className={range ? "time-entry-create-modal--range-preview" : ""}>
		<form className={entry ? "time-entry-edit-form" : undefined} onSubmit={event => {
			event.preventDefault()
			if (!entry && !projectName.trim()) {
				setMessage("Choose or enter a project.")
				focusTimeWorkProject(event.currentTarget)
				return
			}
			void perform(save)
		}}>
			{!entry ? <TimeWorkInput clients={clients} projects={available} project={project} clientName={clientName} projectName={projectName} description={description}
				projectRequired onClientChange={changeClient} onProjectChange={changeProject} onProjectSelect={option => changeProject(option.label, true)} onDescriptionChange={setDescription} /> : <>
				{running ? <label>Client (optional)<Combobox placeholder="Type or choose a client" options={clients.filter(value => value.archived_at === null || value.id === client?.id).map(value => ({ value: String(value.id), label: value.name }))} value={clientName} onChange={changeClient} allowCreate createLabelPrefix="Create client" /></label> : null}
				<label>{running ? "Project (optional)" : "Project"}{running
					? <Combobox placeholder="Type or choose a project" options={available.map(value => ({ value: String(value.id), label: value.name }))} value={projectName} onChange={changeProject} onSelect={option => changeProject(option.label, true)} allowCreate createLabelPrefix="Create project" />
					: <select aria-label="Entry project" value={projectId} onChange={event => setProjectId(event.target.value)}><option value="">No project</option>{projects.filter(value => value.archived_at === null || value.id === entry.project_id).map(value => <option key={value.id} value={value.id}>{value.name}{value.client ? ` - ${value.client.name}` : ""}</option>)}</select>}
				</label>
				<label>Description<DescriptionInput projectId={project?.id ?? null} value={description} onChange={setDescription} /></label>
			</>}
			<div className="row">
				<div>
					<label>Start<DateInput name="started_at" type="datetime-local" required value={timeEntryDateField(start, completed)} onChange={setStart} /></label>
					{entry ? <Adjustments label="Start" value={start} onChange={setStart} /> : null}
				</div>
				{!running ? <div>
					<label>End<DateInput key={endRevision} name="ended_at" type="datetime-local" value={timeEntryDateField(end, completed)} onChange={setEnd} /></label>
					{entry ? <Adjustments label="End" value={end} onChange={setEnd} /> : null}
				</div> : null}
			</div>
			{completed ? <div className="time-entry-duration">
				<div className="time-adjustments" role="group" aria-label="Set duration">
					<button type="button" className="secondary time-adjustments__button" disabled={pending} onClick={event => applyDuration(30, event.currentTarget.form)}>Set 30 sec</button>
					<button type="button" className="secondary time-adjustments__button" disabled={pending} aria-expanded={customDurationOpen} aria-controls={durationInputId} onClick={() => {
						setCustomDurationOpen(!customDurationOpen)
						setDurationError("")
					}}>Custom duration</button>
				</div>
				{customDurationOpen ? <div id={durationInputId} className="time-entry-duration__custom">
					<label>Duration in seconds<input inputMode="numeric" autoFocus value={customDuration} disabled={pending} onChange={event => {
						setCustomDuration(event.target.value)
						setDurationError("")
					}} onKeyDown={event => {
						if (event.key !== "Enter") return
						event.preventDefault()
						applyCustomDuration(event.currentTarget.form)
					}} /></label>
					<button type="button" className="secondary" disabled={pending} onClick={event => applyCustomDuration(event.currentTarget.form)}>Apply</button>
				</div> : null}
				{durationError ? <div className="status error" role="alert">{durationError}</div> : null}
			</div> : null}
			{running && previousEnd ? <div><button type="button" className="secondary" disabled={pending} onClick={() => setStart(previousEnd)}>Set start to previous end</button><div className="section-copy">Previous end: {formatReceiptDateTime(previousEnd)}</div></div> : null}
			<div className="actions"><button type="submit" className="primary" disabled={pending}>{pending ? "Saving…" : !entry ? "Add Entry" : running ? "Update Timer" : "Save"}</button><button type="button" className="secondary" onClick={onClose}>Cancel</button>{entry ? <button type="button" className="secondary" disabled={pending} onClick={() => void perform(async () => { const saved = await apiFetch(`/api/time-entries/${entry.id}`, { method: "DELETE" }); onClose(); onDeleted?.(isQueuedResult(saved) ? undefined : [{ before: entry, after: null }]) })}>Delete</button> : null}</div>
		</form><Status message={message} error={!!message} />
	</Modal>
}

export const StopTimerModal = ({ entry, projects, clients, open, onClose, onSaved }: CommonProps & { entry: TimeEntry; clients: Client[] }) => {
	const [clientName, setClientName] = useState("")
	const [projectName, setProjectName] = useState("")
	const [message, setMessage] = useState("")
	const [pending, setPending] = useState(false)
	const client = clients.find(value => value.name.trim().toLowerCase() === clientName.trim().toLowerCase())
	return <Modal id="time-stop-modal" title="Stop Timer" open={open} onClose={onClose}><p>Choose a project before stopping this timer.</p><form onSubmit={event => {
		event.preventDefault()
		setPending(true)
		void (async () => {
			try {
				const project = await ensureTimeProject(projects, clients, projectName, clientName)
				await apiFetch(`/api/time-entries/${entry.id}`, { method: "PATCH", body: JSON.stringify({ project_id: project.id }) })
				await apiFetch(`/api/time-entries/${entry.id}/stop`, { method: "POST", body: "{}" })
				onClose()
				onSaved(!projects.some(value => value.id === project.id))
			} catch (error) { setMessage(error instanceof Error ? error.message : "Failed to stop timer.") } finally { setPending(false) }
		})()
	}}><label>Client (optional)<Combobox value={clientName} onChange={value => { setClientName(value); setProjectName("") }} options={clients.filter(value => value.archived_at === null).map(value => ({ value: String(value.id), label: value.name }))} allowCreate createLabelPrefix="Create client" /></label><label>Project<Combobox value={projectName} onChange={setProjectName} options={projects.filter(value => value.archived_at === null && (!clientName.trim() || client?.id === value.client_id)).map(value => ({ value: String(value.id), label: value.name }))} allowCreate createLabelPrefix="Create project" /></label><div className="actions"><button type="submit" disabled={pending}>Stop Timer</button><button type="button" className="secondary" onClick={onClose}>Cancel</button></div></form><Status message={message} error={!!message} /></Modal>
}
