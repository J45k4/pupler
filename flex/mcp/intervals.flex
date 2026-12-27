import "totals.flex";

fn mcp_intervals(entries, from, to) {
	let rows = m_take(8 + size_of(entries) * 8);
	let n = 0;
	let matched = 0;
	let i = 0;
	while i < size_of(entries) {
		let info = item_at(entries, i);
		if load64(info + 8) < to && load64(info + 16) > from {
			matched = matched + 1;
			if matched > 50000 { return fail(413, "Too many entries. Narrow the period."); }
			// A timer scheduled in the future has no elapsed interval yet.
			if load64(info + 16) > load64(info + 8) && to > from {
				n = n + 1;
				store64(rows + 8 * n, info);
			}
		}
		i = i + 1;
	}
	store64(rows, n);
	// Order by the original instant before clipping to the query boundary.
	return sort_rows(rows, 0, 4, 1);
}

fn mcp_interval_value(start, end, a, b) {
	let value = mcp_span(start, end);
	j_add(value, "duration_seconds", seconds_number(elapsed_ms(start, end)));
	if a {
		let ids = j_add(value, "entry_ids", j_array());
		j_add(ids, 0, j_number(word(load64(a), 0)));
		j_add(ids, 0, j_number(word(load64(b), 0)));
	}
	return value;
}

fn mcp_interval_page(tool, period, entries, args) {
	let out = j_object();
	j_add(out, "period", period);
	let from = instant(field(period, "from"));
	let to = instant(field(period, "to"));
	let rows = mcp_intervals(entries, from, to);
	if !rows { return 0; }
	let set = dt_intervals(from, to, size_of(rows));
	let i = 0;
	while i < size_of(rows) {
		let info = item_at(rows, i);
		if !dt_add_interval(set, load64(info + 8), load64(info + 16), info) {
			return fail(400, "Invalid time interval");
		}
		i = i + 1;
	}
	let offset = j_integer(args, "offset");
	let limit = j_integer(args, "limit");
	let minimum = j_integer(args, "min_seconds") * 1000;
	let overlaps = m_eq(tool, "find_time_overlaps");
	let page = dt_interval_page(set, overlaps, minimum, offset, limit);
	if !page { return fail(400, "Invalid time interval page"); }
	let name = "gaps";
	if overlaps { name = "overlaps"; }
	let values = j_add(out, name, j_array());
	i = 0;
	while i < dt_match_count(page) {
		let match = dt_match(page, i);
		j_add(values, 0, mcp_interval_value(dt_match_from(match), dt_match_to(match), dt_match_first(match), dt_match_second(match)));
		i = i + 1;
	}
	let following = page_next_offset(offset, dt_match_count(page), dt_match_more(page));
	if following > 100000 { return fail(413, "Too many matches. Narrow the period or increase min_seconds."); }
	if following { j_add(out, "next_offset", j_number(following)); }
	else { j_add(out, "next_offset", nothing()); }
	return out;
}
