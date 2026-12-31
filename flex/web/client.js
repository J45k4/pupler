// The server owns the page and its permissions. SSE only announces a
// revision. Always fetch a fresh, session-scoped view before showing data.
(() => {
	const root = () => document.querySelector("[data-user]")
	const message = document.querySelector("#message")
	let timeout
	function notice(text, error = false) {
		clearTimeout(timeout)
		message.textContent = text
		message.classList.toggle("error", error)
		message.hidden = !text
		if (text) timeout = setTimeout(() => { message.hidden = true }, error ? 8000 : 2400)
	}

	const date = new Intl.DateTimeFormat("fi-FI", { day: "numeric", month: "numeric", year: "numeric" })
	const time = new Intl.DateTimeFormat("fi-FI", { hour: "2-digit", minute: "2-digit", hourCycle: "h23" })
	function updateZone() {
		const name = date.resolvedOptions().timeZone
		if (!/^[\w+/\-]{1,120}$/.test(name)) return
		const cookie = "pupler_flex_tz=" + name
		try {
			const matches = () => document.cookie.split(/;\s*/).includes(cookie)
			if (matches()) return
			document.cookie = cookie + "; Path=/; SameSite=Strict; Max-Age=31536000" + (location.protocol === "https:" ? "; Secure" : "")
			if (matches() && /^\/(time\/|time-entries|spending|receipts|inventory\/expirations)/.test(location.pathname)) refresh()
		} catch { /* Dates still display in local time when cookies are disabled. */ }
	}
	function format(value, kind) {
		if (!value) return ""
		const d = new Date(kind === "day" ? value + "T12:00:00" : value)
		if (Number.isNaN(d.getTime())) return value
		const clock = time.format(d).replace(".", ":")
		const precise = clock + (d.getSeconds() ? ":" + String(d.getSeconds()).padStart(2, "0") : "")
		if (kind === "clock") return precise
		if (kind === "instant") return date.format(d) + " " + precise
		return date.format(d) + (kind === "datetime" ? " " + clock : "")
	}

	function readDate(el) {
		if (!el.value.trim()) return ""
		if (el.value === el.dataset.display) return el.dataset.iso
		const parts = /^(\d{1,2})\.(\d{1,2})\.(\d{4})(?:\s+(\d{1,2})[:.](\d{2})(?::(\d{2}))?)?$/.exec(el.value.trim())
		if (!parts) throw new Error("Enter a date as d.m.yyyy and time as hh:mm.")
		const [, day, month, year, hour, minute, seconds] = parts.map(value => Number(value || 0))
		// The multi-argument Date constructor maps years 00–99 to 1900–1999.
		const d = new Date(0)
		d.setFullYear(year, month - 1, day)
		d.setHours(hour, minute, seconds, 0)
		if (!year || d.getFullYear() !== year || d.getMonth() + 1 !== month || d.getDate() !== day || d.getHours() !== hour || d.getMinutes() !== minute || d.getSeconds() !== seconds) throw new Error("Check the date and time.")
		if (el.dataset.date === "day") return [year, month, day].map((x, i) => String(x).padStart(i ? 2 : 4, "0")).join("-")
		return d.toISOString()
	}

	function tick() {
		for (const el of document.querySelectorAll("[data-timer]")) {
			const seconds = Math.max(0, Math.floor((Date.now() - Date.parse(el.dataset.timer)) / 1000))
			el.textContent = [Math.floor(seconds / 3600), Math.floor(seconds / 60) % 60, seconds % 60].map(n => String(n).padStart(2, "0")).join(":")
		}
	}

	function mountCalendar(view, scroll) {
		const week = view.querySelector("[data-calendar]")
		if (!week) return
		import(week.dataset.calendar).then(module => {
			if (week.isConnected) module.mount(week, scroll)
		}).catch(() => notice("Could not load the calendar. Use a day heading to open its entries.", true))
	}

	function prepare(view) {
		for (const el of view.querySelectorAll("time[datetime]")) el.textContent = format(el.dateTime, el.dataset.format)
		for (const el of view.querySelectorAll("input[data-date]")) {
			el.dataset.iso = el.value
			el.dataset.display = el.value = format(el.value, el.dataset.date === "datetime" && el.form?.querySelector("[data-duration]") ? "instant" : el.dataset.date)
		}
		for (const link of view.querySelectorAll("[data-page]")) {
			const url = new URL(location.href)
			url.searchParams.set(link.dataset.pageName || "page", link.dataset.page)
			link.href = url.href
		}
	}

	// The next page is also a regular link, including the current filters.
	// Only attach its rows if they still belong to this session and revision.
	const todoObserver = window.IntersectionObserver && new IntersectionObserver(entries => {
		for (const entry of entries) if (entry.isIntersecting) loadTodos(entry.target)
	}, { rootMargin: "240px 0px", scrollMargin: "200px 0px" })

	async function loadTodos(link) {
		if (!link.isConnected || link.hasAttribute("aria-busy")) return
		todoObserver?.unobserve(link)
		link.setAttribute("aria-busy", "true")
		link.textContent = "Loading tasks…"
		try {
			const response = await fetch(link.href, { cache: "no-store", signal: AbortSignal.timeout?.(15000) })
			if (!link.isConnected) return
			if (response.redirected || response.status === 403 || response.status === 404) { await refresh(); return }
			if (!response.ok) throw new Error()
			const page = new DOMParser().parseFromString(await response.text(), "text/html")
			if (!link.isConnected) return
			const incoming = page.querySelector("[data-user]")
			const current = root()
			if (!incoming) throw new Error()
			if (["user", "account", "access", "revision"].some(key => incoming.dataset[key] !== current.dataset[key])) {
				await refresh()
				return
			}
			const feed = incoming.querySelector("[data-todo-list]")
			const batch = feed?.querySelector("[data-todo-page]")
			if (feed?.dataset.todoList !== link.parentElement.dataset.todoList || batch?.dataset.todoPage !== link.dataset.moreTodos) throw new Error()
			prepare(batch)
			const more = feed.querySelector("[data-more-todos]")
			if (!link.nextElementSibling && more) {
				link.after(more)
				todoObserver?.observe(more)
			}
			const focused = document.activeElement === link
			link.replaceWith(batch)
			if (focused) batch.querySelector("input[type=checkbox], a")?.focus({ preventScroll: true })
		} catch { /* A failed request can be retried from the same link. */ }
		finally {
			if (link.isConnected) {
				link.removeAttribute("aria-busy")
				link.textContent = "Couldn’t load tasks. Retry"
			}
		}
	}

	// A live update can move tasks between sections or revoke access. Keep
	// the space of previously loaded batches, then fetch only those in view.
	function keepTodoPositions(incoming) {
		const positions = new Map()
		for (const old of root().querySelectorAll("[data-todo-list]")) {
			const id = old.dataset.todoList
			const feed = incoming.querySelector('[data-todo-list="' + id + '"]')
			if (!feed) continue
			positions.set(id, old.scrollTop)
			const more = feed.querySelector("[data-more-todos]")
			if (!more) continue
			const url = new URL(more.getAttribute("href"), location.href)
			for (const batch of old.querySelectorAll("[data-todo-page]")) {
				if (batch.dataset.todoPage !== more.dataset.moreTodos) continue
				const slot = more.cloneNode(true)
				slot.dataset.todoPage = batch.dataset.todoPage
				slot.style.height = batch.getBoundingClientRect().height + "px"
				more.before(slot)
				if (slot.dataset.todoPage === feed.dataset.todoPages) { more.remove(); break }
				more.dataset.moreTodos = Number(slot.dataset.todoPage) + 1
				url.searchParams.set("page", more.dataset.moreTodos)
				more.href = url.href
			}
		}
		return positions
	}

	function mountTodos(view, positions) {
		todoObserver?.disconnect()
		for (const feed of view.querySelectorAll("[data-todo-list]")) {
			feed.scrollTop = positions?.get(feed.dataset.todoList) ?? 0
			for (const link of feed.querySelectorAll("[data-more-todos]")) todoObserver?.observe(link)
		}
	}

	// Keep local drafts across updates in another tab. Match by action,
	// method and immutable parent ID so a draft cannot jump to another list.
	function draftKey(form) {
		// Quick actions and history rows post to the same start endpoint.
		if (form.hasAttribute("data-timer-start")) return "timer-start"
		const parent = form.querySelector('input[type="hidden"][name$="_list_id"]')
		return JSON.stringify([form.dataset.action, form.dataset.method, parent?.value])
	}

	function mountUpdates(card) {
		if (!card) return
		const check = card.querySelector("[data-check-update]")
		const install = card.querySelector("[data-install-update]")
		const message = card.querySelector('[role="status"]')
		const progress = card.querySelector("progress")
		const stages = {
			checking: "Checking for updates…",
			starting: "Starting the update…",
			downloading: "Downloading the release…",
			verifying: "Verifying the download…",
			backing_up: "Backing up Pupler data…",
			restarting: "Restarting Pupler…"
		}
		let offer
		let reconnectUntil = 0
		function show(text, busy = false, percent = 0) {
			if (text !== message.textContent) message.textContent = text
			check.disabled = busy
			install.hidden = busy || !offer
			progress.hidden = !busy
			if (percent) progress.value = percent
			else progress.removeAttribute("value")
		}
		async function status(action) {
			if (!card.isConnected) return
			const start = action === "install"
			const options = { cache: "no-store", signal: AbortSignal.timeout?.(15000) }
			if (start) {
				options.method = "POST"
				options.headers = { "X-Pupler-CSRF": offer.csrf }
				reconnectUntil = Date.now() + 120000
			}
			offer = null
			if (action) show(start ? stages.starting : stages.checking, true)
			try {
				const response = await fetch(action === "check" ? "/api/update?check=1" : "/api/update", options)
				if (response.status === 401 || (response.status === 403 && !start)) { location.reload(); return }
				if (response.status === 403) { show("Check for updates again to confirm the current release."); return }
				if (response.status >= 500) throw new Error()
				const info = await response.json()
				if (!response.ok) { show(info.error || "Check for updates again."); return }
				if (start) { setTimeout(status, 500); return }
				if (info.version !== card.dataset.updates) { location.reload(); return }
				const phase = info.status?.phase
				if (stages[phase]) {
					if (phase !== "checking") reconnectUntil = Date.now() + 120000
					show(stages[phase], true, info.status.progress)
					setTimeout(status, 1000)
					return
				}
				reconnectUntil = 0
				if (info.check_error) show(info.check_error)
				else if (phase === "failed") show("Update failed. Check update.log in the installation directory.")
				else if (phase === "complete") show("Pupler was updated successfully.")
				else if (info.available) {
					offer = info
					show("Pupler " + info.latest + " is available.")
				} else if (info.latest) show("Pupler is up to date.")
				else show("Check for a newer version of Pupler.")
			} catch {
				// Only retry status reads. The service may have stopped before replying to the POST.
				if (Date.now() < reconnectUntil) {
					show("Reconnecting to Pupler…", true)
					setTimeout(status, 2000)
				} else show("Could not reach Pupler. Check the service and try again.")
			}
		}
		check.onclick = () => status("check")
		install.onclick = () => {
			if (offer && confirm("Update Pupler to " + offer.latest + "? Pupler will briefly stop for a backup and restart for everyone.")) status("install")
		}
		check.disabled = true
		status()
	}

	let refreshing = false
	let pending = false
	let submitting = 0
	let dragging = null
	let destination = null
	async function refresh() {
		pending = true
		if (refreshing || submitting || dragging || document.hidden) return
		refreshing = true
		try {
			while (pending && !submitting) {
				pending = false
				const response = await fetch(location.href, { cache: "no-store" })
				if (response.redirected) { location.replace(response.url); return }
				if (response.status === 403 || response.status === 404) { location.replace("/"); return }
				if (!response.ok) throw new Error("Could not refresh the page.")
				const page = new DOMParser().parseFromString(await response.text(), "text/html")
				const incoming = page.querySelector("[data-user]")
				if (!incoming || incoming.dataset.user !== root().dataset.user || incoming.dataset.account !== root().dataset.account) {
					location.reload()
					return
				}
				if (submitting || dragging) { pending = true; break }
				prepare(incoming)
				for (const branch of incoming.querySelectorAll("details[data-branch]")) {
					const previous = root().querySelector('details[data-branch="' + branch.dataset.branch + '"]')
					if (previous) branch.open = previous.open
				}
				const columns = new Map([...root().querySelectorAll(".receipt-column")].map(c => [c.dataset.dest, c.scrollTop]))
				const sameAccess = incoming.dataset.access === root().dataset.access
				const todoPositions = sameAccess ? keepTodoPositions(incoming) : null
				const drafts = new Map(sameAccess ? [...root().querySelectorAll("form[data-draft]")].map(f => [draftKey(f), f]) : [])
				const focused = document.activeElement
				const cursor = focused?.selectionStart
				// A cleared quick-add field still needs its own list's form after a refresh.
				if (sameAccess && focused?.hasAttribute("data-keep-focus")) drafts.set(draftKey(focused.form), focused.form)
				for (const f of incoming.querySelectorAll("form")) {
					const draft = drafts.get(draftKey(f))
					if (!draft) continue
					draft.elements.namedItem("token").value = f.elements.namedItem("token").value
					f.replaceWith(draft)
				}
				const scroll = root().querySelector(".sidebar")?.scrollTop ?? 0
				const week = root().querySelector("[data-calendar]")
				const position = week && { left: week.scrollLeft, top: week.scrollTop }
				// Keep the checked release and its polling loop across live page refreshes.
				const updates = root().querySelector("[data-updates]")
				const nextUpdates = incoming.querySelector("[data-updates]")
				if (updates && nextUpdates) {
					if (updates.dataset.updates !== nextUpdates.dataset.updates) { location.reload(); return }
					nextUpdates.replaceWith(updates)
				}
				window.puplerMap.dispose()
				root().replaceWith(incoming)
				mountTodos(incoming, todoPositions)
				if (!updates) mountUpdates(nextUpdates)
				for (const column of incoming.querySelectorAll(".receipt-column")) column.scrollTop = columns.get(column.dataset.dest) ?? 0
				mountCalendar(incoming, position)
				window.puplerDevice?.refresh()
				window.puplerMap.mount(incoming, notice)
				const sidebar = incoming.querySelector(".sidebar")
				if (sidebar) sidebar.scrollTop = scroll
				if (focused?.isConnected) {
					focused.focus({ preventScroll: true })
					if (cursor != null) focused.setSelectionRange(cursor, cursor)
				}
				tick()
			}
		} catch (error) {
			notice(error.message, true)
		} finally { refreshing = false }
	}

	// Only accept a drag started by this document. The same application
	// actions and permission checks also handle moves from an edit form.
	function highlight(target) {
		if (target === destination) return
		destination?.classList.remove("drop-target")
		destination = target
		target?.classList.add("drop-target")
	}

	function dropTarget(event) {
		if (!dragging) return null
		const target = event.target.closest("[data-drop]")
		const kind = dragging.dataset.move === "receipts" ? "group" : "container"
		return target?.dataset.drop === kind && target !== dragging ? target : null
	}

	document.addEventListener("dragstart", event => {
		dragging = event.target.closest("[data-move]")
		if (!dragging) return
		event.dataTransfer.clearData()
		event.dataTransfer.setData("application/x-pupler", dragging.dataset.move)
		event.dataTransfer.effectAllowed = "move"
	})
	document.addEventListener("dragover", event => {
		highlight(dropTarget(event))
		if (!destination) return
		event.preventDefault()
		event.dataTransfer.dropEffect = "move"
	})
	document.addEventListener("dragend", () => {
		highlight(null)
		dragging = null
		if (pending) refresh()
	})
	document.addEventListener("drop", async event => {
		const target = dropTarget(event)
		if (!target) return
		event.preventDefault()
		const { move, record } = dragging.dataset
		const field = { receipts: "group_id", "inventory-items": "container_id", "inventory-containers": "parent_container_id" }[move]
		const body = new URLSearchParams({
			action: "/api/" + move + "/" + record, _method: "PATCH",
			token: root().querySelector("input[name=token]").value,
			[field]: target.dataset.dest === "0" ? "" : target.dataset.dest,
		})
		highlight(null)
		dragging = null
		submitting++
		try {
			const response = await fetch("/action", { method: "POST", headers: { Accept: "application/json" }, body })
			if (!response.ok) throw new Error((await response.json()).error || "Could not move.")
			const branch = target.closest("details")
			if (branch) branch.open = true
			notice("Moved")
			pending = true
		} catch (error) {
			notice(error.message, true)
		} finally {
			submitting--
			if (pending) refresh()
		}
	})

	function suggestDescriptions(el) {
		const project = el?.form?.elements.project_id
		if (!el?.list || !project) return
		const projectId = project.value
		const q = el.value
		clearTimeout(el.searchDelay)
		el.list.replaceChildren()
		if (!projectId) return
		el.searchDelay = setTimeout(async () => {
			const params = new URLSearchParams({ view: "descriptions", project_id: projectId, q, user_id: root().dataset.user })
			try {
				const response = await fetch("/api/time-entries?" + params)
				if (!response.ok) return
				const rows = await response.json()
				if (!el.isConnected || q !== el.value || project.value !== projectId) return
				el.list.replaceChildren(...rows.map(row => new Option(row.text, row.text)))
			} catch { /* The timer also works without suggestions. */ }
		}, 200)
	}

	document.addEventListener("focusin", e => {
		if (e.target.hasAttribute("data-descriptions")) suggestDescriptions(e.target)
	})

	document.addEventListener("input", e => {
		const el = e.target
		if (el.form && !el.dataset.toggle) el.form.dataset.draft = "true"
		if (el.hasAttribute("data-descriptions")) suggestDescriptions(el)
		if (!el.dataset.lookup) return
		clearTimeout(el.searchDelay)
		el.searchDelay = setTimeout(async () => {
			const query = el.value
			try {
				const response = await fetch(el.dataset.lookup + "?limit=65&q=" + encodeURIComponent(query))
				if (!response.ok || query !== el.value) return
				const rows = await response.json()
				const select = el.previousElementSibling
				if (query !== el.value || !select) return
				const chosen = select.selectedOptions[0]
				const ungrouped = select.querySelector('option[value="null"]')
				select.length = 1
				if (ungrouped) select.add(ungrouped)
				if (chosen?.value && chosen !== ungrouped) select.add(new Option(chosen.text, chosen.value, false, true))
				for (const row of rows) {
					if (String(row.id) === chosen?.value) continue
					const name = row.name ?? row.store_name ?? row.product?.name ?? "#" + row.id
					select.add(new Option(row.client?.name ? name + " · " + row.client.name : name, row.id))
				}
			} catch { notice("Could not search.", true) }
		}, 250)
	})

	document.addEventListener("change", e => {
		const field = e.target
		const mode = field.form?.elements.access_mode
		if (mode && mode === field) {
			const full = mode.value === "admin"
			field.form.querySelector("[data-admin-note]").hidden = !full
			field.form.querySelector("[data-access-rules]").hidden = full
			const rules = mode.selectedOptions[0].dataset.rules
			if (rules) {
				for (const [name, value] of Object.entries(JSON.parse(rules))) field.form.elements["permission_" + name].value = value
			}
		} else if (mode && field.name.startsWith("permission_")) {
			mode.value = "custom"
		}
		if (e.target.name === "year") e.target.form.requestSubmit()
		if (e.target.name === "project_id") suggestDescriptions(e.target.form?.querySelector("[data-descriptions]"))
		if (e.target.dataset.toggle) e.target.form.requestSubmit()
	})

	document.addEventListener("submit", async e => {
		const form = e.target
		if (!form.dataset.action) return
		e.preventDefault()
		if (form.dataset.busy) return
		if (form.dataset.confirm && !confirm(form.dataset.confirm)) return
		const fields = new URLSearchParams(new FormData(form))
		fields.delete("_lookup")
		// Monolith accepts up to 64 form keys. Send all selected memberships
		// in one field, using the same structure as the admin API.
		const shares = []
		for (const key of [...fields.keys()]) {
			if (key.startsWith("share_")) {
				const [, type, id] = key.split("_")
				const role = fields.get(key)
				if (role) shares.push({ type, list_id: Number(id), role })
				fields.delete(key)
			}
			if (key.startsWith("permission_") && fields.get("access_mode") !== "custom") fields.delete(key)
		}
		if (shares.length) fields.set("shared_lists", JSON.stringify(shares))
		const check = form.querySelector("[data-toggle]")
		if (check) fields.set(check.name, check.name === "done" ? String(check.checked) : check.checked ? "2" : "1")
		if (form.dataset.action === "/filter" || form.dataset.action === "/report") {
			const url = new URL(location.href)
			url.searchParams.delete("page")
			const key = form.dataset.action === "/filter" ? "q" : "user_id"
			if (fields.has("newest")) {
				try {
					const day = readDate(form.elements.newest)
					if (day) {
						const next = new Date(day + "T12:00:00")
						next.setHours(24, 0, 0, 0)
						url.searchParams.set("before", next.toISOString())
					} else url.searchParams.delete("before")
				} catch (error) { notice(error.message, true); return }
			}
			for (const name of ["year", "group_id", key]) {
				if (!fields.has(name)) continue
				if (fields.get(name)) url.searchParams.set(name, fields.get(name))
				else url.searchParams.delete(name)
			}
			location.assign(url)
			return
		}
		if (form.hasAttribute("data-permissions")) fields.set("scope", fields.getAll("scope").join(" "))
		const task = form.querySelector("[data-keep-focus]")
		if (task) {
			// Typing over the submitted title starts a new draft, even if the text is identical.
			delete form.dataset.draft
			task.focus({ preventScroll: true })
			task.select()
		}
		form.dataset.busy = "true"
		submitting++
		try {
			for (const el of form.querySelectorAll("[data-date]")) fields.set(el.name, readDate(el))
			for (const el of form.querySelectorAll("[data-decimal]")) fields.set(el.name, el.value.trim().replace(",", "."))
			if (await window.puplerDevice?.submit(form, fields)) {
				delete form.dataset.draft
				for (const el of form.querySelectorAll("[data-clear]")) el.value = ""
				pending = true
				return
			}
			let body = fields
			let url = "/action"
			const headers = { Accept: "application/json" }
			if (form.hasAttribute("data-upload")) {
				url = form.dataset.action
				headers["X-Pupler-CSRF"] = fields.get("token")
				const files = [...form.elements.namedItem("file").files]
				if (!files.length || files.length > 32 || files.some(f => f.size > 10485760) || files.reduce((total, f) => total + f.size, 0) > 31457280) {
					throw new Error("Choose up to 32 pictures, at most 10 MiB each and 30 MiB in total.")
				}
				body = new FormData()
				for (const file of files) body.append("file", file)
			}
			const response = await fetch(url, { method: "POST", headers, body })
			const result = response.status === 204 ? {} : await response.json()
			if (!response.ok) throw new Error(result.error ?? "Could not save.")
			if (form.dataset.action === "/api/auth/logout") await window.puplerDevice?.deactivate()
			if (form.dataset.next) { location.assign(form.dataset.next.replace("@id", result.id)); return }
			if (!task) delete form.dataset.draft
			const invitation = form.dataset.action.endsWith("/invite") && result.url
			if (result.key || invitation) {
				const dialog = document.querySelector("#secret")
				dialog.querySelector("h2").textContent = result.key ? "Copy your new API key" : "Copy this invitation"
				dialog.querySelector("p").textContent = result.key ? "It will only be shown once." : "This one-use passkey invitation expires " + format(result.expires_at, "datetime") + "."
				dialog.querySelector("code").textContent = result.key || result.url
				dialog.showModal()
			}
			if (!form.dataset.draft) {
				for (const el of form.querySelectorAll("[data-clear],input[type=password]")) el.value = ""
			}
			if (!check && !result.key && !invitation) notice("Saved")
			pending = true
		} catch (error) {
			if (task) form.dataset.draft = "true"
			if (check) check.checked = !check.checked
			notice(error.message, true)
		} finally {
			delete form.dataset.busy
			submitting--
			if (pending) refresh()
		}
	})

	async function passkey(button) {
		if (location.hostname === "127.0.0.1") {
			const url = new URL(location.href)
			url.hostname = "localhost"
			location.assign(url)
			return
		}
		const action = button.dataset.passkey
		const base = action === "login" ? "/api/auth/passkey" : action === "add" ? "/api/auth/passkeys" : action
		const post = async (path, data) => {
			const res = await fetch(path, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(data) })
			const payload = await res.json()
			if (!res.ok) throw new Error(payload.error)
			return payload
		}
		button.disabled = true
		try {
			if (!window.PublicKeyCredential?.parseCreationOptionsFromJSON || !PublicKeyCredential.parseRequestOptionsFromJSON) throw new Error("This browser does not support passkeys on this origin.")
			const data = await post(base + "/options", {})
			if (action === "login") {
				const publicKey = PublicKeyCredential.parseRequestOptionsFromJSON(data.options)
				const credential = await navigator.credentials.get({ publicKey })
				await post(base + "/verify", { challenge_id: data.challenge_id, response: credential.toJSON() })
			} else {
				const publicKey = PublicKeyCredential.parseCreationOptionsFromJSON(data)
				const credential = await navigator.credentials.create({ publicKey })
				await post(action === "add" ? base : base + "/verify", { response: credential.toJSON() })
			}
			if (action === "add") { notice("Passkey added"); refresh() }
			else location.assign(document.querySelector(".sign-in form")?.dataset.next || "/")
		} catch (error) {
			notice(error.name === "NotAllowedError" ? "Passkey request cancelled or unavailable." : error.message, true)
		} finally { button.disabled = false }
	}

	async function providerChoices(button) {
		const form = button.form
		const id = form.elements.namedItem("integration_id").value
		if (!id) { notice("Choose an integration first.", true); return }
		button.disabled = true
		try {
			const res = await fetch("/api/external-integrations/" + id + "/clockify-options")
			const result = await res.json()
			if (!res.ok) throw new Error(result.error)
			if (form.elements.namedItem("integration_id").value !== id) return
			for (const type of ["user", "client", "project"]) {
				const input = form.elements.namedItem(type + "_ids")
				input.parentElement.querySelector("select")?.remove()
				const select = document.createElement("select")
				select.add(new Option("Add a " + type, ""))
				for (const row of result[type + "s"]) select.add(new Option(row.name, row.id))
				select.onchange = () => {
					if (!select.value) return
					const values = new Set(input.value.split(",").map(value => value.trim()).filter(Boolean))
					values.add(select.value)
					input.value = [...values].join(", ")
					input.dispatchEvent(new Event("input", { bubbles: true }))
					select.value = ""
				}
				input.after(select)
			}
		} catch (error) { notice(error.message, true) }
		finally { button.disabled = false }
	}

	function setInstant(el, ms) {
		const date = new Date(ms)
		if (!Number.isFinite(ms) || !(date.getUTCFullYear() >= 1 && date.getUTCFullYear() <= 9999)) throw new Error("Check the date and time.")
		el.dataset.iso = date.toISOString()
		el.dataset.display = el.value = format(el.dataset.iso, "instant")
		el.form.dataset.draft = "true"
	}

	function adjustTime(button) {
		const fields = button.form.elements
		try {
			if (button.dataset.previous) {
				setInstant(fields.started_at, Date.parse(button.dataset.previous))
			} else if (button.dataset.shift) {
				const field = fields[button.dataset.shift]
				const value = readDate(field)
				if (!value) throw new Error("Enter a time before adjusting it.")
				setInstant(field, Date.parse(value) + Number(button.dataset.minutes) * 60000)
			} else {
				const seconds = Number(button.dataset.seconds || button.form.querySelector("[data-duration]").value)
				if (!Number.isSafeInteger(seconds) || seconds < 1) throw new Error("Enter a positive duration in seconds.")
				setInstant(fields.ended_at, Date.parse(readDate(fields.started_at)) + seconds * 1000)
			}
			notice("")
		} catch (error) { notice(error.message, true) }
	}

	document.addEventListener("keydown", e => {
		if (e.key === "Enter" && e.target.hasAttribute("data-duration")) {
			e.preventDefault()
			adjustTime(e.target.form.querySelector('[data-seconds=""]'))
		}
	})

	document.addEventListener("click", e => {
		const more = e.target.closest("[data-more-todos]")
		if (more && !e.ctrlKey && !e.metaKey && !e.shiftKey && !e.altKey) {
			e.preventDefault()
			loadTodos(more)
			return
		}
		const adjust = e.target.closest("[data-shift], [data-seconds], [data-previous]")
		if (adjust) { adjustTime(adjust); return }
		const choices = e.target.closest("[data-options]")
		if (choices) { providerChoices(choices); return }
		const enroll = e.target.closest("[data-passkey]")
		if (enroll) { passkey(enroll); return }
		const menu = e.target.closest("[data-menu]")
		if (menu) {
			menu.setAttribute("aria-expanded", String(root().classList.toggle("menu-open")))
		} else if (!e.target.closest(".sidebar")) root().classList.remove("menu-open")
	})
	document.addEventListener("keydown", e => { if (e.key === "Escape") root().classList.remove("menu-open") })
	const secret = document.querySelector("#secret")
	secret.querySelector("button").onclick = () => secret.close()
	secret.onclose = () => { secret.querySelector("code").textContent = "" }
	prepare(root())
	mountTodos(root())
	mountUpdates(root().querySelector("[data-updates]"))
	mountCalendar(root())
	updateZone()
	window.puplerMap.mount(root(), notice)
	tick()
	setInterval(tick, 1000)
	if (root().dataset.user !== "0") {
		window.addEventListener("pupler-synced", refresh)
		const events = new EventSource("/events")
		events.onmessage = event => {
			if (event.data !== root().dataset.revision) refresh()
		}
		events.onerror = () => {
			if (events.readyState === EventSource.CLOSED) refresh()
		}
		document.addEventListener("visibilitychange", () => { if (!document.hidden) refresh() })
	}
})()
