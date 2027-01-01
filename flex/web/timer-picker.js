function nameRank(title, phrase) {
	if (title === phrase) return 0
	return title.startsWith(phrase) ? 1 : 2
}

// Match the timer-options view against the saved and pending work on this device.
export function savedTimerOptions(data, { q = "", offset = 0, limit = 10, projects_only = false }) {
	const phrase = q.trim().toLowerCase()
	const terms = phrase.split(/\s+/)
	const clients = new Map(data.clients.map(row => [row.id, row.name]))
	const active = new Map()
	for (const { id, name, client_id, archived_at } of data.projects) {
		if (!archived_at) active.set(id, { project_id: id, project: name, client: clients.get(client_id) ?? null, description: null })
	}
	function matches(row) {
		const label = [row.project, row.client, row.description].join(" ").toLowerCase()
		return terms.every(term => label.includes(term))
	}
	const projects = [...active.values()].filter(matches).sort((a, b) => {
		if (phrase) {
			const diff = nameRank(a.project.toLowerCase(), phrase) - nameRank(b.project.toLowerCase(), phrase)
			if (diff) return diff
		}
		if (a.project === b.project) return a.project_id - b.project_id
		return a.project < b.project ? -1 : 1
	})
	const descriptions = []
	if (!projects_only) {
		const seen = new Set()
		const entries = [...data.entries].sort((a, b) => Date.parse(b.started_at) - Date.parse(a.started_at) || b.id - a.id)
		for (const entry of entries) {
			const description = entry.description?.trim()
			if (!description || entry.user_id !== data.user.id) continue
			const project = active.get(entry.project_id)
			if (entry.project_id && !project) continue
			const key = (entry.project_id ?? 0) + "/" + description.toLowerCase()
			if (seen.has(key)) continue
			seen.add(key)
			const row = { project_id: null, project: null, client: null, ...project, description }
			if (matches(row)) descriptions.push(row)
		}
	}
	const end = offset + limit
	return {
		projects: projects.slice(offset, end), descriptions: descriptions.slice(offset, end),
		more: projects.length > end || descriptions.length > end,
	}
}

// Keep project-only starts next to their most recent work. Prefer exact
// names and phrases over loose matches spanning multiple fields.
export function timerChoices({ projects, descriptions }, query) {
	const byProject = new Map(projects.map(row => [row.project_id, row]))
	const rows = []
	for (const row of descriptions) {
		rows.push(row)
		const project = byProject.get(row.project_id)
		if (project) rows.push(project)
		byProject.delete(row.project_id)
	}
	rows.push(...byProject.values())
	const phrase = query.toLowerCase().trim().replace(/\s+/g, " ")
	function rank(row) {
		const title = (row.description || row.project).toLowerCase()
		const priority = nameRank(title, phrase)
		if (priority < 2) return priority
		if ([title, row.project, row.client].some(text => text?.toLowerCase().includes(phrase))) return 2
		return 3
	}
	return phrase ? rows.sort((a, b) => rank(a) - rank(b)) : rows
}

function element(tag, style, text = "") {
	const node = document.createElement(tag)
	node.className = style
	node.textContent = text
	return node
}

function control(style, label) {
	const button = element("button", style)
	button.type = "button"
	button.setAttribute("aria-label", label)
	button.title = label
	button.addEventListener("mousedown", event => event.preventDefault())
	return button
}

function icon(folder) {
	const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg")
	svg.setAttribute("class", "icon")
	svg.setAttribute("viewBox", "0 0 24 24")
	svg.setAttribute("aria-hidden", "true")
	const path = document.createElementNS(svg.namespaceURI, "path")
	path.setAttribute("d", folder ? "M3 18V6a2 2 0 0 1 2-2h5l2 3h7a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z" :
		"M12 7v5l3 2 M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0")
	svg.append(path)
	return svg
}

function projectLabel(row) {
	return [row.project, row.client].filter(Boolean).join(" · ") || "No project"
}

function optionLabel(row, groups) {
	const text = element("span", "timer-option-text")
	text.append(element("strong", "", row.description || row.project))
	const detail = row.description ? projectLabel(row) : row.client
	if (detail) text.append(element("small", "", detail))
	const parts = [icon(!row.description), text]
	if (!row.project_id) return parts

	// Client names can be private. Disambiguate identical visible labels
	// across pages, without numbering multiple descriptions of one project.
	const label = projectLabel(row).toLowerCase()
	if (!groups.has(label)) groups.set(label, { ids: new Set(), numbers: [] })
	const group = groups.get(label)
	group.ids.add(row.project_id)
	const number = element("small", "timer-option-id", "#" + row.project_id)
	number.hidden = group.ids.size === 1
	if (number.hidden) group.numbers.push(number)
	else for (const previous of group.numbers.splice(0)) previous.hidden = false
	parts.push(number)
	return parts
}

// Keep the initial selection, including an archived project, but allow a
// search result outside the native fallback's first 65 options to be saved.
function projectField(control) {
	if (control.tagName !== "SELECT") return control
	const project = element("input", "")
	project.type = "hidden"
	project.name = control.name
	project.value = control.value
	project.dataset.label = control.selectedOptions[0]?.text ?? ""
	const lookup = control.nextElementSibling
	if (lookup?.matches("[data-lookup]")) lookup.remove()
	control.replaceWith(project)
	return project
}

function assignProject(project, row) {
	project.value = row.project_id ?? ""
	project.dataset.label = projectLabel(row)
	project.form.dataset.draft = "true"
}

// The merge form takes a project ID, never a free-form description.
export function mountProjectPicker(controlField, load) {
	const target = Number(controlField.dataset.mergeTarget)
	const project = projectField(controlField)
	const field = element("div", "timer-field project-field")
	const input = element("input", "")
	input.setAttribute("aria-label", controlField.getAttribute("aria-label"))
	input.spellcheck = false
	input.required = controlField.required
	input.dataset.projectSearch = ""
	const remove = control("timer-remove", "Remove project")
	remove.textContent = "×"
	project.before(field)
	field.append(input, remove)

	function restore() {
		input.value = project.value ? project.dataset.label : ""
		input.placeholder = "Search projects or clients"
		input.setCustomValidity(project.value ? "" : "Choose a source project.")
		input.title = input.value
		remove.hidden = !project.value
		if (input === document.activeElement) input.select()
	}

	async function sources(query, signal) {
		const page = await load(query, signal)
		return { ...page, projects: page.projects.filter(row => row.project_id !== target) }
	}

	restore()
	const menu = mountOptions(input, field, sources, { select: row => assignProject(project, row), restore })
	input.addEventListener("input", () => { remove.hidden = !project.value || !!input.value })
	remove.addEventListener("click", () => {
		input.focus()
		assignProject(project, {})
		menu.close()
	})
}

export function mountTimerPicker(picker, load) {
	const form = picker.closest("form")
	const input = form.elements.description
	if (input.hasAttribute("aria-controls")) return
	const controls = picker.querySelector(".timer-controls")
	const project = projectField(form.elements.project_id)
	const placeholder = input.placeholder
	const label = "Search clients, projects or descriptions, or type a new description"
	const field = element("div", "timer-field")
	input.before(field)
	field.append(input)
	input.setAttribute("aria-label", label)

	const assignment = element("div", "timer-assignment")
	const choose = control("timer-choose", "Choose project")
	const name = element("span", "", "Choose project")
	const remove = control("timer-remove", "Remove project")
	remove.textContent = "×"
	remove.hidden = true
	choose.append(icon(true), name)
	assignment.append(choose, remove)
	controls.prepend(assignment)

	// A project-only search temporarily borrows the description field.
	// Restore its text even if the user tabs away or submits mid-search.
	let held = null
	let description = input.value
	input.addEventListener("focus", () => {
		if (held === null && input.getAttribute("aria-expanded") !== "true") description = input.value
	})
	function restore() {
		if (held === null) return
		description = input.value = held
		held = null
		delete input.dataset.projectSearch
		input.placeholder = project.value ? "What are you working on?" : placeholder
		input.setAttribute("aria-label", label)
	}

	function display() {
		name.textContent = project.value ? project.dataset.label : "Choose project"
		choose.title = project.value ? "Change project · " + name.textContent + " · #" + project.value : name.textContent
		choose.setAttribute("aria-label", choose.title)
		remove.hidden = !project.value
		input.placeholder = project.value ? "What are you working on?" : placeholder
	}

	function select(row) {
		if (held === null) description = input.value = row.description ?? description
		assignProject(project, row)
		display()
	}

	display()
	const menu = mountOptions(input, picker, load, { select, restore })
	remove.addEventListener("click", () => {
		menu.close()
		assignProject(project, {})
		display()
	})
	choose.addEventListener("click", () => {
		if (held !== null) return menu.close()
		held = input.value
		input.value = ""
		input.dataset.projectSearch = ""
		input.placeholder = "Search clients or projects"
		input.setAttribute("aria-label", input.placeholder)
		input.focus()
		menu.open()
	})
}

let nextList = 0
function mountOptions(input, anchor, load, { select, restore }) {
	const projectsOnly = () => input.hasAttribute("data-project-search")
	const standalone = projectsOnly()
	const toggle = control("timer-toggle", standalone ? "Show projects" : "Show timer options")
	toggle.tabIndex = -1
	input.after(toggle)
	const popup = element("div", "timer-popup")
	const list = element("div", "timer-options")
	const status = element("div", "timer-hint")
	status.setAttribute("role", "status")
	list.id = "timer-options-" + ++nextList
	list.setAttribute("role", "listbox")
	list.setAttribute("aria-label", standalone ? "Projects" : "Timer options")
	popup.append(list, status)
	popup.hidden = true
	anchor.append(popup)
	input.autocomplete = "off"
	input.setAttribute("role", "combobox")
	input.setAttribute("aria-autocomplete", "list")
	input.setAttribute("aria-expanded", "false")
	input.setAttribute("aria-controls", list.id)

	let delay
	let request
	let active = -1
	let pendingKey
	const groups = new Map()

	function position() {
		const { top, bottom } = anchor.getBoundingClientRect()
		const viewport = window.visualViewport
		const start = viewport?.offsetTop ?? 0
		const header = document.querySelector(".mobile-bar")?.getBoundingClientRect().bottom ?? 0
		const above = top - Math.max(start, header)
		const below = start + (viewport?.height ?? innerHeight) - bottom
		const flip = above > below && below < 350
		popup.classList.toggle("above", flip)
		popup.style.setProperty("--room", Math.max(100, (flip ? above : below) - 16) + "px")
	}

	function highlight(index) {
		list.children[active]?.setAttribute("aria-selected", "false")
		active = index
		const item = list.children[index]
		if (!item) {
			input.removeAttribute("aria-activedescendant")
			return
		}
		item.setAttribute("aria-selected", "true")
		input.setAttribute("aria-activedescendant", item.id)
		item.scrollIntoView({ block: "nearest" })
	}

	function cancel() {
		clearTimeout(delay)
		request?.abort()
		pendingKey = null
		highlight(-1)
	}

	function close() {
		cancel()
		popup.hidden = true
		window.visualViewport?.removeEventListener("resize", position)
		input.setAttribute("aria-expanded", "false")
		restore()
	}

	function option(content, action) {
		const item = element("div", "timer-option")
		item.id = list.id + "-" + list.childElementCount
		item.setAttribute("role", "option")
		item.setAttribute("aria-selected", "false")
		item.append(...content)
		item.addEventListener("click", action)
		list.append(item)
		return item
	}

	async function search(offset = 0) {
		const limit = projectsOnly() ? 50 : 10
		const before = list.childElementCount
		const query = { q: input.value.trim().replace(/\s+/g, " "), offset, limit, projects_only: Number(projectsOnly()) }
		const controller = new AbortController()
		request = controller
		status.textContent = "Searching…"
		try {
			const page = await load(query, controller.signal)
			if (controller.signal.aborted || !anchor.isConnected) return
			for (const row of timerChoices(page, query.q)) option(optionLabel(row, groups), () => {
				select(row)
				close()
			})
			if (page.more) {
				const next = option(["Show more results"], () => {
					cancel()
					next.remove()
					search(offset + limit)
				})
			}
			status.textContent = ""
			if (!list.childElementCount) {
				status.textContent = query.projects_only ? "No matching projects" :
					query.q ? "No matches. You can use this as a new description." : "Type a description to start tracking."
			}
			if (pendingKey === "Enter") list.firstElementChild?.click()
			else if (offset && list.children[before]) highlight(before)
			else if (pendingKey && list.childElementCount) highlight(pendingKey === "ArrowDown" ? 0 : list.childElementCount - 1)
		} catch {
			if (!controller.signal.aborted) status.textContent = query.projects_only ? "Project search unavailable." :
				"Suggestions unavailable. You can still enter a description."
		}
	}

	function open(wait = 0) {
		cancel()
		if (standalone && popup.hidden && !wait) {
			if (input.value) input.placeholder = input.value
			input.value = ""
		}
		groups.clear()
		list.replaceChildren()
		popup.scrollTop = 0
		status.textContent = "Searching…"
		popup.hidden = false
		position()
		window.visualViewport?.addEventListener("resize", position)
		input.setAttribute("aria-expanded", "true")
		delay = setTimeout(search, wait)
	}

	popup.addEventListener("mousedown", event => event.preventDefault())
	toggle.addEventListener("click", () => {
		if (!popup.hidden) return close()
		input.focus()
		if (popup.hidden) open()
	})
	input.addEventListener("focus", () => open())
	input.addEventListener("click", () => { if (popup.hidden) open() })
	input.addEventListener("input", () => open(140))
	// A live refresh moves the form and returns focus in the same turn.
	input.addEventListener("blur", () => queueMicrotask(() => {
		if (document.activeElement !== input) close()
	}))
	input.form.addEventListener("submit", close)
	input.addEventListener("keydown", event => {
		if (event.isComposing) return
		if (event.key === "ArrowDown" || event.key === "ArrowUp") {
			event.preventDefault()
			if (popup.hidden) open()
			const count = list.childElementCount
			if (!count) pendingKey = event.key
			else if (event.key === "ArrowDown") highlight((active + 1) % count)
			else highlight(active <= 0 ? count - 1 : active - 1)
		} else if (!popup.hidden && event.key === "Escape") {
			event.preventDefault()
			close()
		} else if (!popup.hidden && event.key === "Enter") {
			event.preventDefault()
			if (active >= 0) list.children[active].click()
			else if (projectsOnly() && input.value.trim()) {
				if (list.firstElementChild) list.firstElementChild.click()
				else pendingKey = "Enter"
			} else close()
		}
	})
	return { open, close }
}
