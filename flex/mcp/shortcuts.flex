import "entries.flex";

fn mcp_shortcuts(args) {
	let rows = select_rows("time_entries", 0);
	let actions = j_array();
	let quick = quick_index(actions, size_of(rows));
	let i = 0;
	while i < size_of(rows) {
		let raw = item_at(rows, i);
		let project = word(raw, 2);
		if can("projects:read") && word(raw, 1) == user_id() && !word(raw_by_id("projects", project), 4) {
			quick_usage(quick, project, word(raw, 3), word(raw, 4), mcp_duration_ms(word(raw, 4), word(raw, 5)), 0);
		}
		i = i + 1;
	}
	let offset = j_integer(args, "offset");
	let limit = j_integer(args, "limit");
	let item = first(ranked_actions(actions));
	let out = j_object();
	let values = j_add(out, "quick_actions", j_array());
	i = 0;
	while item && i < offset + limit {
		let following = next(item);
		if i >= offset { j_add(values, 0, item); }
		i = i + 1;
		item = following;
	}
	let more = page_next_offset(offset, j_count(values), item);
	if more { j_add(out, "next_offset", j_number(more)); }
	else { j_add(out, "next_offset", nothing()); }
	return out;
}

fn mcp_quick_action(tool, owner, args) {
	if m_eq(tool, "list_time_quick_actions") { return mcp_shortcuts(args); }
	let out = j_object();
	let project = j_integer(args, "project_id");
	if m_eq(tool, "suggest_time_descriptions") {
		j_add(out, "descriptions", time_descriptions(owner, project, field(args, "query")));
		return out;
	}
	let star = m_eq(tool, "star_time_quick_action");
	if star {
		if word(raw_by_id("projects", project), 4) { return fail(404, "Active project not found"); }
		set_default(args, "description", nothing());
		if !quick_action("PUT", args) { return 0; }
	} else {
		let existing = quick_match(user_id(), project, field(args, "description"));
		if existing && !remove_row("time_quick_actions", existing) { return 0; }
	}
	j_add(out, "starred", boolean(star));
	return out;
}
