import "resources.flex";

fn save_member(name, list, target, role, raw) {
	let row = j_object();
	if raw { row = record(member_table(name), raw); }
	if shopping(name) {
		if j_kind(role) != 2 || !role_rank(j_value(role)) { return field_error("role"); }
	} else if j_kind(role) != 1 || !todo_rank(j_value(role)) { return field_error("role"); }
	put(row, list_key(name), j_number(list));
	put(row, "user_id", j_number(target));
	put(row, "role", j_new(j_kind(role), j_value(role)));
	set_default(row, "hidden", boolean(0));
	return save(member_table(name), raw, row);
}

fn own_list(name, id) {
	return save_member(name, id, user_id(), role_value(name, 4), 0);
}

// All pre-upgrade editors could manage sharing. Preserve that once.
fn upgrade_list_managers(name) {
	let rows = scan(member_table(name));
	let i = 0;
	while i < count(rows) && !problem {
		let raw = at(rows, i);
		if member_rank(name, raw) == 3 {
			save_member(name, word(raw, 0), word(raw, 1), role_value(name, 4), raw);
		}
		i = i + 1;
	}
	return !problem;
}

fn default_list(name, title) {
	let row = get(name, 1);
	if !row {
		row = j_object();
		put(row, "name", j_text(title));
		if !save(name, 0, row) { return 0; }
	}
	return own_list(name, ident(row));
}

fn change_list(name, before, row, body) {
	if j_get(body, "hidden") {
		if !before || j_kind(j_get(body, "hidden")) != 5 { return field_error("hidden"); }
		let raw = member_for(name, row);
		let member = record(member_table(name), raw);
		if !member { return missing(); }
		put(member, "hidden", boolean(truth(body, "hidden")));
		if !save(member_table(name), raw, member) { return 0; }
	}
	if !before || j_get(body, "name") {
		if before && !may_edit(name, row) { return denied(); }
		if !save(name, before, row) { return 0; }
		if !before && !own_list(name, ident(row)) { return 0; }
	}
	return exposed(name, row);
}

fn list_detail(name, id) {
	let row = get(name, id);
	if !visible(name, row) { return missing(); }
	let members = j_add(row, "members", j_array());
	let rows = scan(member_table(name));
	let selected = m_take(8 + 8 * count(rows));
	let n = 0;
	let i = 0;
	while i < count(rows) {
		let raw = at(rows, i);
		if word(raw, 0) == id {
			n = n + 1;
			store64(selected + n * 8, raw);
		}
		i = i + 1;
	}
	store64(selected, n);
	sort_rows(selected, 1, 1, 1);
	i = 0;
	while i < n {
		let raw = item_at(selected, i);
		let member = project_fields(record(member_table(name), raw), "user_id role created_at");
		j_add(member, "user", project_fields(get("users", word(raw, 1)), "id name username"));
		j_add(members, 0, member);
		i = i + 1;
	}
	return exposed(name, row);
}

fn membership(name, id, target, method, body) {
	let who = member_raw(name, id, user_id());
	if !who { return missing(); }
	if !list_access(name, id, user_id(), who, 4) { return denied(); }
	if m_eq(method, "GET") && !target {
		let result = j_object();
		j_add(result, "list_id", j_number(id));
		let candidates = j_add(result, "users", j_array());
		let rows = scan("users");
		let i = 0;
		while i < count(rows) {
			let row = record("users", at(rows, i));
			if m_len(field(row, "username")) && !member_raw(name, id, ident(row)) {
				j_add(candidates, 0, project_fields(row, "id name username"));
			}
			i = i + 1;
		}
		return result;
	}
	if m_eq(method, "POST") && !target {
		if !only_fields(body, "username role") { return 0; }
		let user = find_text("users", "username", trim(j_string(body, "username")));
		if !user { return missing(); }
		if member_raw(name, id, ident(user)) { return fail(409, "Already a member."); }
		if !save_member(name, id, ident(user), j_get(body, "role"), 0) { return 0; }
		status = 201;
	} else if target && (m_eq(method, "PATCH") || m_eq(method, "DELETE")) {
		let raw = member_raw(name, id, target);
		if !raw { return missing(); }
		if target == user_id() { return fail(400, "You cannot change your own access."); }
		if m_eq(method, "DELETE") {
			remove_row(member_table(name), raw);
			status = 204;
			return nothing();
		}
		if !only_fields(body, "role") || !save_member(name, id, target, j_get(body, "role"), raw) { return 0; }
	} else { return fail(405, "Method not allowed."); }
	return list_detail(name, id);
}

// Contributors may toggle active items only. Even a PUT or an offline
// retry cannot change a title, move an item or unarchive it this way.
fn can_tick(name, row) {
	if !is_list_item(name) || !row { return 0; }
	if shopping(name) && m_len(field(row, "removed_at")) { return 0; }
	if !shopping(name) && j_integer(row, "status") == 3 { return 0; }
	return list_access(name, list_id(name, row), user_id(), member_for(name, row), 2);
}

fn tick_only(name, row, body) {
	let state = j_integer(body, "status");
	if shopping(name) {
		state = 0;
		if j_kind(j_get(body, "done")) == 5 { state = 1 + truth(body, "done"); }
	}
	return policy_toggle(can_tick(name, row), j_count(body), state);
}

fn share_on_invite(id, shares) {
	if !shares { return 1; }
	if !admin_session() || user_id() == id { return denied(); }
	if j_kind(shares) != 3 || j_count(shares) > 200 { return field_error("shared_lists"); }
	let entry = first(shares);
	while entry {
		if !only_fields(entry, "type list_id role") { return 0; }
		let kind = j_string(entry, "type");
		let name = "todo_lists";
		if m_eq(kind, "shopping") { name = "shoppinglists"; }
		else if !m_eq(kind, "todo") { return field_error("type"); }
		let list = j_integer(entry, "list_id");
		let rank = role_rank(j_string(entry, "role"));
		if !rank || list <= 0 { return field_error("shared_lists"); }
		if !list_access(name, list, user_id(), member_raw(name, list, user_id()), 4) { return denied(); }
		if member_raw(name, list, id) { return fail(409, "Already a member."); }
		if !save_member(name, list, id, role_value(name, rank), 0) { return 0; }
		entry = next(entry);
	}
	return 1;
}

fn validate_item(name, before, row, body) {
	if before && j_get(body, list_key(name)) && j_integer(row, list_key(name)) != word(before, 1) {
		return fail(400, "Items cannot change lists.");
	}
	if !visible(name, row) { return missing(); }
	if !may_edit(name, row) && !(before && tick_only(name, row, body)) { return denied(); }
	if shopping(name) {
		if !j_get(row, "done") { return field_error("done"); }
		let removed = j_get(body, "removed");
		if removed && j_kind(removed) != 5 { return field_error("removed"); }
		if truth(body, "removed") {
			if truth(body, "done") { return fail(400, "An item cannot be both bought and removed."); }
			if !m_len(field(row, "removed_at")) { put(row, "removed_at", j_text(now_iso())); }
			put(row, "done", boolean(0));
		} else if removed || truth(body, "done") { put(row, "removed_at", nothing()); }
	} else {
		set_default(row, "status", j_number(1));
		let state = j_integer(row, "status");
		if state < 1 || state > 3 { return field_error("status"); }
		if state == 1 { put(row, "completed_at", nothing()); }
		else if state == 2 && !m_len(field(row, "completed_at")) { put(row, "completed_at", j_text(now_iso())); }
	}
	return 1;
}
