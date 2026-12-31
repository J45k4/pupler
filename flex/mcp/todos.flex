import "collections.flex";

fn mcp_todo_role(row) {
	if !row { return 0; }
	let role = role_name(todo_rank(j_integer(row, "role")));
	put(row, "role", j_text(role));
	return row;
}

fn mcp_todo_list(row, personal) {
	if !row { return 0; }
	let members = j_get(row, "members");
	let member = first(members);
	while member {
		mcp_todo_role(member);
		member = next(member);
	}
	if personal { return mcp_todo_role(row); }
	let out = project_fields(row, "id name created_at updated_at");
	j_add(out, "members", members);
	return out;
}

fn mcp_todo_state(state) {
	if m_eq(state, "done") { return 2; }
	if m_eq(state, "archived") { return 3; }
	return 1;
}

fn mcp_todo_result(row) {
	let value = j_integer(row, "status");
	let state = "open";
	if value == 2 { state = "done"; }
	if value == 3 { state = "archived"; }
	put(row, "status", j_text(state));
	return row;
}

fn mcp_todo_match(raw, args) {
	let list = j_integer(args, "list_id");
	if list && word(raw, 1) != list { return 0; }
	let state = field(args, "status");
	if !m_eq(state, "all") && mcp_todo_state(state) != word(raw, 4) { return 0; }
	if j_get(args, "due_after") || j_get(args, "due_before") {
		if !word(raw, 5) { return 0; }
		let due = instant(word(raw, 5));
		if !valid_instant(due) { return 0; }
		if j_get(args, "due_after") && due < instant(field(args, "due_after")) { return 0; }
		if j_get(args, "due_before") && due > instant(field(args, "due_before")) { return 0; }
	}
	return 1;
}

// MCP keeps the submitted offset and distinguishes an explicit null completion
// time from a missing one. Automatic changes never appear in write-only replies.
fn mcp_write_todo(id, list, changes) {
	let raw = raw_by_id("todos", id);
	let row = record("todos", raw);
	if !id {
		row = j_object();
		j_add(row, "todo_list_id", j_number(list));
	}
	if !visible("todos", row) { return fail(404, "Todo not found"); }
	if !may_edit("todos", row) {
		let state = 0;
		if j_get(changes, "status") { state = mcp_todo_state(field(changes, "status")); }
		if !id || !policy_toggle(can_tick("todos", row), j_count(changes), state) {
			return fail(403, "Editor access required");
		}
	}
	let previous = j_integer(row, "status");
	let item = first(changes);
	while item {
		if contains_word("title notes due_at completed_at", key(item)) {
			put(row, key(item), j_new(j_kind(item), j_value(item)));
		}
		item = next(item);
	}
	if j_get(changes, "status") {
		let state = mcp_todo_state(field(changes, "status"));
		put(row, "status", j_number(state));
		if !j_get(changes, "completed_at") {
			if state == 1 { put(row, "completed_at", nothing()); }
			if state == 2 && (previous != 2 || !m_len(field(row, "completed_at"))) { put(row, "completed_at", j_text(now_iso())); }
		}
	}
	if !save("todos", raw, row) { return 0; }
	if id && !mcp_can("todos:read") {
		let out = project_fields(changes, "title notes due_at status completed_at");
		j_add(out, "id", j_number(id));
		j_add(out, "updated_at", j_text(field(row, "updated_at")));
		return out;
	}
	return mcp_todo_result(get("todos", ident(row)));
}

fn mcp_todo_members(tool, list, args) {
	let target = j_integer(args, "user_id");
	if m_eq(tool, "remove_todo_list_member") { return mcp_success(membership("todo_lists", list, target, "DELETE", j_object())); }
	let method = "PATCH";
	if m_eq(tool, "share_todo_list") { method = "POST"; }
	let body = project_fields(args, "username");
	j_add(body, "role", role_value("todo_lists", role_rank(field(args, "role"))));
	let row = membership("todo_lists", list, target, method, body);
	if !row { return 0; }
	if mcp_can("todos:read") { return mcp_todo_list(row, 0); }
	let out = project_fields(args, "list_id role");
	if !target { target = ident(find_text("users", "username", field(args, "username"))); }
	j_add(out, "user_id", j_number(target));
	return out;
}

fn mcp_todos(tool, args) {
	let list = j_integer(args, "list_id");
	let id = j_integer(args, "todo_id");
	if m_eq(tool, "list_todo_lists") { return mcp_page("todo_lists", "todo_lists", args); }
	if m_eq(tool, "create_todo_list") { return mcp_todo_role(change("todo_lists", 0, args)); }
	if list && !list_member("todo_lists", list, user_id()) { return fail(404, "Todo list not found"); }
	if m_eq(tool, "list_todos") { return mcp_page("todos", "todos", args); }
	if m_eq(tool, "get_todo") {
		let row = get("todos", id);
		if !visible("todos", row) { return fail(404, "Todo not found"); }
		return mcp_todo_result(row);
	}
	if m_eq(tool, "create_todo") { return mcp_write_todo(0, list, args); }
	if m_eq(tool, "update_todo") { return mcp_write_todo(id, 0, j_get(args, "changes")); }
	if m_eq(tool, "delete_todo") { return mcp_success(delete_resource("todos", id)); }
	if m_eq(tool, "get_todo_list") { return mcp_todo_list(list_detail("todo_lists", list), 1); }
	if m_eq(tool, "list_todo_list_members") {
		let row = mcp_todo_list(list_detail("todo_lists", list), 0);
		let out = j_object();
		j_add(out, "members", j_get(row, "members"));
		return out;
	}
	if m_eq(tool, "rename_todo_list") || m_eq(tool, "set_todo_list_visibility") {
		let row = change("todo_lists", list, project_fields(args, "name hidden"));
		if !row { return 0; }
		let personal = j_get(args, "hidden");
		if mcp_can("todos:read") { return mcp_todo_list(list_detail("todo_lists", list), personal); }
		if personal { return mcp_todo_role(project_fields(row, "id role hidden")); }
		return project_fields(row, "id name updated_at");
	}
	if m_eq(tool, "delete_todo_list") { return mcp_success(delete_resource("todo_lists", list)); }
	return mcp_todo_members(tool, list, args);
}
