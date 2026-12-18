import "spending.flex";

// A bounded process-local retry ledger matches the existing offline protocol.
// Reserve room before committing each change. An unknown session after a
// restart is a conflict, never permission to apply the same change again.
global retry_memory = 0;
global retry_count = 0;
global retry_used = 0;
global sync_session = 0;

fn uuid() {
	let h = digest(token());
	let out = m_take(37);
	let i = 0;
	let at = 0;
	while i < 36 {
		if i == 8 || i == 13 || i == 18 || i == 23 { store8(out + i, 45); }
		else { store8(out + i, load8(h + at)); at = at + 1; }
		i = i + 1;
	}
	store8(out + 14, 52);
	store8(out + 19, load8("89ab" + (load8(h + 32) & 3)));
	store8(out + 36, 0);
	return out;
}

fn valid_uuid(id) {
	if m_len(id) != 36 { return 0; }
	let i = 0;
	while i < 36 {
		let c = mono_mp_lower(load8(id + i));
		if i == 8 || i == 13 || i == 18 || i == 23 {
			if c != 45 { return 0; }
		} else if (c < 48 || c > 57) && (c < 97 || c > 102) { return 0; }
		i = i + 1;
	}
	return 1;
}

fn reset_retries() {
	if !retry_memory {
		retry_memory = alloc(33554432);
		m_assert(retry_memory > 0, "Offline storage unavailable");
		sync_session = m_take(37);
	}
	retry_count = 0;
	retry_used = 80000;
	m_copy(sync_session, uuid(), 37);
	return 1;
}

fn retry_entry(id, client, local) {
	let i = retry_count;
	while i {
		i = i - 1;
		let entry = load64(retry_memory + i * 8);
		if id && m_eq(load64(entry), id) { return entry; }
		if local && load64(entry + 8) == user_id() && load64(entry + 24) == local && m_eq(load64(entry + 16), client) { return entry; }
	}
	return 0;
}

fn retry_string(text) {
	let size = m_len(text) + 1;
	let ptr = retry_memory + retry_used;
	retry_used = retry_used + size;
	return m_copy(ptr, text, size);
}

fn remember_retry(id, client, local, hash, encoded) {
	let entry = retry_memory + retry_used;
	retry_used = retry_used + 48;
	store64(entry, retry_string(id));
	store64(entry + 8, user_id());
	store64(entry + 16, retry_string(client));
	store64(entry + 24, local);
	store64(entry + 32, retry_string(hash));
	store64(entry + 40, retry_string(encoded));
	retry_used = (retry_used + 7) / 8 * 8;
	store64(retry_memory + retry_count * 8, entry);
	retry_count = retry_count + 1;
	return 1;
}

fn retry_result(entry, client) {
	if !entry || load64(entry + 8) != user_id() || !m_eq(load64(entry + 16), client) {
		return fail(409, "A prior change needs to sync first.");
	}
	return j_parse(load64(entry + 40));
}

fn resolve_id(client, value) {
	if j_kind(value) <= 0 { return 0; }
	if j_kind(value) != 1 || !j_value(value) || j_value(value) < -2147483647 || j_value(value) > 9007199254740991 { return field_error("id"); }
	if j_value(value) > 0 { return j_value(value); }
	return ident(retry_result(retry_entry(0, client, j_value(value)), client));
}

fn stale_timer() { return fail(409, "The timer changed on another device. Review your saved change before retrying."); }

fn check_timer_version(op, client, id, body, stop) {
	let expected = resolve_id(client, j_get(op, "expected_running_id"));
	let version = j_string(op, "expected_updated_at");
	if m_len(j_string(op, "base_operation_id")) {
		let base = retry_entry(j_string(op, "base_operation_id"), client, 0);
		version = field(retry_result(base, client), "updated_at");
	}
	if problem { return 0; }
	let existing = get("time_entries", id);
	if id && !visible("time_entries", existing) { return missing(); }
	if id && m_len(version) && !m_eq(version, field(existing, "updated_at")) { return stale_timer(); }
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
		if starting && m_len(version) && !m_eq(version, word(running, 7)) { return stale_timer(); }
	}
	return !problem;
}

fn offline_mutation(op, client) {
	let path = j_string(op, "path");
	let method = j_string(op, "method");
	let body = j_get(op, "body");
	if j_kind(body) != 4 || !starts(path, "/api/") { return field_error("body"); }
	let section = first(split(path + 5, 47));
	let part = next(section);
	let action = next(part);
	let name = j_string(routes, j_value(section));
	if next(action) || !contains_word("shoppinglists shopping_list_items time_entries", name) { return field_error("path"); }
	let timer = m_eq(name, "time_entries");
	let start = timer && part && m_eq(j_value(part), "start") && !action;
	let stop = timer && action && m_eq(j_value(action), "stop");
	if action && !stop { return field_error("path"); }
	let id = 0;
	if part && !start {
		id = resolve_id(client, j_parse(j_value(part)));
		if id <= 0 { return field_error("id"); }
	}
	if id && !stop {
		if !m_eq(method, "PATCH") && !m_eq(method, "DELETE") { return field_error("method"); }
	} else if !m_eq(method, "POST") { return field_error("method"); }
	if timer && !check_timer_version(op, client, id, body, stop) { return 0; }
	// Older queued quick adds carry only the list and item name.
	if m_eq(name, "shopping_list_items") && !id {
		set_default(body, "quantity", j_number(1));
		set_default(body, "unit", j_text("pcs"));
		set_default(body, "done", boolean(0));
	}
	if m_eq(name, "shopping_list_items") && j_kind(j_get(body, "shopping_list_id")) == 1 {
		let list = resolve_id(client, j_get(body, "shopping_list_id"));
		if !list { return 0; }
		put(body, "shopping_list_id", j_number(list));
	}
	if start { return start_timer(body); }
	if stop { return stop_timer(id, body); }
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
	let id = j_string(op, "id");
	if !valid_uuid(id) { return field_error("id"); }
	if !m_eq(session_id, sync_session) { return fail(409, "This server session has ended. Check your data before retrying."); }
	let hash = digest(bounded_json(op));
	if problem { return 0; }
	let previous = retry_entry(id, client, 0);
	if previous {
		if !m_eq(load64(previous + 32), hash) { return fail(409, "This operation ID was already used."); }
		return retry_result(previous, client);
	}
	let local = j_integer(op, "local_id");
	if j_kind(j_get(op, "local_id")) > 0 && (local >= 0 || local < -2147483647) { return field_error("local_id"); }
	if local && retry_entry(0, client, local) { return fail(409, "This local ID was already used."); }
	if retry_count >= 10000 || retry_used > 33292288 { return fail(409, "Retry history is full. Start a new sync session."); }
	let result = offline_mutation(op, client);
	if !result || problem { return 0; }
	let encoded = bounded_json(result);
	if !encoded { return 0; }
	if m_len(encoded) > 261888 { return fail(413, "Saved result too large."); }
	if !db_end() { return 0; }
	remember_retry(id, client, local, hash, encoded);
	return result;
}

fn sync_offline(method, body) {
	let out = j_object();
	if m_eq(method, "GET") {
		if retry_count >= 10000 || retry_used > 33292288 { reset_retries(); }
		j_add(out, "sync_session", j_text(sync_session));
		return out;
	}
	if !m_eq(method, "POST") { return method_error(); }
	if !only_fields(body, "account user_id client_id sync_session operations") { return 0; }
	if j_integer(body, "user_id") != user_id() || (j_get(body, "account") && !m_eq(j_string(body, "account"), device_key())) { return fail(401, "Sign in to the account that saved these changes."); }
	let client = j_string(body, "client_id");
	let session_id = j_string(body, "sync_session");
	if !valid_uuid(client) || !valid_uuid(session_id) { return field_error("client_id"); }
	let operations = j_get(body, "operations");
	if j_kind(operations) != 3 || !first(operations) || array_len(operations) > 50 { return field_error("operations"); }
	if !db_end() { return 0; }
	let results = j_add(out, "results", j_array());
	let op = first(operations);
	while op {
		let row = j_add(results, 0, j_object());
		j_add(row, "id", j_text(j_string(op, "id")));
		let result = 0;
		if db_start(1) { result = apply_offline_change(op, client, session_id); }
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

fn device_rows(name, max, fields) {
	let data = j_array();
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
			if timer { allowed = raw && word(raw, 1) == user_id() && word(raw, 5); }
			else { allowed = raw && word(raw, 7) && raw_visible(name, raw); }
			if allowed {
				j_add(seen, j_value(part), boolean(1));
				j_add(retained, 0, j_number(id));
				j_add(data, 0, record(name, raw));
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
	j_add(out, "lists", device_rows("shoppinglists", 2000, "id name hidden role"));
	j_add(out, "items", device_rows("shopping_list_items", 20000, 0));
	j_add(out, "projects", device_rows("projects", 10000, "id name client_id archived_at color"));
	j_add(out, "clients", device_rows("clients", 10000, "id name"));
	let entries = j_add(out, "entries", j_array());
	let rows = select_rows("time_entries", 0);
	let running = running_for(user_id());
	if running { j_add(entries, 0, record("time_entries", running)); }
	let i = 0;
	let used = 0;
	let latest_omitted = 0;
	while i < size_of(rows) && !problem {
		let row = item_at(rows, i);
		if word(row, 1) == user_id() && word(row, 5) {
			if used < 500 {
				j_add(entries, 0, record("time_entries", row));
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
