import "projects.flex";

// Missing means the connected account, null is unassigned and -1 is the
// aggregate audience. The dispatcher has already checked the required scopes.
fn mcp_owner(args) {
	if truth(args, "all_users") {
		if j_get(args, "user_id") { return fail(400, "Choose user_id or all_users, not both"); }
		return -1;
	}
	if j_get(args, "user_id") { return j_integer(args, "user_id"); }
	return user_id();
}

fn mcp_read_time(owner) {
	if auth_owner(user_id(), owner) { return mcp_can("time:read"); }
	return mcp_can("time:read_all");
}

fn mcp_entry_raw(owner, id) {
	let raw = raw_by_id("time_entries", id);
	if !raw || word(raw, 1) != owner { return fail(404, "Time entry not found"); }
	return raw;
}

fn mcp_check_version(raw, args) {
	if j_get(args, "expected_updated_at") && instant(field(args, "expected_updated_at")) != instant(word(raw, 7)) {
		return fail(409, "The entry has changed. Read it again before editing.");
	}
	return 1;
}

fn mcp_entry_result(row) {
	if !row { return 0; }
	if !mcp_read_time(j_integer(row, "user_id")) { return mcp_ack(ident(row), "success"); }
	redact_links(row);
	if mcp_can("projects:read") { j_add(row, "project", mcp_project_summary(j_integer(row, "project_id"))); }
	let end = field(row, "ended_at");
	j_add(row, "running", boolean(!m_len(end)));
	j_add(row, "duration_seconds", seconds_number(mcp_duration_ms(field(row, "started_at"), end)));
	return row;
}

fn mcp_entry_filter(raw, owner, args) {
	if owner >= 0 && word(raw, 1) != owner { return 0; }
	if j_get(args, "project_id") && word(raw, 2) != j_integer(args, "project_id") { return 0; }
	if j_get(args, "client_id") && word(raw_by_id("projects", word(raw, 2)), 1) != j_integer(args, "client_id") { return 0; }
	return 1;
}

fn mcp_entry_match(raw, args) {
	if !mcp_entry_filter(raw, mcp_owner(args), args) { return 0; }
	if j_get(args, "running") && truth(args, "running") != !word(raw, 5) { return 0; }
	if j_get(args, "to_ms") && instant(word(raw, 4)) >= j_integer(args, "to_ms") { return 0; }
	if j_get(args, "from_ms") {
		let end = mcp_now;
		if word(raw, 5) { end = instant(word(raw, 5)); }
		if end <= j_integer(args, "from_ms") { return 0; }
	}
	return 1;
}

fn mcp_description(text) {
	let value = trim(text);
	if !m_len(value) { return nothing(); }
	return j_text(value);
}

fn mcp_entry_end(start, input) {
	if j_get(input, "duration_seconds") {
		if j_get(input, "ended_at") { return fail(400, "Provide ended_at or duration_seconds, not both"); }
		let end = instant(start) + j_integer(input, "duration_seconds") * 1000;
		if !valid_instant(end) { return fail(400, "End time is outside the supported range"); }
		return iso(end);
	}
	if j_get(input, "ended_at") { return iso(instant(field(input, "ended_at"))); }
	return 0;
}

fn mcp_validate_entry(raw, row) {
	let project = j_integer(row, "project_id");
	let finished = m_len(field(row, "ended_at"));
	if finished {
		if instant(field(row, "ended_at")) <= instant(field(row, "started_at")) { return fail(400, "End time must follow start time."); }
		if !project { return fail(400, "Project is required before stopping timer"); }
	}
	if project && project != word(raw, 2) {
		let linked = raw_by_id("projects", project);
		if !finished && (!linked || word(linked, 4)) { return fail(404, "Active project not found"); }
		if !linked { return fail(404, "Project not found"); }
	}
	return 1;
}

fn mcp_insert_entry(owner, input, start, end) {
	if owner && owner != user_id() && !raw_by_id("users", owner) { return fail(404, "User not found"); }
	let row = j_object();
	j_add(row, "user_id", nullable_id(owner));
	j_add(row, "project_id", nullable_id(j_integer(input, "project_id")));
	j_add(row, "description", mcp_description(field(input, "description")));
	j_add(row, "started_at", j_text(start));
	j_add(row, "ended_at", maybe_text(end));
	if !mcp_validate_entry(0, row) || !save("time_entries", 0, row) { return 0; }
	return row;
}

fn mcp_edit_entry(raw, changes, args) {
	if !raw || !mcp_check_version(raw, args) { return 0; }
	let row = record("time_entries", raw);
	if j_get(changes, "project_id") { put(row, "project_id", nullable_id(j_integer(changes, "project_id"))); }
	if j_get(changes, "description") { put(row, "description", mcp_description(field(changes, "description"))); }
	if j_get(changes, "started_at") { put(row, "started_at", j_text(iso(instant(field(changes, "started_at"))))); }
	let end = mcp_entry_end(field(row, "started_at"), changes);
	if problem { return 0; }
	if end { put(row, "ended_at", j_text(end)); }
	if !mcp_validate_entry(raw, row) { return 0; }
	return mcp_save_entry(raw, row);
}

fn mcp_timer(tool, owner, args) {
	let running = running_for(owner);
	let id = j_integer(args, "entry_id");
	if m_eq(tool, "get_running_timer") {
		let out = j_object();
		if running { j_add(out, "running", mcp_entry_result(record("time_entries", running))); }
		else { j_add(out, "running", nothing()); }
		j_add(out, "as_of", j_text(iso(mcp_now)));
		return out;
	}
	let when = iso(mcp_now);
	if j_get(args, "started_at") { when = iso(instant(field(args, "started_at"))); }
	if j_get(args, "ended_at") { when = iso(instant(field(args, "ended_at"))); }
	if m_eq(tool, "start_timer") || m_eq(tool, "restart_timer") {
		let work = args;
		if id {
			work = record("time_entries", mcp_entry_raw(owner, id));
			if !work { return 0; }
		}
		if running { return fail(409, "A timer is already running. Stop it or use switch_timer."); }
		return mcp_entry_result(mcp_insert_entry(owner, work, when, 0));
	}
	if !running { return fail(404, "No running timer"); }
	if id && id != word(running, 0) { return fail(409, "The running timer has changed"); }
	let project = j_integer(args, "project_id");
	if m_eq(tool, "switch_timer") { project = j_integer(args, "previous_project_id"); }
	if project && word(running, 2) && word(running, 2) != project {
		return fail(400, "The timer already has a project. Use update_time_entry to reassign it.");
	}
	let changes = j_object();
	j_add(changes, "ended_at", j_text(when));
	if project { j_add(changes, "project_id", j_number(project)); }
	let stopped = mcp_edit_entry(running, changes, args);
	if !stopped { return 0; }
	if m_eq(tool, "stop_timer") { return mcp_entry_result(stopped); }
	let started = mcp_insert_entry(owner, args, when, 0);
	if !started { return 0; }
	if !mcp_read_time(owner) { return mcp_ack(ident(started), "success"); }
	let out = j_object();
	j_add(out, "stopped", mcp_entry_result(stopped));
	j_add(out, "running", mcp_entry_result(started));
	return out;
}

fn mcp_entries(tool, owner, args) {
	if m_eq(tool, "create_time_entry") {
		let start = iso(instant(field(args, "started_at")));
		let end = mcp_entry_end(start, args);
		if !end { return fail(400, "Provide ended_at or duration_seconds"); }
		return mcp_entry_result(mcp_insert_entry(owner, args, start, end));
	}
	let id = j_integer(args, "entry_id");
	let raw = mcp_entry_raw(owner, id);
	if !raw { return 0; }
	if m_eq(tool, "get_time_entry") { return mcp_entry_result(record("time_entries", raw)); }
	if m_eq(tool, "update_time_entry") { return mcp_entry_result(mcp_edit_entry(raw, j_get(args, "changes"), args)); }
	if m_eq(tool, "delete_time_entry") {
		if !mcp_check_version(raw, args) || !delete_resource("time_entries", id) { return 0; }
		return mcp_ack(id, "deleted");
	}
	return missing();
}
