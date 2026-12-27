import "entries.flex";

fn mcp_day_number(date) {
	let value = dt_day_number(date);
	if !dt_valid_day(value) { return fail(400, "Date outside the supported range"); }
	return value;
}

fn mcp_local_day(ms) {
	let value = dt_local_day(ms);
	if !dt_valid_day(value) { return fail(400, "Date outside the supported range"); }
	return value;
}

fn mcp_midnight(day) {
	let result = dt_midnight(day);
	if !dt_valid(result) { return fail(400, "Date outside the supported range"); }
	return result;
}

fn mcp_boundary(text) {
	if m_len(text) == 10 { return mcp_midnight(mcp_day_number(text)); }
	return instant(text);
}

fn mcp_span(start, end) {
	let out = j_object();
	j_add(out, "from", j_text(iso(start)));
	j_add(out, "to", j_text(iso(end)));
	return out;
}

fn mcp_period(dates, zone, fallback, entries) {
	let range = field(dates, "range");
	let since = field(dates, "from");
	let until = field(dates, "to");
	if !m_len(range) {
		range = fallback;
		if m_len(since) || m_len(until) { range = "custom"; }
	}
	if !range { return fail(400, "Specify a range or a start date for each comparison period"); }
	let start = mcp_now;
	let end = mcp_now;
	if m_eq(range, "custom") {
		if !m_len(since) { return fail(400, "A custom period requires from"); }
		start = mcp_boundary(since);
		if m_len(until) { end = mcp_boundary(until); }
	} else if m_eq(range, "all") {
		if m_len(since) { return fail(400, "An all-time report cannot also specify from"); }
		if m_len(until) { end = mcp_boundary(until); }
		let earliest = end;
		let i = 0;
		while i < size_of(entries) {
			let date = load64(item_at(entries, i) + 8);
			if date < earliest { earliest = date; }
			i = i + 1;
		}
		start = end;
		if earliest < end { start = mcp_midnight(mcp_local_day(earliest)); }
	} else {
		if m_len(since) || m_len(until) { return fail(400, "Choose a preset range or custom boundaries"); }
		let period = dt_preset(range, mcp_now);
		if !period { return fail(400, "Unsupported period or date outside the supported range"); }
		start = dt_period_from(period);
		end = dt_period_to(period);
	}
	if problem { return 0; }
	if start > end || (start == end && m_eq(range, "custom")) { return fail(400, "from must be earlier than to"); }
	let result = mcp_span(start, end);
	j_add(result, "range", j_text(range));
	j_add(result, "timezone", j_text(zone));
	return result;
}

// A search can have a single bound, or no bounds at all. Reports always
// resolve a finite period and use a single clock reading for running work.
fn mcp_list_entries(args) {
	let range = field(args, "range");
	if m_len(range) && !m_eq(range, "all") {
		let period = mcp_period(args, field(args, "timezone"), 0, 0);
		if !period { return 0; }
		j_add(args, "from_ms", j_number(instant(field(period, "from"))));
		j_add(args, "to_ms", j_number(instant(field(period, "to"))));
	} else {
		if m_len(range) && j_get(args, "from") { return fail(400, "An all-time search cannot also specify from"); }
		if j_get(args, "from") { j_add(args, "from_ms", j_number(mcp_boundary(field(args, "from")))); }
		if j_get(args, "to") { j_add(args, "to_ms", j_number(mcp_boundary(field(args, "to")))); }
		if j_get(args, "from_ms") && j_get(args, "to_ms") && j_integer(args, "from_ms") >= j_integer(args, "to_ms") {
			return fail(400, "from must be earlier than to");
		}
	}
	if problem { return 0; }
	put(args, "query", j_text(trim(field(args, "query"))));
	return mcp_page("time_entries", "entries", args);
}
