import "periods.flex";

// Keep the raw row and both instants together for the entire call. All
// windows in a daily or comparison report see the same rows and clock.
fn mcp_report_rows(owner, args) {
	let rows = scan("time_entries");
	if count(rows) > 1000000 { return fail(413, "Too many rows to display."); }
	let entries = m_take(8 + 8 * count(rows));
	let i = 0;
	let used = 0;
	while i < count(rows) && !problem {
		let raw = at(rows, i);
		if mcp_entry_filter(raw, owner, args) {
			used = used + 1;
			store64(entries + 8 * used, raw);
		}
		i = i + 1;
	}
	store64(entries, used);
	// Release parser scratch space in blocks. Keep only the three words
	// per entry needed by every subsequent window.
	i = 0;
	let n = 0;
	while i < used {
		let limit = i + 256;
		if limit > used { limit = used; }
		let info = m_take(24 * (limit - i));
		let mark = m_mark();
		while i < limit {
			let raw = item_at(entries, i);
			let start = instant(word(raw, 4));
			let end = mcp_now;
			if word(raw, 5) { end = instant(word(raw, 5)); }
			if valid_instant(start) && valid_instant(end) {
				store64(info, raw);
				store64(info + 8, start);
				store64(info + 16, end);
				n = n + 1;
				store64(entries + 8 * n, info);
				info = info + 24;
			}
			i = i + 1;
		}
		m_reset(mark);
	}
	store64(entries, n);
	return entries;
}

// The scale is a power of ten. Shift the remainder one digit at a time
// so large millisecond totals never overflow when computing percentages.
fn mcp_ratio(value, divisor, scale) {
	if !divisor { return nothing(); }
	let magnitude = money_magnitude(value);
	let result = magnitude / divisor;
	let tail = magnitude % divisor;
	while scale > 1 {
		tail = tail * 10;
		result = result * 10 + tail / divisor;
		if result > 9007199254740991 { return fail(400, "Report value out of range."); }
		tail = tail % divisor;
		scale = scale / 10;
	}
	// Match Math.round on negative half ties.
	if tail * 2 > divisor || (tail * 2 == divisor && value >= 0) { result = result + 1; }
	if result > 9007199254740991 { return fail(400, "Report value out of range."); }
	if value < 0 { result = -result; }
	return j_new(6, cents_text(result));
}

fn mcp_clip_ms(info, from, to) {
	return dt_clip_ms(load64(info + 8), load64(info + 16), from, to);
}

fn mcp_full_days(from, to) {
	let first = mcp_local_day(from);
	let last = mcp_local_day(to);
	if mcp_midnight(first) < from { first = first + 1; }
	let days = last - first;
	if days < 0 { days = 0; }
	let out = j_object();
	j_add(out, "count", j_number(days));
	if days {
		j_add(out, "from", j_number(mcp_midnight(first)));
		j_add(out, "to", j_number(mcp_midnight(last)));
	}
	return out;
}

fn mcp_group_result(row, total, full) {
	let out = project_fields(row, "total_seconds entry_count client_id no_project client_name project_count");
	j_add(out, "percentage", mcp_ratio(j_integer(row, "total_seconds"), total, 10000));
	if full { j_add(out, "average_seconds_per_day", mcp_ratio(j_integer(row, "full_ms"), j_integer(full, "count") * 1000, 100)); }
	return out;
}

// Aggregate projects first, then roll them up by client. Unassigned timers
// have their own bucket, distinct from projects with no client.
fn mcp_breakdown(out, groups, total, full) {
	let projects = j_add(out, "project_totals", j_array());
	let clients = j_add(out, "client_totals", j_array());
	let client_rows = j_array();
	let by_client = buckets(client_rows, 32);
	let group = first(sort_groups(groups, "group_id", 0));
	let show_projects = mcp_can("projects:read");
	let show_clients = mcp_can("clients:read");
	while group && !problem {
		let id = j_integer(group, "group_id");
		let raw = raw_by_id("projects", id);
		let client_id = word(raw, 1);
		if !can("clients:read") { client_id = 0; }
		let project = j_add(projects, 0, mcp_group_result(group, total, full));
		j_add(project, "project_id", nullable_id(id));
		j_add(project, "client_id", nullable_id(client_id));
		if show_projects {
			let label = "No project";
			if raw { label = word(raw, 2); }
			j_add(project, "project_name", j_text(label));
		}
		let key = m_int(client_id);
		if !id { key = "no_project"; }
		let client = group_by(by_client, key);
		if !first(client) {
			j_add(client, "client_id", nullable_id(client_id));
			j_add(client, "no_project", boolean(!id));
			j_add(client, "project_count", j_number(0));
			if show_clients {
				let label = "No client";
				if !id { label = "No project"; }
				let ref = raw_by_id("clients", client_id);
				if ref { label = word(ref, 1); }
				j_add(client, "client_name", j_text(label));
			}
		}
		if id { add_total(client, "project_count", 1); }
		add_total(client, "entry_count", j_integer(group, "entry_count"));
		add_total(client, "total_seconds", j_integer(group, "total_seconds"));
		add_total(client, "full_ms", j_integer(group, "full_ms"));
		group = next(group);
	}
	let client = first(client_rows);
	while client {
		j_add(clients, 0, mcp_group_result(client, total, full));
		client = next(client);
	}
	finish_durations(sort_groups(projects, "total_seconds", 0));
	finish_durations(sort_groups(clients, "total_seconds", 0));
	return out;
}

fn mcp_totals(out, entries, from, to, full, quota) {
	let groups = j_array();
	let by_project = buckets(groups, 64);
	let n = 0;
	let total = 0;
	let baseline = 0;
	let start = j_integer(full, "from");
	let end = j_integer(full, "to");
	let i = 0;
	while i < size_of(entries) && !problem {
		let info = item_at(entries, i);
		let ms = mcp_clip_ms(info, from, to);
		if ms {
			let id = word(load64(info), 2);
			if !can("projects:read") { id = 0; }
			let group = group_by(by_project, m_int(id));
			if !first(group) {
				store64(quota, load64(quota) + 1);
				if load64(quota) > 2000 { return fail(413, "Too many report groups. Narrow the period or filter by project or client."); }
				j_add(group, "group_id", j_number(id));
			}
			n = n + 1;
			total = add_milliseconds(total, ms);
			add_total(group, "entry_count", 1);
			add_total(group, "total_seconds", ms);
			if full && start < end {
				let whole = mcp_clip_ms(info, start, end);
				if whole && (start != from || end != to) && !j_get(group, "full_ms") {
					store64(quota, load64(quota) + 1);
					if load64(quota) > 2000 { return fail(413, "Too many report groups. Narrow the period or filter by project or client."); }
				}
				if whole { add_total(group, "full_ms", whole); }
				baseline = add_milliseconds(baseline, whole);
			}
		}
		i = i + 1;
	}
	j_add(out, "total_seconds", seconds_number(total));
	j_add(out, "entry_count", j_number(n));
	if full {
		let days = j_integer(full, "count");
		j_add(out, "full_days", j_number(days));
		j_add(out, "average_seconds_per_day", mcp_ratio(baseline, days * 1000, 100));
	}
	return mcp_breakdown(out, groups, total, full);
}

fn mcp_summary(period, entries) {
	if !period { return 0; }
	let from = instant(field(period, "from"));
	let to = instant(field(period, "to"));
	let out = j_object();
	j_add(out, "period", period);
	let quota = m_take(8);
	store64(quota, 0);
	return mcp_totals(out, entries, from, to, mcp_full_days(from, to), quota);
}

fn mcp_daily(period, entries, args) {
	let from = instant(field(period, "from"));
	let to = instant(field(period, "to"));
	let day = mcp_local_day(from);
	if j_get(args, "cursor") {
		let cursor = mcp_day_number(field(args, "cursor"));
		if cursor < day || mcp_midnight(cursor) >= to { return fail(400, "Cursor outside the requested period"); }
		day = cursor;
	}
	let start = mcp_midnight(day);
	let out = j_object();
	j_add(out, "period", period);
	let days = j_add(out, "days", j_array());
	let quota = m_take(8);
	store64(quota, 0);
	let n = 0;
	while page_days_left(from, to, start) && n < j_integer(args, "limit") && !problem {
		let following = page_next_day(day);
		let end = to;
		if following != dt_invalid() { end = mcp_midnight(following); }
		if end > start {
			let lower = start;
			let upper = end;
			if lower < from { lower = from; }
			if upper > to { upper = to; }
			let window = mcp_span(lower, upper);
			j_add(window, "date", j_text(date_part(day * 86400000, "%04Y-%m-%d", 0)));
			if !mcp_totals(window, entries, lower, upper, 0, quota) { return 0; }
			j_add(days, 0, window);
			n = n + 1;
		}
		start = end;
		day = following;
	}
	if page_days_left(from, to, start) { j_add(out, "next_cursor", j_text(date_part(day * 86400000, "%04Y-%m-%d", 0))); }
	else { j_add(out, "next_cursor", nothing()); }
	return out;
}
