import "auth.flex";

fn member_raw(name, id, user) {
	let rows = scan(member_table(name));
	let i = 0;
	while i < count(rows) {
		let row = at(rows, i);
		if word(row, 0) == id && word(row, 1) == user { return row; }
		i = i + 1;
	}
	return 0;
}

fn member_role(name, member) {
	if !member { return 0; }
	let role = word(member, 2);
	if !shopping(name) { return role; }
	if m_eq(role, "editor") { return 2; }
	if m_eq(role, "viewer") { return 1; }
	return 0;
}

fn list_access(name, list, actor, member, edit) {
	return policy_list(actor, list, word(member, 1), word(member, 0), member_role(name, member), edit);
}

fn list_member(name, list, actor) {
	return list_access(name, list, actor, member_raw(name, list, actor), 0);
}

fn list_id(name, row) {
	if is_list_item(name) { return j_integer(row, list_key(name)); }
	return ident(row);
}

fn member_for(name, row) { return member_raw(name, list_id(name, row), user_id()); }

// Scans filter FlexDB rows before sorting, counting or paging. Detail reads
// and edits use the same decisions on decoded records, including new items.
fn record_access(name, row, raw) {
	let actor = user_id();
	if !web_require_login(actor) || (!row && !raw) { return 0; }
	if is_list(name) || is_list_item(name) {
		if !raw { return list_member(name, list_id(name, row), actor); }
		if is_list(name) { return list_member(name, word(raw, 0), actor); }
		return list_member(name, word(raw, 1), actor);
	}
	if m_eq(name, "time_entries") {
		let owner = j_integer(row, "user_id");
		if raw { owner = word(raw, 1); }
		return policy_time_visible(actor, owner, admin());
	}
	if contains_word("user_api_keys oauth_grants passkeys time_quick_actions", name) {
		let owner = j_integer(row, "user_id");
		if raw { owner = raw_field(name, raw, "user_id"); }
		return web_require_owner(actor, owner);
	}
	let guard = resource_info(name, "guard");
	if m_eq(guard, "admin-browser") { return admin_session(); }
	return m_eq(guard, "login");
}

fn visible(name, row) { return record_access(name, row, 0); }
fn raw_visible(name, raw) { return record_access(name, 0, raw); }

fn may_edit(name, row) {
	if !row { return 0; }
	if is_list(name) || is_list_item(name) { return list_access(name, list_id(name, row), user_id(), member_for(name, row), 1); }
	if !visible(name, row) { return 0; }
	if m_eq(name, "location_points") || m_eq(name, "tracks") {
		if admin() { return 1; }
		if !web_require_owner(user_id(), j_integer(row, "added_by")) { return 0; }
		let track = j_integer(row, "track_id");
		return !track || web_require_owner(user_id(), word(raw_by_id("tracks", track), 4));
	}
	return !m_eq(name, "jobs");
}

fn exposed(name, row) {
	if m_eq(name, "users") { return public_user(row); }
	if m_eq(name, "user_api_keys") { return project_fields(row, "id name prefix created_at last_used_at"); }
	if m_eq(name, "oauth_grants") { return project_fields(row, "id client_id scope resource created_at last_used_at revoked_at"); }
	if m_eq(name, "passkeys") { return project_fields(row, "id created_at last_used_at transports"); }
	if m_eq(name, "external_integrations") { return integration_info(row); }
	if m_eq(name, "import_schedules") { return row; }
	if m_eq(name, "jobs") { return project_fields(row, "id schedule_id integration_id type status processed_rows total_rows params_json cursor_json result_json error_json error_message started_at finished_at created_at updated_at"); }
	if is_list(name) {
		let member = record(member_table(name), member_for(name, row));
		if !member { return missing(); }
		let role = j_get(member, "role");
		put(row, "role", j_new(j_kind(role), j_value(role)));
		put(row, "hidden", boolean(truth(member, "hidden")));
	}
	return row;
}

fn only_fields(body, names) {
	if j_kind(body) != 4 { return fail(400, "Expected an object."); }
	let p = first(body);
	while p {
		if !contains_word(names, key(p)) { return fail(400, m_cat("Unknown field: ", key(p))); }
		p = next(p);
	}
	return 1;
}

fn field_error(col) { return fail(400, m_cat("Invalid field: ", col)); }

fn checked(name, col, node) {
	let type = type_for(name, col);
	if j_kind(node) == 0 && optional(type) { return nothing(); }
	if starts(type, "int") {
		if j_kind(node) != 1 || j_value(node) > 9007199254740991 || j_value(node) < 0 { return field_error(col); }
		return j_number(j_value(node));
	}
	if starts(type, "bool") {
		if j_kind(node) != 5 { return field_error(col); }
		return boolean(j_value(node));
	}
	if starts(type, "decimal") {
		if j_kind(node) != 1 && j_kind(node) != 6 { return field_error(col); }
		let text = scalar_text(node);
		scaled(text, 4);
		if problem { return 0; }
		return j_new(6, text);
	}
	if j_kind(node) != 2 || m_len(j_value(node)) > 8192 { return field_error(col); }
	let text = trim(j_value(node));
	if m_eq(name, "location_points") && m_eq(col, "name") && !m_len(text) { return field_error(col); }
	if !m_len(text) && optional(type) { return nothing(); }
	if !m_len(text) { return field_error(col); }
	if starts(type, "timestamp") {
		let ms = instant(text);
		if !valid_instant(ms) { return field_error(col); }
		if !inventory_date(name, col) { text = iso(ms); }
	}
	return j_text(text);
}

fn set_default(row, name, value) {
	if !j_get(row, name) { put(row, name, value); }
	return row;
}

fn apply_body(name, row, body) {
	let writable = resource_info(name, "writable");
	if m_eq(name, "users") && admin_session() { writable = m_cat(writable, " password_hash"); }
	if !only_fields(body, writable) { return 0; }
	let p = first(body);
	while p {
		let col = key(p);
		if !contains_word("password removed hidden", col) {
			let value = checked(name, col, p);
			if !value { return 0; }
			put(row, col, value);
		}
		p = next(p);
	}
	return row;
}
