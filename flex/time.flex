import "resources.flex";

fn running_for(owner) {
	let rows = scan("time_entries");
	let i = count(rows);
	while i > 0 {
		i = i - 1;
		let raw = at(rows, i);
		if word(raw, 1) == owner && !word(raw, 5) { return raw; }
	}
	return 0;
}

fn validate_time(before, row, body) {
	if !before && !j_get(body, "user_id") { put(row, "user_id", j_number(user_id())); }
	let owner = j_integer(row, "user_id");
	if !admin() && owner != user_id() { return denied(); }
	let start = instant(field(row, "started_at"));
	if !valid_instant(start) { return field_error("started_at"); }
	if m_len(field(row, "ended_at")) {
		if !j_integer(row, "project_id") { return fail(400, "Choose a project before stopping the timer."); }
		if !valid_time_range(start, instant(field(row, "ended_at"))) { return fail(400, "End time must follow start time."); }
		return 1;
	}
	// Switching timers closes the old one and starts the next at exactly
	// the same instant, in a single transaction.
	let existing = running_for(owner);
	if existing && existing != before {
		if !word(existing, 2) { return fail(400, "Assign the running timer to a project first."); }
		if !valid_time_range(instant(word(existing, 4)), start) { return fail(400, "The new timer must start after the running one."); }
		let prior = record("time_entries", existing);
		put(prior, "ended_at", j_text(field(row, "started_at")));
		if !save("time_entries", existing, prior) { return 0; }
	}
	return 1;
}

fn start_timer(body) {
	if !only_fields(body, "project_id description user_id started_at") { return 0; }
	if !j_get(body, "started_at") {
		let id = user_id();
		if j_get(body, "user_id") { id = j_integer(body, "user_id"); }
		let now = wall_ms();
		if instant(word(running_for(id), 4)) == now { now = now + 1; }
		put(body, "started_at", j_text(iso(now)));
	}
	return change("time_entries", 0, body);
}

fn stop_timer(id, body) {
	if !only_fields(body, "ended_at") { return 0; }
	let row = get("time_entries", id);
	if !visible("time_entries", row) { return missing(); }
	if m_len(field(row, "ended_at")) { return fail(400, "Timer is already stopped."); }
	// Two local requests can finish within the same clock millisecond.
	// Resolve that tie only for an implicit stop, never for a supplied time.
	if !j_get(body, "ended_at") {
		let now = wall_ms();
		if instant(field(row, "started_at")) == now { now = now + 1; }
		put(body, "ended_at", j_text(iso(now)));
	}
	if j_kind(j_get(body, "ended_at")) != 2 { return field_error("ended_at"); }
	return change("time_entries", id, body);
}

fn quick_match(owner, project, description) {
	let rows = scan("time_quick_actions");
	let i = 0;
	while i < count(rows) {
		let row = at(rows, i);
		if word(row, 1) == owner && word(row, 2) == project && m_eq(word(row, 3), description) { return row; }
		i = i + 1;
	}
	return 0;
}

fn quick_action(method, body) {
	if !only_fields(body, "project_id description") { return 0; }
	let project = j_integer(body, "project_id");
	let description = trim(j_string(body, "description"));
	if j_kind(j_get(body, "project_id")) != 0 && (!project || !get("projects", project)) { return field_error("project_id"); }
	if j_kind(j_get(body, "description")) != 0 && j_kind(j_get(body, "description")) != 2 { return field_error("description"); }
	let existing = quick_match(user_id(), project, description);
	if m_eq(method, "PUT") {
		if !existing {
			let row = j_object();
			put(row, "user_id", j_number(user_id()));
			if project { put(row, "project_id", j_number(project)); }
			put(row, "description", j_text(description));
			save("time_quick_actions", 0, row);
		}
	} else if m_eq(method, "DELETE") {
		if existing { remove_row("time_quick_actions", existing); }
	} else { return fail(405, "Method not allowed."); }
	if problem { return 0; }
	status = 204;
	return nothing();
}

fn merge_projects(target, body) {
	if !only_fields(body, "source_id archive_source delete_source") { return 0; }
	let source_id = j_integer(body, "source_id");
	let archive = !j_get(body, "archive_source") || truth(body, "archive_source");
	let remove = truth(body, "delete_source");
	if source_id == target || (archive && remove) { return fail(400, "Invalid project merge."); }
	let from = raw_by_id("projects", source_id);
	let to = raw_by_id("projects", target);
	if !from || !to { return missing(); }
	if remove && find_int("clockify_project_links", "project_id", source_id) { return fail(409, "This project is linked to Clockify."); }
	let moved = 0;
	let rows = scan("time_entries");
	let i = 0;
	while i < count(rows) && !problem {
		let raw = at(rows, i);
		if word(raw, 2) == source_id {
			if !policy_project_move(user_id(), word(raw, 1), admin(), can("time:write")) { return denied(); }
			let row = record("time_entries", raw);
			put(row, "project_id", j_number(target));
			save("time_entries", raw, row);
			moved = moved + 1;
		}
		i = i + 1;
	}
	rows = scan("time_quick_actions");
	i = 0;
	while i < count(rows) && !problem {
		let raw = at(rows, i);
		if word(raw, 2) == source_id {
			if !policy_project_move(user_id(), word(raw, 1), admin(), can("time:write")) { return denied(); }
			if quick_match(word(raw, 1), target, word(raw, 3)) {
				remove_row("time_quick_actions", raw);
			} else {
				let row = record("time_quick_actions", raw);
				put(row, "project_id", j_number(target));
				save("time_quick_actions", raw, row);
			}
		}
		i = i + 1;
	}
	let old = record("projects", from);
	if archive {
		put(old, "archived_at", j_text(now_iso()));
		save("projects", from, old);
	}
	if remove { remove_row("projects", from); }
	let result = j_object();
	j_add(result, "target", exposed("projects", save("projects", to, record("projects", to))));
	j_add(result, "source", exposed("projects", old));
	j_add(result, "moved_time_entry_count", j_number(moved));
	j_add(result, "source_deleted", boolean(remove));
	j_add(result, "source_archived", boolean(archive));
	return result;
}
