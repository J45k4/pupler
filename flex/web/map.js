// The same Web Mercator projection is used with and without a base map.
// A private view never requests third-party tiles until the user opts in.
window.puplerMap = (() => {
	let cleanup = () => {}
	const clamp = (x, low, high) => Math.min(high, Math.max(low, x))
	const project = point => {
		const lat = clamp(point.latitude, -85.05112878, 85.05112878) * Math.PI / 180
		return { ...point, x: (point.longitude + 180) / 360, y: (1 - Math.asinh(Math.tan(lat)) / Math.PI) / 2 }
	}
	const latitude = y => Math.atan(Math.sinh(Math.PI * (1 - y * 2))) * 180 / Math.PI
	const longitude = x => ((x % 1 + 1) % 1) * 360 - 180

	function mount(view, notice) {
		const locate = view.querySelector("[data-locate]")
		if (locate) locate.onclick = () => {
			if (!navigator.geolocation) { notice("Location services are unavailable.", true); return }
			navigator.geolocation.getCurrentPosition(({ coords, timestamp }) => {
				for (const [field, value] of Object.entries({ latitude: coords.latitude, longitude: coords.longitude, altitude: coords.altitude, accuracy: coords.accuracy })) {
					locate.form.elements[field].value = value ?? ""
				}
				const recorded = locate.form.elements.recorded_at
				recorded.dataset.iso = new Date(timestamp).toISOString()
				recorded.dataset.display = recorded.value = new Intl.DateTimeFormat("fi-FI", { dateStyle: "short", timeStyle: "short", hourCycle: "h23" }).format(timestamp).replace(" klo ", " ")
				locate.form.dataset.draft = "true"
			}, error => notice(error.message, true), { timeout: 10000 })
		}
		const canvas = view.querySelector("canvas[data-map]")
		if (!canvas) return
		const ctx = canvas.getContext("2d")
		const note = view.querySelector("[data-map-note]")
		const hint = note.textContent
		const images = new Map()
		let width, height, zoom = 2, cx = .5, cy = .5
		let points = [], tiles = false, disposed = false, drag = null, frame = 0
		function redraw() {
			if (!disposed && !frame) frame = requestAnimationFrame(draw)
		}
		function fit() {
			if (!points.length) { zoom = 2; cx = .5; cy = .5; redraw(); return }
			let xmin = 1, xmax = 0, ymin = 1, ymax = 0
			for (const { x, y } of points) {
				xmin = Math.min(xmin, x)
				ymin = Math.min(ymin, y)
				xmax = Math.max(xmax, x)
				ymax = Math.max(ymax, y)
			}
			cx = (xmin + xmax) / 2
			cy = (ymin + ymax) / 2
			const scale = Math.min((width - 100) / (xmax - xmin || .00001), (height - 90) / (ymax - ymin || .00001))
			zoom = clamp(Math.floor(Math.log2(Math.max(1, scale) / 256)), 0, 16)
			redraw()
		}
		function baseMap(left, top) {
			const n = 2 ** zoom
			for (let j = Math.max(0, Math.floor(top / 256)); j < n && j * 256 < top + height; j++) {
				for (let i = Math.floor(left / 256); i * 256 < left + width; i++) {
					const key = zoom + "/" + ((i % n + n) % n) + "/" + j
					if (!images.has(key)) {
						if (images.size >= 80) images.delete(images.keys().next().value)
						const image = new Image()
						// OSM needs a Referer. Send only the site origin for these
						// opt-in tiles, never a track ID or the page's query string.
						image.referrerPolicy = "strict-origin"
						image.crossOrigin = "anonymous"
						image.onload = redraw
						image.onerror = () => { if (!disposed) note.textContent = "Street tiles unavailable. Your points are still visible." }
						image.src = "https://tile.openstreetmap.org/" + key + ".png"
						images.set(key, image)
					}
					const image = images.get(key)
					if (image.complete && image.naturalWidth) ctx.drawImage(image, Math.round(i * 256 - left), Math.round(j * 256 - top), 256, 256)
				}
			}
		}
		function draw() {
			frame = 0
			const size = 256 * 2 ** zoom
			const left = cx * size - width / 2
			const top = cy * size - height / 2
			ctx.fillStyle = "#ebf1e7"
			ctx.fillRect(0, 0, width, height)
			ctx.lineWidth = 1
			ctx.strokeStyle = "#d6dfd0"
			ctx.fillStyle = "#627869"
			ctx.font = "12px system-ui"
			for (let x = 128 - (left % 128); x < width; x += 128) {
				ctx.beginPath()
				ctx.moveTo(x, 0)
				ctx.lineTo(x, height)
				ctx.stroke()
				ctx.fillText(longitude((x + left) / size).toFixed(4) + "°", x + 5, height - 8)
			}
			for (let y = 96 - (top % 96); y < height; y += 96) {
				ctx.beginPath()
				ctx.moveTo(0, y)
				ctx.lineTo(width, y)
				ctx.stroke()
				ctx.fillText(latitude((y + top) / size).toFixed(4) + "°", 6, y - 5)
			}
			if (tiles) baseMap(left, top)
			let last
			for (const p of points) {
				p.px = Math.round(p.x * size - left)
				p.py = Math.round(p.y * size - top)
				if (p.track_id && p.track_id === last?.track_id) {
					ctx.beginPath()
					ctx.moveTo(last.px, last.py)
					ctx.lineTo(p.px, p.py)
					ctx.strokeStyle = "#1f7464"
					ctx.lineWidth = 3
					ctx.stroke()
				}
				last = p
			}
			for (const p of points) {
				ctx.beginPath()
				ctx.arc(p.px, p.py, p.track_id ? 6 : 8, 0, Math.PI * 2)
				ctx.fillStyle = p.track_id ? "#1f7464" : "#b94e23"
				ctx.fill()
				ctx.lineWidth = 2.5
				ctx.strokeStyle = "white"
				ctx.stroke()
				if (points.length <= 30 && p.name) {
					const label = p.name.slice(0, 36)
					ctx.font = "bold 13px system-ui"
					ctx.lineJoin = "round"
					ctx.lineWidth = 4
					ctx.strokeText(label, p.px + 12, p.py + 4)
					ctx.fillStyle = "#302923"
					ctx.fillText(label, p.px + 12, p.py + 4)
				}
			}
		}
		function resize() {
			width = canvas.clientWidth
			height = canvas.clientHeight
			const ratio = Math.min(devicePixelRatio, 2)
			canvas.width = width * ratio
			canvas.height = height * ratio
			ctx.setTransform(ratio, 0, 0, ratio, 0, 0)
			redraw()
		}
		function changeZoom(delta) {
			zoom = clamp(zoom + delta, 0, 19)
			redraw()
		}
		for (const button of view.querySelectorAll("[data-map-action]")) button.onclick = () => {
			switch (button.dataset.mapAction) {
				case "fit": fit(); break
				case "in": changeZoom(1); break
				case "out": changeZoom(-1); break
				case "tiles":
					tiles = !tiles
					button.textContent = tiles ? "Hide street map" : "Show street map"
					view.querySelector(".map .actions a").hidden = !tiles
					note.textContent = hint
					redraw()
			}
		}
		const hit = e => points.find(p => Math.hypot(p.px - e.offsetX, p.py - e.offsetY) <= 13)
		canvas.onpointerdown = e => {
			if (e.button !== 0) return
			canvas.setPointerCapture(e.pointerId)
			drag = { x: e.offsetX, y: e.offsetY, cx, cy, moved: false }
		}
		canvas.onpointermove = e => {
			if (!drag) {
				const point = hit(e)
				canvas.style.cursor = point ? "pointer" : "crosshair"
				if (point) note.textContent = point.name || "Point " + point.id
				else note.textContent = hint
				return
			}
			const dx = e.offsetX - drag.x, dy = e.offsetY - drag.y
			if (Math.hypot(dx, dy) > 5) drag.moved = true
			if (!drag.moved) return
			const size = 256 * 2 ** zoom
			cx = clamp(drag.cx - dx / size, 0, 1)
			cy = clamp(drag.cy - dy / size, 0, 1)
			redraw()
		}
		canvas.onpointercancel = () => { drag = null }
		canvas.onpointerup = e => {
			const click = drag && !drag.moved
			drag = null
			if (!click) return
			const point = hit(e)
			if (point) { location.assign("/location-points/" + point.id); return }
			if (!canvas.dataset.add) return
			const url = new URL(canvas.dataset.add, location.href)
			const size = 256 * 2 ** zoom
			url.searchParams.set("latitude", latitude(clamp(cy + (e.offsetY - height / 2) / size, 0, 1)).toFixed(7))
			url.searchParams.set("longitude", longitude(cx + (e.offsetX - width / 2) / size).toFixed(7))
			location.assign(url)
		}
		canvas.onkeydown = e => {
			if (e.key === "+") changeZoom(1)
			if (e.key === "-") changeZoom(-1)
		}
		const observer = new ResizeObserver(resize)
		resize()
		observer.observe(canvas)
		cleanup = () => {
			disposed = true
			observer.disconnect()
			cancelAnimationFrame(frame)
			images.clear()
		}
		fetch(canvas.dataset.map).then(async response => {
			if (!response.ok) throw new Error()
			const data = await response.json()
			if (disposed) return
			points = (data.points ?? data).map(project)
			if (!points.length) note.textContent = "Click the map to add your first point."
			if (Array.isArray(data) && data.length === 500) note.textContent = "Showing the first 500 points. Open a track to see it in full."
			fit()
		}).catch(() => { note.textContent = "Could not load points." })
	}
	return { mount, dispose: () => cleanup() }
})()
