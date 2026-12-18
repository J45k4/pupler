import "queries.flex";

fn check_params(names) {
	let i = 0;
	while i < web_field_count {
		let col = load64(web_fields + i * 16);
		if !contains_word(names, col) { return field_error(col); }
		i = i + 1;
	}
	return 1;
}

fn nullable_id(id) { if !id { return nothing(); } return j_number(id); }
fn maybe_text(text) { if !text { return nothing(); } return j_text(text); }

fn add_total(row, col, amount) {
	let n = j_get(row, col);
	if !n { n = j_add(row, col, j_number(0)); }
	let sum = j_value(n) + amount;
	if sum < -9007199254740991 || sum > 9007199254740991 { return fail(400, "Report value out of range."); }
	store64(n + 8, sum);
	return sum;
}

// Each group is an object in the result array. A separate index keeps lookup
// independent of insertion order, including for large product catalogs.
fn buckets(array, capacity) {
	let size = 8;
	while size < capacity && size < 65536 { size = size * 2; }
	let p = m_take(16 + size * 8);
	store64(p, array);
	store64(p + 8, size - 1);
	let i = 0;
	while i < size { store64(p + 16 + i * 8, 0); i = i + 1; }
	return p;
}

fn group_by(index, id) {
	let hash = 2166136261;
	let i = 0;
	while load8(id + i) {
		hash = ((hash ^ load8(id + i)) * 16777619) & 0xffffffff;
		i = i + 1;
	}
	let slot = index + 16 + (hash & load64(index + 8)) * 8;
	let entry = load64(slot);
	while entry {
		if m_eq(load64(entry), id) { return load64(entry + 8); }
		entry = load64(entry + 16);
	}
	let row = j_object();
	entry = m_take(24);
	store64(entry, id);
	store64(entry + 8, row);
	store64(entry + 16, load64(slot));
	store64(slot, entry);
	if load64(index) { j_add(load64(index), 0, row); }
	return row;
}

fn array_len(array) {
	let n = 0;
	let row = first(array);
	while row { n = n + 1; row = next(row); }
	return n;
}

// Order summaries by currency, then descending total and label. Small arrays
// such as unit and currency totals only need the label.
fn group_order(a, b, amount, label) {
	if m_eq(amount, "group_id") {
		let ids = j_integer(a, amount) - j_integer(b, amount);
		if ids { return ids; }
	}
	let diff = compare(j_string(a, "currency"), j_string(b, "currency"));
	if !diff && amount { diff = j_integer(b, amount) - j_integer(a, amount); }
	if !diff && label { diff = compare(j_string(a, label), j_string(b, label)); }
	return diff;
}

fn sort_groups(array, amount, label) {
	let n = array_len(array);
	let width = 1;
	while width < n {
		let p = first(array);
		store64(array + 16, 0);
		store64(array + 40, 0);
		while p {
			let a = p;
			let left = 0;
			while p && left < width { left = left + 1; p = next(p); }
			let b = p;
			let right = 0;
			while p && right < width { right = right + 1; p = next(p); }
			while left || right {
				let item = 0;
				if left && (!right || group_order(a, b, amount, label) <= 0) {
					item = a;
					a = next(a);
					left = left - 1;
				} else {
					item = b;
					b = next(b);
					right = right - 1;
				}
				j_add(array, 0, item);
			}
		}
		width = width * 2;
	}
	return array;
}

fn report_period(from, to, range) {
	let row = j_object();
	if from < 0 { j_add(row, "from", nothing()); }
	else { j_add(row, "from", j_text(iso(from))); }
	j_add(row, "to", j_text(iso(to)));
	j_add(row, "range", j_text(range));
	return row;
}

fn report_end() {
	let text = web_get("to");
	if !m_len(text) { return wall_ms(); }
	let to = timestamp(text);
	if to < 0 { return field_error("to"); }
	return to;
}

fn report_start(to, days) {
	let range = web_get("range");
	let start = web_get("from");
	if m_len(range) {
		if !m_eq(range, "all") || m_len(start) || m_len(web_get("days")) { return field_error("range"); }
		return -1;
	}
	if m_len(start) {
		let from = timestamp(start);
		if m_len(web_get("days")) || from < 0 || from > to { return field_error("from"); }
		return from;
	}
	if !days { return -1; }
	days = number_param("days", days, 3660);
	if days < 1 { return field_error("days"); }
	let from = to - days * 86400000;
	if from < 0 { return 0; }
	return from;
}

fn report_owner() {
	let user = web_get("user_id");
	if !m_len(user) {
		if admin() { return -1; }
		return user_id();
	}
	let id = 0;
	if !m_eq(user, "null") {
		id = m_number(user);
		if id <= 0 { return field_error("user_id"); }
	}
	if !admin() && id != user_id() { return denied(); }
	return id;
}

fn record_duration(projects, clients, id, seconds) {
	let project = group_by(projects, m_int(id));
	let fresh = !first(project);
	if fresh {
		let raw = raw_by_id("projects", id);
		let client = raw_by_id("clients", word(raw, 1));
		let name = "No project";
		let color = "#9ca3af";
		if raw { name = word(raw, 2); color = word(raw, 3); }
		j_add(project, "project_id", nullable_id(id));
		j_add(project, "project_name", j_text(name));
		j_add(project, "project_color", j_text(color));
		j_add(project, "client_id", nullable_id(word(client, 0)));
		j_add(project, "client_name", maybe_text(word(client, 1)));
		j_add(project, "client_color", maybe_text(word(client, 2)));
	}
	let client_id = j_integer(project, "client_id");
	let key = m_int(client_id);
	if !id { key = "unknown"; }
	let client = group_by(clients, key);
	if !first(client) {
		let name = j_string(project, "client_name");
		let color = j_string(project, "client_color");
		if !client_id { name = "No client"; color = "#6b7280"; }
		if !id { name = "No project"; color = "#9ca3af"; }
		j_add(client, "client_id", nullable_id(client_id));
		j_add(client, "client_name", j_text(name));
		j_add(client, "client_color", j_text(color));
		j_add(client, "project_count", j_number(0));
	}
	if fresh && id { add_total(client, "project_count", 1); }
	add_total(project, "total_seconds", seconds);
	add_total(project, "entry_count", 1);
	add_total(client, "total_seconds", seconds);
	add_total(client, "entry_count", 1);
	return 1;
}

// Parse once per request. A month of daily reports reuses the same instants.
fn report_entries() {
	let entries = select_rows("time_entries", 0);
	let i = 0;
	while i < size_of(entries) {
		let raw = item_at(entries, i);
		let info = m_take(24);
		store64(info, raw);
		store64(info + 8, timestamp(word(raw, 4)));
		let end = -1;
		if word(raw, 5) { end = timestamp(word(raw, 5)); }
		store64(info + 16, end);
		store64(entries + 8 + i * 8, info);
		i = i + 1;
	}
	return entries;
}

// Clip each entry before rounding. Split reports use explicit adjacent
// boundaries, so local days can have 23, 24 or 25 hours.
fn time_summary(from, to, range, owner, entries) {
	let report = j_object();
	let period = j_add(report, "period", report_period(from, to, range));
	if owner >= 0 { j_add(period, "user_id", nullable_id(owner)); }
	let projects = j_add(report, "project_totals", j_array());
	let clients = j_add(report, "client_totals", j_array());
	let by_project = buckets(projects, 64);
	let by_client = buckets(clients, 32);
	let running = 0;
	let total = 0;
	let i = 0;
	while i < size_of(entries) && !problem {
		let info = item_at(entries, i);
		let e = load64(info);
		if (owner < 0 || word(e, 1) == owner) {
			let start = load64(info + 8);
			let end = to;
			if word(e, 5) { end = load64(info + 16); }
			else if start <= to && !running { running = e; }
			if end > to { end = to; }
			if start < from { start = from; }
			let seconds = (end - start) / 1000;
			if seconds > 0 {
				total = total + seconds;
				record_duration(by_project, by_client, word(e, 2), seconds);
			}
		}
		i = i + 1;
	}
	j_add(report, "total_seconds", j_number(total));
	if running { j_add(report, "running_entry", with_references("time_entries", record("time_entries", running))); }
	else { j_add(report, "running_entry", nothing()); }
	sort_groups(projects, "total_seconds", "project_name");
	sort_groups(clients, "total_seconds", "client_name");
	return report;
}

fn time_report() {
	let owner = report_owner();
	if problem { return 0; }
	let view = web_get("view");
	if m_eq(view, "days") {
		if !check_params("view boundaries user_id") { return 0; }
		let bounds = j_parse(web_get("boundaries"));
		if j_kind(bounds) != 3 || array_len(bounds) < 2 || array_len(bounds) > 32 { return field_error("boundaries"); }
		let edge = first(bounds);
		let last = -1;
		while edge {
			if j_kind(edge) != 2 { return field_error("boundaries"); }
			let ms = timestamp(j_value(edge));
			if ms <= last || (last >= 0 && ms - last > 90000000) { return field_error("boundaries"); }
			last = ms;
			edge = next(edge);
		}
		let entries = report_entries();
		let days = j_array();
		edge = first(bounds);
		while next(edge) && !problem {
			j_add(days, 0, time_summary(timestamp(j_value(edge)), timestamp(j_value(next(edge))), "custom", owner, entries));
			edge = next(edge);
		}
		return days;
	}
	if !check_params("from to range user_id") { return 0; }
	let to = report_end();
	let from = report_start(to, 0);
	if problem { return 0; }
	let range = "custom";
	if m_eq(web_get("range"), "all") { range = "all"; }
	return time_summary(from, to, range, owner, report_entries());
}
