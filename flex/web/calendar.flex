import "records.flex";

// Calendar links carry a civil date and the current report filter. Only
// reconstruct local paths here, including when returning from the editor.
fn date_key(day) { return date_part(day * 86400000, "%04Y-%m-%d", 0); }

// Keep room for the previous and next month links at either calendar edge.
fn calendar_day(value, col) {
	let day = dt_day_number(value);
	if !dt_valid_day(day - 31) || !dt_valid_day(day + 31) { return field_error(col); }
	return day;
}

fn owner_query(owner) {
	if owner > 0 { return m_cat("&user_id=", m_int(owner)); }
	if !owner { return "&user_id=null"; }
	return "";
}

fn period_link(day, owner) {
	return m_cat("?date=", m_cat(date_key(day), owner_query(owner)));
}

fn calendar_link(day, owner) {
	return m_cat("/time/weekly", m_cat(period_link(day, owner), "&view=calendar"));
}

fn calendar_return() {
	let week = web_get("week");
	if !m_len(week) { return 0; }
	let day = calendar_day(week, "week");
	if problem { return 0; }
	return calendar_link(day, report_owner());
}

fn day_history(day, owner) {
	let range = m_cat(iso(midnight(day)), m_cat("&to=", iso(midnight(day + 1))));
	return m_cat("/time-entries?from=", m_cat(range, owner_query(owner)));
}

fn calendar_month(parent, begin, days, max, owner) {
	let card = box(parent, "card");
	let header = box(card, "card-heading");
	title(header, date_part(begin * 86400000, "%B %Y", 0));
	label(header, "Open a day to see its week");
	let grid = box(card, "month-grid");
	let i = 0;
	while i < 7 {
		node(grid, "span", "weekday", date_part((i + 4) * 86400000, "%a", 0));
		i = i + 1;
	}
	i = dt_weekday(begin % 7);
	while i { box(grid, 0); i = i - 1; }
	let value = first(days);
	let day = begin;
	let today = local_day(wall_ms());
	while value {
		let ms = j_value(value) * 1000;
		let cell = link(grid, 0, calendar_link(day, owner), "month-day");
		if today == day { attr(cell, "aria-current", "date"); }
		let description = m_cat(date_part(day * 86400000, "%a %-d.%-m.", 0), m_cat(" · ", duration(ms)));
		attr(cell, "title", description);
		attr(cell, "aria-label", description);
		node(cell, "strong", 0, date_part(day * 86400000, "%-d", 0));
		if ms {
			let clock = duration(ms);
			if ms < 60000 { node(cell, "span", "number", m_cat(m_int(ms / 1000), " s")); }
			else { node(cell, "span", "number", m_slice(clock, m_len(clock) - 3)); }
			let bar = node(cell, "progress", 0, 0);
			attr(bar, "max", m_int(max));
			attr(bar, "value", m_int(j_value(value)));
			attr(bar, "aria-label", description);
		}
		day = day + 1;
		value = next(value);
	}
	return card;
}

fn calendar_entry(parent, raw, day, owner, start, end) {
	let query = m_cat("?week=", m_cat(date_key(day), owner_query(owner)));
	let path = m_cat(detail_route("time_entries", word(raw, 0)), query);
	let entry = link(parent, 0, path, "week-entry");
	if word(raw, 1) == user_id() { attr(entry, "data-keep-entry", m_int(word(raw, 0))); }
	attr(entry, "data-start", j_signed(start));
	attr(entry, "data-end", j_signed(end));
	let project = 0;
	if can("projects:read") { project = raw_by_id("projects", word(raw, 2)); }
	let name = word(project, 2);
	if !name { name = "No project"; }
	let text = word(raw, 3);
	if !m_len(text) { text = name; }
	let times = m_cat(date_part(start, "%H:%M", 1), m_cat("–", date_part(end, "%H:%M", 1)));
	let detail = m_cat(name, m_cat(" · ", times));
	if owner < 0 && word(raw, 1) != user_id() {
		let user = word(raw_by_id("users", word(raw, 1)), 1);
		if user { detail = m_cat(user, m_cat(" · ", detail)); }
	}
	attr(entry, "title", m_cat(text, m_cat(" · ", detail)));
	if word(project, 3) { attr(entry, "data-color", word(project, 3)); }
	if !word(raw, 5) { attr(entry, "data-running", ""); }
	node(entry, "strong", 0, text);
	label(entry, detail);
	return entry;
}

fn calendar_week(parent, begin, days, owner, entries) {
	let card = box(parent, "card week-card");
	let header = box(card, "card-heading");
	title(header, "Week calendar");
	note(header, "Drag to select a time range or use + to add an entry.");
	let scroll = box(card, "week-scroll");
	attr(scroll, "data-calendar", mono_resource_url("/calendar.js", calendar_js));
	let grid = box(scroll, "week-grid");
	let heads = box(grid, "week-heads");
	box(heads, "week-corner");
	let columns = box(grid, "week-columns");
	let axis = box(columns, "week-axis");
	let hour = 0;
	while hour < 24 {
		label(axis, m_cat(pad(hour, 2), ":00"));
		hour = hour + 1;
	}
	let value = first(days);
	let day = begin;
	let now = wall_ms();
	let focus = choose_day();
	let hidden = 0;
	let shown = 0;
	while value && !problem {
		let from = midnight(day);
		let to = midnight(day + 1);
		let head = box(heads, "week-heading");
		let text = date_part(day * 86400000, "%a %-d.%-m.", 0);
		if focus == day { attr(head, "data-focus", ""); }
		if local_day(now) == day { attr(head, "aria-current", "date"); }
		link(head, text, day_history(day, owner), "week-date");
		let query = m_cat("/time-entries/new?week=", m_cat(date_key(day), owner_query(owner)));
		let start = m_cat("&started_at=", iso(civil_hour(day, 9)));
		let end = m_cat("&ended_at=", iso(civil_hour(day, 10)));
		if can("time:write") {
			let add = link(head, "+", m_cat(query, m_cat(start, end)), "week-add");
			attr(add, "aria-label", m_cat("Add entry on ", text));
		}
		label(head, duration(j_value(value) * 1000));
		let column = box(columns, "week-day");
		attr(column, "data-from", j_signed(from));
		attr(column, "data-to", j_signed(to));
		if can("time:write") { attr(column, "data-create", query); }
		if to - from != 86400000 {
			// A clock change makes the regular hour axis disagree with this
			// column. Label each actual hour, including both repeated hours.
			let ms = from;
			let ticks = box(column, "week-offset");
			while ms < to {
				let tick = label(ticks, date_part(ms, "%H:%M", 1));
				attr(tick, "title", date_part(ms, "%H:%M %z", 1));
				ms = ms + 3600000;
			}
		}
		let i = size_of(entries);
		while i > 0 && !problem {
			i = i - 1;
			let info = item_at(entries, i);
			let raw = load64(info);
			let a = load64(info + 8);
			let b = load64(info + 16);
			if !word(raw, 5) { b = now; }
			if a < from { a = from; }
			if b > to { b = to; }
			if a < b && (owner < 0 || word(raw, 1) == owner) {
				if shown < 250 {
					calendar_entry(column, raw, day, owner, a, b);
					shown = shown + 1;
				} else { hidden = hidden + 1; }
			}
		}
		day = day + 1;
		value = next(value);
	}
	if hidden { note(card, "Showing 250 blocks. Open any day heading to browse all entries."); }
	return card;
}
