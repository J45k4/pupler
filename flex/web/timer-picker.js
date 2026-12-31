// Match the timer-options view against the saved and pending work on this device.
export function savedTimerOptions(data, { q = "", offset = 0, limit = 10, projects_only = false }) {
	const terms = q.trim().toLowerCase().split(/\s+/)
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
		if (title === phrase) return 0
		if (title.startsWith(phrase)) return 1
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

function optionLabel(row) {
	const text = element("span", "timer-option-text")
	text.append(element("strong", "", row.description || row.project))
	const detail = row.description ? projectLabel(row) : row.client
	if (detail) text.append(element("small", "", detail))
	return [icon(!row.description), text]
}

export function mountTimerPicker(form, load) {
	const input = form.elements.description
	if (input.hasAttribute("aria-controls")) return
	const project = form.elements.project_id
	const placeholder = input.placeholder
	const label = "Search clients, projects or descriptions, or type a new description"
	const field = element("div", "timer-field")
	const toggle = control("timer-toggle", "Show timer options")
	toggle.tabIndex = -1
	input.before(field)
	field.append(input, toggle)

	const assignment = element("div", "timer-assignment")
	const choose = control("timer-choose", "Choose project")
	const name = element("span", "", "Choose project")
	const remove = control("timer-remove", "Remove project")
	remove.textContent = "×"
	remove.hidden = true
	choose.append(icon(true), name)
	assignment.append(choose, remove)
	form.querySelector(".timer-controls").prepend(assignment)

	const popup = element("div", "timer-popup")
	const list = element("div", "timer-options")
	const status = element("div", "timer-hint")
	status.setAttribute("role", "status")
	list.id = "timer-options"
	list.setAttribute("role", "listbox")
	list.setAttribute("aria-label", "Timer options")
	popup.append(list, status)
	popup.hidden = true
	form.append(popup)
	input.autocomplete = "off"
	input.setAttribute("role", "combobox")
	input.setAttribute("aria-label", label)
	input.setAttribute("aria-autocomplete", "list")
	input.setAttribute("aria-expanded", "false")
	input.setAttribute("aria-controls", list.id)

	// A project-only search temporarily borrows the description field.
	// Restore its text even if the user tabs away or submits mid-search.
	let held = null
	let delay
	let request
	let active = -1
	let pendingKey

	function position() {
		const { top, bottom } = form.getBoundingClientRect()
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
		if (held !== null) {
			input.value = held
			held = null
			input.placeholder = project.value ? "What are you working on?" : placeholder
			input.setAttribute("aria-label", label)
		}
	}

	function assign(row) {
		project.value = row.project_id ?? ""
		name.textContent = row.project ? projectLabel(row) : "Choose project"
		choose.title = row.project ? "Change project · " + name.textContent : name.textContent
		choose.setAttribute("aria-label", choose.title)
		remove.hidden = !project.value
		input.placeholder = project.value ? "What are you working on?" : placeholder
		form.dataset.draft = "true"
	}

	function select(row) {
		if (held === null) input.value = row.description ?? ""
		close()
		assign(row)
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
		const limit = 10
		const before = list.childElementCount
		const query = { q: input.value.trim(), offset, limit, projects_only: Number(held !== null) }
		const controller = new AbortController()
		request = controller
		status.textContent = "Searching…"
		try {
			const page = await load(query, controller.signal)
			if (controller.signal.aborted || !form.isConnected) return
			for (const row of timerChoices(page, query.q)) option(optionLabel(row), () => select(row))
			if (page.more) {
				const next = option(["Show more results"], () => {
					cancel()
					next.remove()
					search(offset + limit)
				})
			}
			status.textContent = ""
			if (!list.childElementCount) {
				status.textContent = held !== null ? "No matching projects" :
					query.q ? "No matches. You can use this as a new description." : "Type a description to start tracking."
			}
			if (offset && list.children[before]) highlight(before)
			else if (pendingKey && list.childElementCount) highlight(pendingKey === "ArrowDown" ? 0 : list.childElementCount - 1)
		} catch {
			if (!controller.signal.aborted) status.textContent = "Suggestions unavailable. You can still enter a description."
		}
	}

	function open(wait = 0) {
		cancel()
		list.replaceChildren()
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
	remove.addEventListener("click", () => {
		close()
		assign({})
	})
	choose.addEventListener("click", () => {
		if (held !== null) return close()
		held = input.value
		input.value = ""
		input.placeholder = "Search clients or projects"
		input.setAttribute("aria-label", input.placeholder)
		input.focus()
		open()
	})
	input.addEventListener("focus", () => open())
	input.addEventListener("click", () => { if (popup.hidden) open() })
	input.addEventListener("input", () => open(140))
	input.addEventListener("blur", close)
	form.addEventListener("submit", close)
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
			else close()
		}
	})
}
