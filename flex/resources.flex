import "access.flex";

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

// Keep the published todo API codes (1 viewer, 2 editor). Rank is
// independent of those codes. Shopping lists and MCP use role names.
fn role_rank(role) {
	if m_eq(role, "viewer") { return 1; }
	if m_eq(role, "contributor") { return 2; }
	if m_eq(role, "editor") { return 3; }
	if m_eq(role, "manager") { return 4; }
	return 0;
}

fn role_name(rank) {
	if rank == 1 { return "viewer"; }
	if rank == 2 { return "contributor"; }
	if rank == 3 { return "editor"; }
	if rank == 4 { return "manager"; }
	return "";
}

fn todo_rank(code) {
	if code == 2 { return 3; }
	if code == 3 { return 2; }
	if code == 1 || code == 4 { return code; }
	return 0;
}

fn role_value(name, rank) {
	if shopping(name) { return j_text(role_name(rank)); }
	return j_number(todo_rank(rank));
}

fn member_rank(name, member) {
	if !member { return 0; }
	if shopping(name) { return role_rank(word(member, 2)); }
	return todo_rank(word(member, 2));
}

fn list_access(name, list, actor, member, required) {
	return policy_list(actor, list, word(member, 1), word(member, 0), member_rank(name, member), required,
		resource_allowed(name, required > 1));
}

fn list_member(name, list, actor) {
	return list_access(name, list, actor, member_raw(name, list, actor), 1);
}

fn list_id(name, row) {
	if is_list_item(name) { return j_integer(row, list_key(name)); }
	return ident(row);
}

fn member_for(name, row) { return member_raw(name, list_id(name, row), user_id()); }

// An administrator can attach a point to a different person's track. Both
// owners matter for personal access, including filtering and point counts.
fn location_allowed(name, row, raw, edit) {
	let owner = j_integer(row, "added_by");
	let track = j_integer(row, "track_id");
	if raw {
		owner = raw_field(name, raw, "added_by");
		track = raw_field(name, raw, "track_id");
	}
	let shared = can("locations:all");
	if !policy_location(user_id(), owner, admin(), shared, edit) { return 0; }
	if !track || (shared && !edit) { return 1; }
	return policy_location(user_id(), word(raw_by_id("tracks", track), 4), admin(), shared, edit);
}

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
		return can("time:read") && policy_time_visible(actor, owner, admin());
	}
	if contains_word("user_api_keys oauth_grants passkeys time_quick_actions", name) {
		if m_eq(name, "time_quick_actions") && !can("time:read") { return 0; }
		let owner = j_integer(row, "user_id");
		if raw { owner = raw_field(name, raw, "user_id"); }
		return web_require_owner(actor, owner);
	}
	if !resource_allowed(name, 0) { return 0; }
	if contains_word("location_points tracks", name) { return location_allowed(name, row, raw, 0); }
	return 1;
}

fn visible(name, row) { return record_access(name, row, 0); }
fn raw_visible(name, raw) { return record_access(name, 0, raw); }

fn may_edit(name, row) {
	if !row { return 0; }
	if is_list(name) { return list_access(name, ident(row), user_id(), member_for(name, row), 4); }
	if is_list_item(name) { return list_access(name, list_id(name, row), user_id(), member_for(name, row), 3); }
	if !visible(name, row) || !resource_allowed(name, 1) { return 0; }
	if contains_word("location_points tracks", name) { return location_allowed(name, row, 0, 1); }
	return !m_eq(name, "jobs");
}

// Also sanitize saved sync results, which may contain nested records
// expanded before the caller's permissions changed.
fn redact_links(row) {
	if !row { return 0; }
	let col = first(row);
	while col {
		let target = reference(key(col));
		if target && !m_eq(target, "users") && !expand_link(target) {
			let prop = m_slice(key(col), m_len(key(col)) - 3);
			if !resource_allowed(target, 0) { put(row, key(col), nothing()); }
			if j_get(row, prop) { put(row, prop, nothing()); }
		}
		col = next(col);
	}
	if j_kind(j_get(row, "project")) == 4 { redact_links(j_get(row, "project")); }
	if j_kind(j_get(row, "receipt_item")) == 4 { redact_links(j_get(row, "receipt_item")); }
	return row;
}

fn exposed(name, row) {
	if m_eq(name, "users") { return user_access_details(row); }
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
	return redact_links(row);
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
	if m_eq(name, "users") && admin_session() { writable = m_cat(writable, " password_hash permissions access_profile shared_lists"); }
	if !only_fields(body, writable) { return 0; }
	let p = first(body);
	while p {
		let col = key(p);
		if !contains_word("password removed hidden permissions access_profile shared_lists", col) {
			// A client may supply an empty optional field on creation. It
			// must never create, replace or detach a link it cannot see.
			if !may_reference(col) && (j_kind(p) || j_integer(row, col)) { return denied(); }
			let value = checked(name, col, p);
			if !value { return 0; }
			put(row, col, value);
		}
		p = next(p);
	}
	return row;
}
