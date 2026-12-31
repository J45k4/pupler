import "spending.flex";
import "retries.flex";
import "monolith/sync-flexdb.flex";

fn init_offline() {
	sync_resources = mono_sync_registry();
	let mode = mono_sync_optimistic() | mono_sync_offline();
	m_assert(mono_sync_register(sync_resources, "shoppinglists", mode), "Shopping list sync");
	m_assert(mono_sync_register(sync_resources, "shopping_list_items", mode), "Shopping item sync");
	m_assert(mono_sync_register(sync_resources, "time_entries", mode), "Time entry sync");
	if !db_start(1) { return 0; }
	if !mono_sync_init(db, query) { fail(500, "Cannot initialize sync history."); }
	return db_end();
}

fn retry_result(entry, client) {
	if !entry || !policy_retry_client(user_id(), mono_sync_receipts_actor(entry), m_eq(mono_sync_receipts_client(entry), client)) {
		return fail(409, "A prior change needs to sync first.");
	}
	let row = j_parse(mono_sync_receipts_response(entry));
	let name = mono_sync_receipts_resource(entry);
	if !resource_allowed(name, 1) { return denied(); }
	if j_kind(row) != 4 || ident(row) <= 0 { return fail(500, "Invalid saved change."); }
	let deletion = truth(row, "deleted");
	let snapshot = 0;
	let current = 0;
	if !deletion {
		snapshot = visible(name, row);
		current = raw_visible(name, raw_by_id(name, ident(row)));
	}
	if !policy_retry_result(deletion, snapshot, current) { return missing(); }
	if deletion { return project_fields(row, "deleted id"); }
	// Both timers belonged to the same owner at the switch. On replay the
	// stopped timer may have been reassigned or deleted independently.
	let stopped = j_get(row, "stopped");
	if stopped && !raw_visible(name, raw_by_id(name, ident(stopped))) { put(row, "stopped", nothing()); }
	return redact_links(row);
}

fn resolve_id(ticket, client, name, value) {
	if j_kind(value) <= 0 { return 0; }
	let id = j_value(value);
	if j_kind(value) != 1 || !id || id < -2147483647 || id > 9007199254740991 { return field_error("id"); }
	if id > 0 { return id; }
	let saved = retry_result(mono_sync_dependency(ticket, name, 0, id), client);
	let actual = retry_resolved(id, ident(saved), truth(saved, "deleted"));
	if !actual { return fail(409, "Cannot resolve a prior change."); }
	return actual;
}

fn stale_timer() { return fail(409, "The timer changed on another device. Review your saved change before retrying."); }

// Accept either the version captured on the device or the version saved by
// an earlier operation on this exact row. Both require current visibility.
fn check_write_version(ticket, op, client, name, target, current) {
	let version = j_string(op, "expected_updated_at");
	let base = j_string(op, "base_operation_id");
	let previous = 0;
	if j_kind(j_get(op, "expected_updated_at")) > 0 && !m_len(version) { return field_error("expected_updated_at"); }
	if j_kind(j_get(op, "base_operation_id")) > 0 && !m_len(base) { return field_error("base_operation_id"); }
	if m_len(base) {
		let row = retry_result(mono_sync_dependency(ticket, name, base, 0), client);
		if problem { return 0; }
		// In a batch, either row written by a switch can be the target.
		// retry_revision still requires the exact ID and current version.
		if ident(row) != target && m_eq(name, "time_entries") { row = j_get(row, "stopped"); }
		version = field(row, "updated_at");
		previous = ident(row);
	}
	if retry_revision(m_len(version), m_eq(current, version), m_len(base), target, previous) { return 1; }
	if m_eq(name, "time_entries") { return stale_timer(); }
	return fail(409, "The record changed on another device. Review your saved change before retrying.");
}

// Return the running row before an implicit stop, or zero when no other
// timer changes. The caller checks problem before performing any write.
fn check_timer_version(ticket, op, client, id, body, stop) {
	let expected = resolve_id(ticket, client, "time_entries", j_get(op, "expected_running_id"));
	if problem { return 0; }
	let existing = get("time_entries", id);
	if id && !visible("time_entries", existing) { return missing(); }
	if id && !check_write_version(ticket, op, client, "time_entries", id, field(existing, "updated_at")) { return 0; }
	if stop && m_len(field(existing, "ended_at")) { return stale_timer(); }
	let starting = !id && j_kind(j_get(body, "ended_at")) <= 0;
	let reopening = id && m_len(field(existing, "ended_at")) && j_kind(j_get(body, "ended_at")) == 0;
	if starting || reopening {
		let owner = user_id();
		if id { owner = j_integer(existing, "user_id"); }
		else if expected {
			let previous = get("time_entries", expected);
			if !visible("time_entries", previous) { return stale_timer(); }
			owner = j_integer(previous, "user_id");
			if !j_get(body, "user_id") { put(body, "user_id", nullable_id(owner)); }
		}
		if j_get(body, "user_id") { owner = j_integer(body, "user_id"); }
		if !admin() && owner != user_id() { return denied(); }
		let running = running_for(owner);
		if word(running, 0) != expected { return stale_timer(); }
		if starting && !check_write_version(ticket, op, client, "time_entries", expected, word(running, 7)) { return 0; }
		return record("time_entries", running);
	}
	return 0;
}

// Capture the exact version in the same transaction as the two writes and
// the receipt. A retry must never pick up another device's later revision.
fn timer_change(before, id, body, start, stop) {
	let result = 0;
	if start { result = start_timer(body); }
	else if stop { result = stop_timer(id, body); }
	else { result = change("time_entries", id, body); }
	if !before || !result || problem { return result; }
	let closed = get("time_entries", ident(before));
	let prior = field(before, "updated_at");
	if !retry_stopped(ident(closed), ident(result), j_integer(closed, "user_id") == j_integer(result, "user_id"),
		m_eq(field(closed, "ended_at"), field(result, "started_at")), instant(prior), instant(field(closed, "updated_at"))) {
		return fail(409, "Could not confirm the stopped timer.");
	}
	let revision = project_fields(closed, "id updated_at");
	j_add(revision, "previous_updated_at", j_text(prior));
	j_add(result, "stopped", revision);
	return result;
}

fn offline_mutation(ticket, op, client, name, part) {
	let method = j_string(op, "method");
	let body = j_get(op, "body");
	if j_kind(body) != 4 { return field_error("body"); }
	let action = next(part);
	if next(action) { return field_error("path"); }
	let timer = m_eq(name, "time_entries");
	let start = timer && part && m_eq(j_value(part), "start") && !action;
	let stop = timer && action && m_eq(j_value(action), "stop");
	if action && !stop { return field_error("path"); }
	let id = 0;
	if part && !start {
		id = resolve_id(ticket, client, name, j_parse(j_value(part)));
		if id <= 0 { return field_error("id"); }
	}
	if id && !stop {
		if !m_eq(method, "PATCH") && !m_eq(method, "DELETE") { return field_error("method"); }
	} else if !m_eq(method, "POST") { return field_error("method"); }
	if !retry_alias(j_integer(op, "local_id"), id, m_eq(method, "POST")) { return field_error("local_id"); }
	if timer {
		let before = check_timer_version(ticket, op, client, id, body, stop);
		if problem { return 0; }
		if !m_eq(method, "DELETE") { return timer_change(before, id, body, start, stop); }
	}
	if !timer && id {
		let row = get(name, id);
		if !visible(name, row) { return missing(); }
		if !check_write_version(ticket, op, client, name, id, field(row, "updated_at")) { return 0; }
	}
	// Older queued quick adds carry only the list and item name.
	if m_eq(name, "shopping_list_items") && !id {
		set_default(body, "quantity", j_number(1));
		set_default(body, "unit", j_text("pcs"));
		set_default(body, "done", boolean(0));
	}
	if m_eq(name, "shopping_list_items") && j_kind(j_get(body, "shopping_list_id")) == 1 {
		let list = resolve_id(ticket, client, "shoppinglists", j_get(body, "shopping_list_id"));
		if !list { return 0; }
		put(body, "shopping_list_id", j_number(list));
	}
	if m_eq(method, "DELETE") {
		if m_eq(name, "shopping_list_items") { return change(name, id, j_parse("{\"removed\":true}")); }
		if !delete_resource(name, id) { return 0; }
		let result = j_object();
		j_add(result, "deleted", boolean(1));
		j_add(result, "id", j_number(id));
		return result;
	}
	return change(name, id, body);
}

fn apply_offline_change(op, client, session_id) {
	if !only_fields(op, "id path method body local_id expected_running_id expected_updated_at base_operation_id") { return 0; }
	let path = j_string(op, "path");
	if !starts(path, "/api/") { return field_error("path"); }
	let section = first(split(path + 5, 47));
	let name = j_string(routes, j_value(section));
	if mono_sync_mode(sync_resources, name) && !resource_allowed(name, 1) { return denied(); }
	let ticket = mono_sync_ticket();
	let decision = mono_sync_prepare(ticket, db, query, sync_resources, user_id(), client, session_id, name, op);
	if decision == 200 { return retry_result(mono_sync_previous(ticket), client); }
	if decision == 409 { return fail(409, "The session, operation or local ID conflicts with sync history. Review this change."); }
	if decision == 400 { return fail(400, "Invalid offline resource or operation ID."); }
	if decision != 201 { return db_error(); }
	let result = offline_mutation(ticket, op, client, name, next(section));
	if !result || problem { return 0; }
	let encoded = bounded_json(result);
	if !encoded { return 0; }
	if m_len(encoded) > 261888 { return fail(413, "Saved result too large."); }
	let staged = mono_sync_stage(ticket, encoded);
	if !retry_commit(result, staged, problem) { return db_error(); }
	return result;
}

fn sync_offline(method, body) {
	let out = j_object();
	if m_eq(method, "GET") {
		let session_id = mono_sync_session(db, query);
		if !session_id { return db_error(); }
		j_add(out, "sync_session", j_text(session_id));
		return out;
	}
	if !m_eq(method, "POST") { return method_error(); }
	if !only_fields(body, "account user_id client_id sync_session operations") { return 0; }
	let valid = mono_sync_envelope(body, user_id(), device_key());
	if valid == 401 { return fail(401, "Sign in to the account that saved these changes."); }
	if valid != 200 { return fail(400, "Invalid sync request."); }
	let client = j_string(body, "client_id");
	let session_id = j_string(body, "sync_session");
	let operations = j_get(body, "operations");
	if !db_end() { return 0; }
	let results = j_add(out, "results", j_array());
	let op = first(operations);
	while op {
		let row = j_add(results, 0, j_object());
		j_add(row, "id", j_text(j_string(op, "id")));
		let result = 0;
		// Each result is one transaction, including its durable receipt.
		if db_start(1) { result = apply_offline_change(op, client, session_id); }
		if !result && !problem { fail(500, "Could not apply the saved change."); }
		db_end();
		if problem {
			j_add(row, "status", j_number(status));
			j_add(row, "error", j_text(problem));
		} else {
			j_add(row, "status", j_number(200));
			j_add(row, "result", result);
		}
		op = next(op);
	}
	status = 200;
	problem = 0;
	return out;
}

fn device_key() {
	let identity = project_fields(viewer, "id username created_at");
	return digest(j_encode(identity));
}

// Drafts may contain values the user can no longer read. Changing access
// invalidates them without changing the owner of pending offline writes.
fn access_revision() {
	let state = j_array();
	j_add(state, 0, j_number(actor_access));
	let kind = first(split("shopping_list_members todo_list_members", 32));
	while kind {
		let rows = scan(j_value(kind));
		let roles = j_add(state, 0, j_object());
		let i = 0;
		while i < count(rows) {
			let raw = at(rows, i);
			if word(raw, 1) == user_id() {
				let role = word(raw, 2);
				if m_eq(j_value(kind), "shopping_list_members") { role = role_rank(role); }
				j_add(roles, m_int(word(raw, 0)), j_number(role));
			}
			i = i + 1;
		}
		kind = next(kind);
	}
	return digest(j_encode(state));
}

fn device_rows(name, max, fields) {
	let data = j_array();
	if !resource_allowed(name, 0) { return data; }
	let rows = scan(name);
	let i = count(rows);
	let used = 0;
	let removed = 0;
	while i && !problem {
		i = i - 1;
		let raw = at(rows, i);
		let include = raw_visible(name, raw);
		if m_eq(name, "shopping_list_items") && include && word(raw, 7) {
			removed = removed + 1;
			if removed > 250 { include = 0; }
		}
		if include {
			if used >= max { return fail(413, "Too many records for device storage."); }
			let row = exposed(name, record(name, raw));
			if fields { row = project_fields(row, fields); }
			j_add(data, 0, row);
			used = used + 1;
		}
	}
	return data;
}

// Refresh explicitly opened history outside the standard device window.
// Every ID must still belong to this user or a currently shared list.
fn device_history(out, key, name, timer) {
	let requested = web_get(key);
	let retained = j_add(out, m_cat("kept_", key), j_array());
	if !m_len(requested) { return 1; }
	let ids = split(requested, 44);
	if array_len(ids) > 100 || load8(requested + m_len(requested) - 1) == 44 { return field_error(key); }
	let seen = j_object();
	let data = j_get(out, key);
	let row = first(data);
	while row {
		if timer || m_len(field(row, "removed_at")) { j_add(seen, field(row, "id"), boolean(1)); }
		row = next(row);
	}
	let part = first(ids);
	while part && !problem {
		let id = m_number(j_value(part));
		if id <= 0 || id > 9007199254740991 || !m_eq(m_int(id), j_value(part)) { return field_error(key); }
		if !j_get(seen, j_value(part)) {
			let raw = raw_by_id(name, id);
			let allowed = 0;
			if timer { allowed = raw && word(raw, 1) == user_id() && word(raw, 5) && raw_visible(name, raw); }
			else { allowed = raw && word(raw, 7) && raw_visible(name, raw); }
			if allowed {
				j_add(seen, j_value(part), boolean(1));
				j_add(retained, 0, j_number(id));
				j_add(data, 0, exposed(name, record(name, raw)));
			}
		}
		part = next(part);
	}
	return !problem;
}

// Keep device data independent of the administrator's reporting selection.
fn offline_snapshot() {
	if !session { return denied(); }
	if !check_params("entries items") { return 0; }
	let out = j_object();
	j_add(out, "account", j_text(device_key()));
	j_add(out, "user", project_fields(viewer, "id username name"));
	j_add(out, "permissions", access_fields(actor_access));
	j_add(out, "access_revision", j_text(access_revision()));
	j_add(out, "lists", device_rows("shoppinglists", 2000, "id name hidden role updated_at"));
	j_add(out, "items", device_rows("shopping_list_items", 20000, 0));
	j_add(out, "projects", device_rows("projects", 10000, "id name client_id archived_at color"));
	j_add(out, "clients", device_rows("clients", 10000, "id name"));
	let entries = j_add(out, "entries", j_array());
	let rows = select_rows("time_entries", 0);
	let running = running_for(user_id());
	if running && can("time:read") { j_add(entries, 0, exposed("time_entries", record("time_entries", running))); }
	let i = 0;
	let used = 0;
	let latest_omitted = 0;
	while i < size_of(rows) && !problem {
		let row = item_at(rows, i);
		if word(row, 1) == user_id() && word(row, 5) {
			if used < 500 {
				j_add(entries, 0, exposed("time_entries", record("time_entries", row)));
				used = used + 1;
			} else if !latest_omitted || compare(word(row, 5), latest_omitted) > 0 {
				// Entries can overlap. A much older start can still contribute
				// to a recent day, so only the end bounds complete reports.
				latest_omitted = word(row, 5);
			}
		}
		i = i + 1;
	}
	j_add(out, "incomplete_before", maybe_text(latest_omitted));
	if problem || !device_history(out, "entries", "time_entries", 1) || !device_history(out, "items", "shopping_list_items", 0) { return 0; }
	j_add(out, "saved_at", j_text(now_iso()));
	return out;
}
