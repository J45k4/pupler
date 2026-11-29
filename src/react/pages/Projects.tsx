import { upsertItem } from "../data-updates"
import { useLayoutEffect, useMemo, useRef, useState } from "react"
import { apiFetch } from "../api"
import { Empty, Status, useApi, type Client, type Project } from "../lib"

const defaultProjectColor = "#2d7c6f"
const projectLabel = (project: Project) => project.client ? `${project.name} · ${project.client.name}` : project.name

export const ProjectsPage = () => {
	const [showArchived, setShowArchived] = useState(false)
	const [status, setStatus] = useState("")
	const editor = useRef<HTMLDialogElement>(null)
	const [editorOpen, setEditorOpen] = useState(false)
	const [editing, setEditing] = useState<Project | null>(null)
	const [name, setName] = useState("")
	const [color, setColor] = useState(defaultProjectColor)
	const [clientId, setClientId] = useState("")
	const [editorError, setEditorError] = useState("")
	const [saving, setSaving] = useState(false)
	const [mergeDestinationId, setMergeDestinationId] = useState("")
	const [mergeError, setMergeError] = useState("")
	const [merging, setMerging] = useState(false)

	const { data: clients } = useApi<Client[]>("/api/clients?sort=name&order=asc")
	const { data: projectsData, loading, error, reload: reloadProjects, update: updateProjects } = useApi<Project[]>("/api/projects?sort=name&order=asc")

	const projects = useMemo(
		() => (projectsData ?? []).filter((p) => showArchived || p.archived_at === null),
		[projectsData, showArchived],
	)
	const mergeOptions = useMemo(() => {
		if (!editorOpen || !editing) return []
		const available = projectsData ?? []
		const labelCounts = new Map<string, number>()
		for (const project of available) {
			const label = projectLabel(project)
			labelCounts.set(label, (labelCounts.get(label) ?? 0) + 1)
		}
		return available.map(project => {
			const label = projectLabel(project)
			return { project, label: (labelCounts.get(label) ?? 0) > 1 ? `#${project.id} · ${label}` : label }
		})
	}, [editorOpen, editing, projectsData])
	const mergeSourceLabel = mergeOptions.find(({ project }) => project.id === editing?.id)?.label ?? editing?.name
	const mergeCandidates = mergeOptions.filter(({ project }) => project.id !== editing?.id)
	const mergeDestination = mergeCandidates.find(({ project }) => String(project.id) === mergeDestinationId)
	const pending = saving || merging

	useLayoutEffect(() => {
		if (editorOpen) editor.current?.showModal()
	}, [editorOpen])

	const openEditor = (project: Project | null) => {
		setEditing(project)
		setName(project?.name ?? "")
		setColor(project?.color ?? defaultProjectColor)
		setClientId(project?.client_id?.toString() ?? "")
		setEditorError("")
		setMergeDestinationId("")
		setMergeError("")
		setEditorOpen(true)
	}

	const closeEditor = () => {
		editor.current?.close()
		setEditorOpen(false)
	}

	const finishProjectChange = (message: string, update: (current: Project[] | null) => Project[]) => {
		closeEditor()
		setStatus(message)
		updateProjects(update)
		reloadProjects()
	}

	const persistProject = async (values: Pick<Project, "name" | "color" | "client_id"> | Pick<Project, "archived_at">, message: string) => {
		if (pending) return
		setSaving(true)
		setEditorError("")
		try {
			const saved = await apiFetch<Project>(editing ? `/api/projects/${editing.id}` : "/api/projects", {
				method: editing ? "PATCH" : "POST",
				body: JSON.stringify(values),
			})
			finishProjectChange(message, current => upsertItem(current, saved))
		} catch (err) {
			setEditorError(err instanceof Error ? err.message : "Failed to save project.")
		} finally {
			setSaving(false)
		}
	}

	const save = (event: React.FormEvent<HTMLFormElement>) => {
		event.preventDefault()
		const trimmedName = name.trim()
		if (!trimmedName) {
			setEditorError("Project name is required.")
			return
		}
		void persistProject({ name: trimmedName, color, client_id: clientId ? Number(clientId) : null }, editing ? "Project saved." : "Project created.")
	}

	const toggleArchive = () => {
		if (!editing) return
		const archived = editing.archived_at !== null
		void persistProject({ archived_at: archived ? null : new Date().toISOString() }, archived ? "Project restored." : "Project archived.")
	}

	const merge = async (event: React.FormEvent<HTMLFormElement>) => {
		event.preventDefault()
		if (!editing || !mergeDestination || pending) return
		if (!window.confirm(`Merge “${mergeSourceLabel}” into “${mergeDestination.label}”? All time entries will move to the destination and “${mergeSourceLabel}” will be archived.`)) return
		setMerging(true)
		setMergeError("")
		try {
			const merged = await apiFetch<{ source: Project; target: Project; source_deleted: boolean }>(`/api/projects/${mergeDestination.project.id}/merge`, {
				method: "POST",
				body: JSON.stringify({ source_id: editing.id, archive_source: true, delete_source: false }),
			})
			finishProjectChange("Projects merged.", current => {
				const next = upsertItem(current, merged.target)
				return merged.source_deleted ? next.filter(item => item.id !== merged.source.id) : upsertItem(next, merged.source)
			})
		} catch (err) {
			setMergeError(err instanceof Error ? err.message : "Failed to merge projects.")
		} finally {
			setMerging(false)
		}
	}

	return (
		<section className="workspace workspace--single">
			<div className="card panel">
				<div className="section-header project-header">
					<h2>Projects</h2>
					<div className="project-header-actions">
						<label className="checkbox-toggle">
							<input type="checkbox" checked={showArchived} onChange={(e) => setShowArchived(e.target.checked)} />
							<span>Show archived</span>
						</label>
						<button className="primary" type="button" aria-haspopup="dialog" onClick={() => openEditor(null)}>New</button>
					</div>
				</div>
				<Status message={loading ? "Loading projects..." : error ?? status} error={!!error} />
				{!loading && !error && projects.length === 0 ? <Empty message={projectsData?.length ? "No active projects." : "No projects yet."} /> : null}
				{projects.length > 0 ? (
					<table className="project-table" aria-label="Projects">
						<thead>
							<tr>
								<th scope="col">Project</th>
								<th scope="col">Client</th>
								<th scope="col" aria-label="Actions" />
							</tr>
						</thead>
						<tbody>
							{projects.map((project) => {
								const archived = project.archived_at !== null
								return (
									<tr key={project.id}>
										<th scope="row">
											<span className="time-color" style={{ ["--time-color" as string]: project.color }} aria-hidden="true" />
											{project.name}
											{archived ? <span className="tag tag--neutral">Archived</span> : null}
										</th>
										<td>{project.client?.name ?? "No client"}</td>
										<td className="project-table__actions">
											<button className="secondary" type="button" aria-label={`Edit ${project.name}`} aria-haspopup="dialog" onClick={() => openEditor(project)}>…</button>
										</td>
									</tr>
								)
							})}
						</tbody>
					</table>
				) : null}
			</div>
			<dialog ref={editor} className="project-editor" aria-labelledby="project-editor-title" onCancel={(event) => {
				event.preventDefault()
				if (!pending) closeEditor()
			}}>
				<h2 id="project-editor-title">{editing ? "Edit Project" : "New Project"}</h2>
				<form onSubmit={save}>
					<div className="project-editor__fields">
						<label>
							Name
							<input name="name" required value={name} disabled={pending} onChange={(e) => setName(e.target.value)} placeholder="Website" />
						</label>
						<label>
							Color
							<input name="color" type="color" value={color} disabled={pending} onChange={(e) => setColor(e.target.value)} />
						</label>
					</div>
					<label>
						Client
						<select value={clientId} disabled={pending} onChange={(e) => setClientId(e.target.value)}>
							<option value="">No client</option>
							{(clients ?? []).map((client) => <option key={client.id} value={String(client.id)}>{client.name}</option>)}
						</select>
					</label>
					{editorError ? <div className="status error" role="alert">{editorError}</div> : null}
					<div className="actions">
						{editing ? <button className="secondary project-editor__archive" type="button" disabled={pending} onClick={toggleArchive}>{editing.archived_at === null ? "Archive" : "Restore"}</button> : null}
						<button className="secondary" type="button" disabled={pending} onClick={closeEditor}>Cancel</button>
						<button className="primary" type="submit" disabled={pending}>{saving ? "Saving…" : editing ? "Save" : "Create Project"}</button>
					</div>
				</form>
				{editing && mergeCandidates.length > 0 ? (
					<details className="project-editor__merge">
						<summary>Merge into…</summary>
						<form onSubmit={merge}>
							<p className="section-copy">Move time entries from <strong>{mergeSourceLabel}</strong> to the destination and archive the original project.</p>
							<label>
								Destination project
								<select value={mergeDestinationId} required disabled={pending} onChange={(event) => setMergeDestinationId(event.target.value)}>
									<option value="">Choose a destination</option>
									{mergeCandidates.map(({ project, label }) => (
										<option key={project.id} value={String(project.id)}>{label}{project.archived_at !== null ? " (archived)" : ""}</option>
									))}
								</select>
							</label>
							{mergeError ? <div className="status error" role="alert">{mergeError}</div> : null}
							<div className="actions">
								<button className="secondary" type="submit" disabled={pending || !mergeDestination}>{merging ? "Merging…" : "Merge"}</button>
							</div>
						</form>
					</details>
				) : null}
			</dialog>
		</section>
	)
}
