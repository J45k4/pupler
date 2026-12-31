import "provider.flex";

// Keep only project and identity IDs between pages. Their keys are copied
// into a private arena, never borrowed from a released response or query.
global import_arena = 0;
global resolved_ids = 0;

fn reset_resolution() {
	if import_arena { m_free_state(import_arena); import_arena = 0; resolved_ids = 0; }
	return 0;
}

fn memo_id(key, id, write) {
	let outer = m_state();
	m_fresh();
	if import_arena { m_restore(import_arena); }
	else { resolved_ids = buckets(0, 2048); }
	let row = group_by(resolved_ids, m_slice(key, m_len(key)));
	if write { put(row, "id", j_number(id)); }
	let result = -1;
	if first(row) { result = ident(row); }
	import_arena = m_state();
	m_restore(outer);
	return result;
}

fn normalized_name(text) {
	return lowercase(trim(text));
}

fn import_identity(name, display, email, result) {
	if !display && !email { return 0; }
	let users = m_eq(name, "users");
	let value = normalized_name(display);
	let prefix = m_cat(name, "/");
	let index = 1;
	if email { value = normalized_name(email); prefix = "email/"; index = 3; }
	let key = m_cat(prefix, value);
	let known = memo_id(key, 0, 0);
	if known >= 0 { return known; }
	let rows = scan(name);
	let i = 0;
	while i < count(rows) {
		let raw = at(rows, i);
		if word(raw, index) && m_eq(normalized_name(word(raw, index)), value) { return memo_id(key, word(raw, 0), 1); }
		i = i + 1;
	}
	add_total(j_get(result, "created"), name, 1);
	if truth(result, "dry_run") { return memo_id(key, 0, 1); }
	if !display { display = email; }
	let row = j_object();
	j_add(row, "name", j_text(display));
	if users {
		j_add(row, "email", maybe_text(email));
		j_add(row, "is_admin", boolean(0));
	} else { j_add(row, "color", j_text("#2d7c6f")); }
	if !save(name, 0, row) { return 0; }
	if users && !save_access(row, 0, j_object()) { return 0; }
	return memo_id(key, ident(row), 1);
}

fn link_index(name, integration, workspace) {
	let rows = scan(name);
	let index = buckets(0, count(rows));
	let i = 0;
	while i < count(rows) {
		let raw = at(rows, i);
		if word(raw, 1) == integration && m_eq(word(raw, 3), workspace) {
			put(group_by(index, word(raw, 4)), "id", j_number(word(raw, 0)));
		}
		i = i + 1;
	}
	return index;
}

fn link_data(name, raw, integration, workspace, external, target) {
	let row = record(name, raw);
	if !raw {
		row = j_object();
		j_add(row, "integration_id", j_number(integration));
		j_add(row, "clockify_workspace_id", j_text(workspace));
		if m_eq(name, "clockify_project_links") {
			j_add(row, "clockify_project_id", j_text(external));
			j_add(row, "project_id", j_number(target));
		} else {
			j_add(row, "clockify_time_entry_id", j_text(external));
			j_add(row, "time_entry_id", j_number(target));
		}
	}
	put(row, "last_seen_at", j_text(now_iso()));
	return row;
}

fn import_project(context, entry) {
	let external = field(entry, "project_id");
	let name = field(entry, "project_name");
	if !m_len(external) || !m_len(name) { return 0; }
	let key = m_cat("project/", external);
	let known = memo_id(key, 0, 0);
	if known >= 0 { return known; }
	let result = j_get(context, "result");
	let client = j_integer(j_get(context, "params"), "target_client_id");
	if !client { client = import_identity("clients", provider_text(entry, "client_name"), 0, result); }
	let links = "clockify_project_links";
	let index = j_value(j_get(context, "projects"));
	let previous = raw_by_id(links, ident(group_by(index, external)));
	let counts = j_get(result, "created");
	if previous { counts = j_get(result, "updated"); }
	add_total(counts, "projects", 1);
	add_total(counts, "project_links", 1);
	if truth(result, "dry_run") { return memo_id(key, word(previous, 2), 1); }
	let raw = raw_by_id("projects", word(previous, 2));
	if previous && !raw { return fail(409, "Clockify project link has no project."); }
	let row = record("projects", raw);
	if !row { row = j_object(); j_add(row, "color", j_text("#2d7c6f")); }
	put(row, "name", j_text(name));
	put(row, "client_id", nullable_id(client));
	if !save("projects", raw, row) { return 0; }
	let link = link_data(links, previous, ident(context), field(context, "workspace"), external, ident(row));
	put(link, "clockify_name", j_text(name));
	put(link, "clockify_client_id", maybe_text(provider_text(entry, "client_id")));
	put(link, "clockify_client_name", maybe_text(provider_text(entry, "client_name")));
	if !save(links, previous, link) { return 0; }
	return memo_id(key, ident(row), 1);
}

fn parse_clock_entry(source) {
	let entry = j_object();
	j_add(entry, "id", maybe_text(provider_text(source, "id _id timeEntryId")));
	let interval = j_get(source, "timeInterval");
	let start = provider_text(interval, "start");
	let end = provider_text(interval, "end");
	if !start { start = provider_text(source, "timeIntervalStart start startedAt"); }
	if !end { end = provider_text(source, "timeIntervalEnd end endedAt"); }
	j_add(entry, "started_at", maybe_text(start));
	j_add(entry, "ended_at", maybe_text(end));
	j_add(entry, "description", maybe_text(provider_text(source, "description")));
	j_add(entry, "project_id", maybe_text(remote_field(source, "projectId project_id", "project", "id")));
	j_add(entry, "project_name", maybe_text(remote_field(source, "projectName project_name", "project", "name")));
	let client = remote_field(source, "clientId client_id", "client", "id");
	let label = remote_field(source, "clientName client_name", "client", "name");
	if !client { client = provider_text(j_get(source, "project"), "clientId"); }
	if !label { label = provider_text(j_get(source, "project"), "clientName"); }
	j_add(entry, "client_id", maybe_text(client));
	j_add(entry, "client_name", maybe_text(label));
	j_add(entry, "user_id", maybe_text(remote_field(source, "userId user_id", "user", "id")));
	j_add(entry, "user_name", maybe_text(remote_field(source, "userName user_name user", "user", "name")));
	j_add(entry, "user_email", maybe_text(remote_field(source, "userEmail user_email email", "user", "email")));
	return entry;
}

fn invalid_clock_entry(result, external) {
	add_total(j_get(result, "skipped"), "invalid_entries", 1);
	let errors = j_get(result, "errors");
	if array_len(errors) < 100 {
		let error = j_add(errors, 0, j_object());
		if m_len(external) && m_len(external) <= 300 { j_add(error, "clockify_time_entry_id", j_text(external)); }
		j_add(error, "message", j_text("Invalid Clockify time entry."));
	}
	return 1;
}

fn import_clock_entry(context, source) {
	let entry = parse_clock_entry(source);
	let result = j_get(context, "result");
	let params = j_get(context, "params");
	let skipped = j_get(result, "skipped");
	let id = field(entry, "id");
	if !m_len(id) || !m_len(field(entry, "started_at")) { return invalid_clock_entry(result, id); }
	let col = first(entry);
	while col {
		let maximum = 300;
		if m_eq(key(col), "description") { maximum = 8192; }
		if m_len(scalar_text(col)) > maximum { return invalid_clock_entry(result, id); }
		if contains_word("project_id client_id user_id", key(col)) {
			let filter = j_get(params, m_cat(key(col), "s"));
			if first(filter) && !j_includes(filter, scalar_text(col)) { return add_total(skipped, "filtered_entries", 1); }
		}
		col = next(col);
	}
	if !m_len(field(entry, "ended_at")) { return add_total(skipped, "running_entries", 1); }
	let start = timestamp(field(entry, "started_at"));
	let end = timestamp(field(entry, "ended_at"));
	if start < 0 || end <= start { return invalid_clock_entry(result, id); }
	let project = import_project(context, entry);
	let user = import_identity("users", provider_text(entry, "user_name"), provider_text(entry, "user_email"), result);
	if problem { return 0; }
	let links = "clockify_time_entry_links";
	let index = group_by(j_value(j_get(context, "entries")), id);
	let previous = raw_by_id(links, ident(index));
	let counts = j_get(result, "created");
	if previous || first(index) { counts = j_get(result, "updated"); }
	add_total(counts, "time_entries", 1);
	add_total(counts, "time_entry_links", 1);
	if truth(result, "dry_run") { put(index, "seen", boolean(1)); return 1; }
	let raw = raw_by_id("time_entries", word(previous, 2));
	if previous && !raw { return fail(409, "Clockify time entry link has no entry."); }
	let row = record("time_entries", raw);
	if !row { row = j_object(); }
	put(row, "description", maybe_text(provider_text(entry, "description")));
	put(row, "started_at", j_text(iso(start)));
	put(row, "ended_at", j_text(iso(end)));
	put(row, "user_id", nullable_id(user));
	put(row, "project_id", nullable_id(project));
	if !save("time_entries", raw, row) { return 0; }
	let link = link_data(links, previous, ident(context), field(context, "workspace"), id, ident(row));
	put(link, "clockify_project_id", maybe_text(provider_text(entry, "project_id")));
	put(link, "clockify_user_id", maybe_text(provider_text(entry, "user_id")));
	put(link, "last_seen_at", j_text(now_iso()));
	if !save(links, previous, link) { return 0; }
	put(index, "id", j_number(ident(link)));
	return 1;
}

fn clock_page(body, job, workspace) {
	let entries = body;
	if j_kind(body) == 4 {
		entries = j_get(body, "timeentries");
		if !entries { entries = j_get(body, "timeEntries"); }
		if !entries { entries = j_get(body, "items"); }
		if !entries { entries = j_get(body, "data"); }
	}
	if j_kind(entries) != 3 || array_len(entries) > 1000 { return fail(502, "Invalid Clockify report page."); }
	let result = j_parse(field(job, "result_json"));
	let params = j_parse(field(job, "params_json"));
	let target = j_integer(params, "target_client_id");
	if target && !raw_by_id("clients", target) { return fail(400, "Target client does not exist."); }
	let integration = j_integer(job, "integration_id");
	let context = j_object();
	j_add(context, "id", j_number(integration));
	j_add(context, "workspace", j_text(workspace));
	j_add(context, "result", result);
	j_add(context, "params", params);
	j_add(context, "projects", j_new(7, link_index("clockify_project_links", integration, workspace)));
	j_add(context, "entries", j_new(7, link_index("clockify_time_entry_links", integration, workspace)));
	let item = first(entries);
	let n = 0;
	while item && !problem {
		if !import_clock_entry(context, item) { return 0; }
		n = n + 1;
		item = next(item);
	}
	put(job, "result_json", j_text(bounded_json(result)));
	if first(j_get(result, "errors")) { put(job, "error_json", j_text(j_encode(j_get(result, "errors")))); }
	add_total(job, "total_rows", n);
	add_total(job, "processed_rows", n);
	return n;
}
