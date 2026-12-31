// The vertical axis uses elapsed time from each local midnight. Dragging
// across a clock transition preserves the exact instants, including folds.
const minute = 60000
const hour = 60 * minute
const step = 15 * minute
const hourHeight = 62
const clock = new Intl.DateTimeFormat("fi-FI", { hour: "2-digit", minute: "2-digit", hourCycle: "h23" })

export function selectedRange(from, to, start, end) {
	const snap = value => Math.max(from, Math.min(to, from + Math.round((value - from) / step) * step))
	const a = snap(Math.min(start, end))
	const b = snap(Math.max(start, end))
	if (a !== b) return [a, b]
	const point = Math.min(a, to - step)
	return [point, Math.min(point + hour, to)]
}

// Give intersecting entries separate columns. A new group gets the full
// width again once every previous entry has finished.
export function calendarLanes(items) {
	const groups = []
	let group
	for (const item of [...items].sort((a, b) => a.start - b.start || b.end - a.end)) {
		if (!group || item.start >= group.end) {
			group = { end: item.end, entries: [], lanes: [] }
			groups.push(group)
		}
		const first = group.lanes.findIndex(end => end <= item.start)
		const lane = first < 0 ? group.lanes.length : first
		group.lanes[lane] = item.end
		group.end = Math.max(group.end, item.end)
		group.entries.push({ ...item, lane })
	}
	return groups.flatMap(g => g.entries.map(item => ({ ...item, count: g.lanes.length })))
}

const px = elapsed => (elapsed / hour * hourHeight) + "px"
const time = ms => clock.format(ms).replace(".", ":")

function select(column, from, to) {
	const at = e => from + (e.clientY - column.getBoundingClientRect().top) / hourHeight * hour
	let anchor
	let marker
	function draw(value) {
		const [a, b] = selectedRange(from, to, anchor, value)
		marker.style.top = px(a - from)
		marker.style.height = px(b - a)
		marker.textContent = "Add " + time(a) + "–" + time(b)
		const url = new URL(column.dataset.create, location.origin)
		url.searchParams.set("started_at", new Date(a).toISOString())
		url.searchParams.set("ended_at", new Date(b).toISOString())
		marker.href = url.href
	}
	column.addEventListener("pointerdown", e => {
		if (!e.isPrimary || e.button !== 0 || e.target.closest("a")) return
		e.preventDefault()
		column.closest(".week-grid").querySelector(".week-selection")?.remove()
		anchor = at(e)
		column.setPointerCapture(e.pointerId)
		marker = document.createElement("a")
		marker.draggable = false
		marker.style.pointerEvents = "none"
		marker.className = "week-selection"
		column.append(marker)
		draw(anchor)
	})
	column.addEventListener("pointermove", e => {
		if (column.hasPointerCapture(e.pointerId) && marker) draw(at(e))
	})
	column.addEventListener("pointercancel", () => { marker?.remove(); marker = null })
	column.addEventListener("pointerup", e => {
		if (!column.hasPointerCapture(e.pointerId) || !marker) return
		draw(at(e))
		marker.style.pointerEvents = "auto"
		marker.focus({ preventScroll: true })
	})
}

export function mount(scroll, previous) {
	scroll.style.setProperty("--hour-height", hourHeight + "px")
	let first = Infinity
	for (const column of scroll.querySelectorAll(".week-day")) {
		const from = Number(column.dataset.from)
		const to = Number(column.dataset.to)
		column.style.height = px(to - from)
		const blocks = Array.from(column.querySelectorAll(".week-entry"), element => {
			const start = Number(element.dataset.start)
			const end = Number(element.dataset.end)
			// A very short entry still needs a clickable label.
			const bottom = Math.max(end, start + 22 * minute)
			return { element, start, end: bottom }
		})
		for (const { element, start, end, lane, count } of calendarLanes(blocks)) {
			first = Math.min(first, start - from)
			element.style.top = px(start - from)
			element.style.height = px(end - start)
			element.style.left = (100 * lane / count) + "%"
			element.style.width = (100 / count) + "%"
			if (/^#[0-9a-f]{6}$/i.test(element.dataset.color)) element.style.setProperty("--project", element.dataset.color)
		}
		if (column.dataset.create) select(column, from, to)
	}
	scroll.classList.add("ready")
	const selected = scroll.querySelector("[data-focus]")
	if (!Number.isFinite(first)) first = 8 * hour
	scroll.scrollTop = previous?.top ?? Math.max(0, first / hour * hourHeight - 55)
	const axis = scroll.querySelector(".week-axis").clientWidth
	scroll.scrollLeft = previous?.left ?? Math.max(0, selected ? selected.offsetLeft - axis : 0)
}
