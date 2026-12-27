import "entries.flex";

fn mcp_unlinked(id) {
	if by_value("clockify_time_entry_links", "time_entry_id", id, 0) {
		return fail(409, "Cannot split or combine entries linked to Clockify");
	}
	return 1;
}

fn mcp_split_entry(owner, args) {
	let id = j_integer(args, "entry_id");
	let raw = mcp_entry_raw(owner, id);
	if !raw || !mcp_check_version(raw, args) { return 0; }
	let split = instant(field(args, "split_at"));
	let end = word(raw, 5);
	if !end || !split_allowed(instant(word(raw, 4)), split, instant(end)) {
		return fail(400, "Split time must be strictly inside a finished entry");
	}
	if !mcp_unlinked(id) { return 0; }
	let changes = j_object();
	j_add(changes, "ended_at", j_text(iso(split)));
	let left = mcp_edit_entry(raw, changes, args);
	if !left { return 0; }
	let right = mcp_insert_entry(owner, left, iso(split), end);
	if !right { return 0; }
	let out = j_object();
	let entries = j_add(out, "entries", j_array());
	j_add(entries, 0, mcp_entry_result(left));
	j_add(entries, 0, mcp_entry_result(right));
	return out;
}

// Resolve and authorize every ID before writing, retaining request order.
// The enclosing MCP transaction also rolls back late validation failures.
fn mcp_batch_rows(owner, items) {
	let rows = m_take(8 + 8 * array_len(items));
	let seen = j_object();
	let item = first(items);
	let n = 0;
	while item {
		let id = j_value(item);
		if j_kind(item) == 4 { id = j_integer(item, "entry_id"); }
		let key = m_int(id);
		if j_get(seen, key) { return fail(400, "Provide each entry ID only once"); }
		j_add(seen, key, boolean(1));
		let raw = mcp_entry_raw(owner, id);
		if !raw { return 0; }
		n = n + 1;
		store64(rows + 8 * n, raw);
		item = next(item);
	}
	store64(rows, n);
	return rows;
}

fn mcp_merge_entries(owner, args) {
	let rows = mcp_batch_rows(owner, j_get(args, "entry_ids"));
	if !rows { return 0; }
	order_rows(rows, 0, 1, 1, 4, 3);
	let keep = item_at(rows, 0);
	let end = instant(word(keep, 4));
	let i = 0;
	while i < size_of(rows) {
		let raw = item_at(rows, i);
		if !word(raw, 5) || word(raw, 2) != word(keep, 2) || instant(word(raw, 4)) > end {
			return fail(400, "Choose finished entries for one project without gaps");
		}
		if !j_get(args, "description") && !m_eq(word(raw, 3), word(keep, 3)) {
			return fail(400, "Provide a description for the combined entry");
		}
		if !mcp_unlinked(word(raw, 0)) { return 0; }
		let until = instant(word(raw, 5));
		if until > end { end = until; }
		i = i + 1;
	}
	let changes = project_fields(args, "description");
	j_add(changes, "ended_at", j_text(iso(end)));
	let combined = mcp_entry_result(mcp_edit_entry(keep, changes, args));
	if !combined { return 0; }
	let removed = j_add(combined, "removed_entry_ids", j_array());
	i = 1;
	while i < size_of(rows) {
		let raw = item_at(rows, i);
		j_add(removed, 0, j_number(word(raw, 0)));
		if !remove_row("time_entries", raw) { return 0; }
		i = i + 1;
	}
	return combined;
}

fn mcp_bulk_entries(owner, args) {
	let ids = j_get(args, "entry_ids");
	let shared = j_get(args, "changes");
	let updates = j_get(args, "updates");
	if (updates && (ids || shared)) || (!updates && (!ids || !shared)) {
		return fail(400, "Provide updates or both entry_ids and changes");
	}
	if updates { ids = updates; }
	let rows = mcp_batch_rows(owner, ids);
	if !rows { return 0; }
	let out = j_object();
	j_add(out, "updated_count", j_number(size_of(rows)));
	let entries = 0;
	if mcp_read_time(owner) { entries = j_add(out, "entries", j_array()); }
	let item = first(updates);
	let i = 0;
	while i < size_of(rows) {
		let changes = shared;
		if item { changes = j_get(item, "changes"); }
		let row = mcp_edit_entry(item_at(rows, i), changes, item);
		if !row { return 0; }
		if entries { j_add(entries, 0, mcp_entry_result(row)); }
		item = next(item);
		i = i + 1;
	}
	return out;
}
