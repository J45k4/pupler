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

fn editor(name, member) {
	if !member { return 0; }
	if shopping(name) { return m_eq(word(member, 2), "editor"); }
	return word(member, 2) == 2;
}

fn member_for(name, row) {
	let id = ident(row);
	if is_list_item(name) { id = j_integer(row, list_key(name)); }
	return member_raw(name, id, user_id());
}

fn visible(name, row) {
	if !viewer || !row { return 0; }
	if is_list(name) || is_list_item(name) { return member_for(name, row) != 0; }
	if m_eq(name, "time_entries") { return admin() || j_integer(row, "user_id") == user_id(); }
	if contains_word("user_api_keys oauth_grants passkeys time_quick_actions", name) { return j_integer(row, "user_id") == user_id(); }
	if contains_word("users external_integrations import_schedules jobs", name) { return admin() && !api_key; }
	return 1;
}

fn may_edit(name, row) {
	if !visible(name, row) { return 0; }
	if is_list(name) || is_list_item(name) { return editor(name, member_for(name, row)); }
	if m_eq(name, "location_points") || m_eq(name, "tracks") {
		if admin() { return 1; }
		if j_integer(row, "added_by") != user_id() { return 0; }
		let track = j_integer(row, "track_id");
		return !track || word(raw_by_id("tracks", track), 4) == user_id();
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
		let ms = timestamp(text);
		if ms < 0 { return field_error(col); }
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
	if m_eq(name, "users") && admin() && !api_key { writable = m_cat(writable, " password_hash"); }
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
