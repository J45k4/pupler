import "receipts.flex";
import "todos.flex";
import "batch.flex";
import "shortcuts.flex";
import "reports.flex";

fn authenticate_mcp() {
	viewer = 0;
	session = 0;
	api_key = 0;
	mcp_grant = 0;
	mcp_required = 0;
	let secret = auth_bearer(authorization, "pmcp_");
	if !secret { return 0; }
	let access = find_text("oauth_tokens", "hash", digest(secret));
	let grant = access_grant(field(access, "grant_id"));
	if !oauth_bearer(oauth_valid(access), m_eq(field(access, "kind"), "access"), grant) { return 0; }
	mcp_grant = grant;
	viewer = get("users", j_integer(mcp_grant, "user_id"));
	if !viewer { return 0; }
	if writing {
		let raw = by_value("oauth_grants", "id", field(mcp_grant, "id"), 1);
		put(mcp_grant, "last_used_at", j_text(now_iso()));
		if !save("oauth_grants", raw, mcp_grant) { return 0; }
	}
	// Compute permissions for this request only, after persisting activity.
	// Never write a role-filtered set back over the owner's original grant.
	let scopes = field(mcp_grant, "scope");
	let bits = policy_delegated(scope_mask(scopes), load_access(), admin());
	linked_access = bits;
	j_add(mcp_grant, "permissions", j_number(bits));
	put(mcp_grant, "scope", j_text(scope_names(scopes, bits)));
	return 1;
}

fn bearer_challenge(scope) {
	let out = m_buffer();
	m_text(out, "Bearer ");
	if scope { m_text(out, "error=\"insufficient_scope\", "); }
	else { scope = oauth_scopes(); }
	m_text(out, "resource_metadata=\"");
	m_text(out, local_origin());
	m_text(out, "/.well-known/oauth-protected-resource/mcp\", scope=\"");
	m_text(out, scope);
	m_text(out, "\"");
	return m_data(out);
}

fn mcp_challenge(fd, scope) {
	let value = j_object();
	let code = 401;
	if scope {
		code = 403;
		j_add(value, "error", j_text("insufficient_scope"));
		j_add(value, "scope", j_text(scope));
	} else {
		j_add(value, "error", j_text("unauthorized"));
	}
	return json_reply(fd, code, value, m_cat("WWW-Authenticate: ", m_cat(bearer_challenge(scope), "\r\n")));
}

fn rpc_init(params) {
	return mcp_initialize(params, "pupler", "1.0.0", "Manage Pupler receipts, products, inventory, shopping lists, todos, time tracking, projects and clients. Time defaults to the connected user. Check the running timer before starting or switching. Resolve ambiguous project and client names using list_projects and list_clients. Prefer archiving shared projects and clients. Preview project merges first. Use the user's IANA timezone for calendar reports. Search products before creating new ones or matching receipt lines; ask about ambiguous products or unreadable amounts. Upload original image bytes using prepare_receipt_image_upload, then create_receipt with all lines and image_id. Reuse the same idempotency_key when retrying an import. Shopping lists are private to their members; viewers can read, contributors can tick items, editors can change items, and managers can change sharing. Members can hide or show lists for themselves using set_shopping_list_visibility; hiding does not change anyone else's view. Inventory is shared across users; search products before adding inventory items and consume items instead of deleting them when they are used up. Todo lists are private to their members; viewers can read, contributors can tick tasks, editors can edit tasks, managers can manage sharing, and members can hide or show lists for themselves using set_todo_list_visibility. Prefer archiving todos with update_todo instead of deleting them when history should be kept.");
}

fn call_tool(name, scope, args) {
	mcp_now = wall_ms();
	if m_eq(name, "get_account") {
		let out = j_object();
		j_add(out, "user", project_fields(viewer, "id name username"));
		j_add(out, "scopes", split(field(mcp_grant, "scope"), 32));
		j_add(out, "shared_receipts", boolean(mcp_can("receipts:read")));
		return out;
	}
	if starts(scope, "shopping_lists:") { return mcp_shopping(name, args); }
	if starts(scope, "inventory:") { return mcp_inventory(name, args); }
	if starts(scope, "todos:") { return mcp_todos(name, args); }
	if starts(scope, "clients:") { return mcp_catalog_tool("clients", name, args); }
	if starts(scope, "projects:") { return mcp_catalog_tool("projects", name, args); }
	if starts(scope, "time:") {
		if j_get(args, "project_id") && !can("projects:read") { return denied(); }
		if j_get(args, "client_id") && !(can("clients:read") && can("projects:read")) { return denied(); }
		let owner = mcp_owner(args);
		if problem { return 0; }
		if contains_word("get_running_timer start_timer stop_timer switch_timer restart_timer", name) { return mcp_timer(name, owner, args); }
		if m_eq(name, "split_time_entry") { return mcp_split_entry(owner, args); }
		if m_eq(name, "merge_time_entries") { return mcp_merge_entries(owner, args); }
		if m_eq(name, "bulk_update_time_entries") { return mcp_bulk_entries(owner, args); }
		if contains_word("list_time_quick_actions star_time_quick_action unstar_time_quick_action suggest_time_descriptions", name) {
			return mcp_quick_action(name, owner, args);
		}
		if contains_word("list_time_entries get_time_report get_daily_time_report compare_time_periods find_time_gaps find_time_overlaps", name) {
			return mcp_zoned_report(name, owner, args);
		}
		return mcp_entries(name, owner, args);
	}
	return mcp_receipts(name, args);
}

fn tool_content(data, error) {
	let challenge = 0;
	if error && mcp_required { challenge = bearer_challenge(mcp_required); }
	let encoded = 0;
	if !error { encoded = bounded_json(data); }
	return mcp_tool_result(data, encoded, error, challenge);
}

fn rpc_image_reply(fd, id, image) {
	let start = m_buffer();
	m_text(start, "{\"jsonrpc\":\"2.0\",\"id\":");
	j_write(start, id);
	m_text(start, ",\"result\":{\"content\":[{\"type\":\"image\",\"mimeType\":");
	j_write(start, j_get(image, "mimeType"));
	m_text(start, ",\"data\":\"");
	let end = "\"}]}}";
	let data = field(image, "data");
	let bytes = m_len(data);
	let size = load64(start + 8);
	return reply_headers(fd, 200, "application/json", size + bytes + m_len(end), "") && m_send(fd, m_data(start), size) &&
		m_send(fd, data, bytes) && m_send(fd, end, m_len(end));
}

fn mcp_request(fd) {
	if starts(web_path, "/mcp/uploads/") {
		let upload = accept_image();
		if !db_end() { return error_reply(fd, status, problem); }
		return json_reply(fd, 200, upload, "");
	}
	if web_origin && !m_eq(web_origin, local_origin()) { db_end(); return error_reply(fd, 403, "Invalid origin."); }
	if !authenticate_mcp() {
		if !db_end() { return error_reply(fd, status, problem); }
		return mcp_challenge(fd, 0);
	}
	if !m_eq(web_method, "POST") { db_end(); return reply(fd, 405, "text/plain", "", "Allow: POST\r\n"); }
	let body = request_json();
	if !body { db_end(); return error_reply(fd, status, problem); }
	let id = j_get(body, "id");
	let method = mcp_method(body);
	let params = j_get(body, "params");
	if method == -32600 {
		db_end();
		return json_reply(fd, 400, mcp_rpc(0, 0, -32600, "Invalid Request"), "");
	}
	if !method {
		if !db_end() { return error_reply(fd, status, problem); }
		return reply(fd, 202, "text/plain", "", "");
	}
	let result = 0;
	let changed = 0;
	if method == 1 { result = rpc_init(params); }
	else if method == 2 { result = j_object(); }
	else if method == 3 { result = mcp_list_tools(mcp_definitions); }
	else if method == 4 {
		let name = j_string(params, "name");
		let entry = mcp_registration(mcp_definitions, name);
		let tool = mcp_tool(entry);
		if !tool { db_end(); return json_reply(fd, 200, mcp_rpc(id, 0, -32602, "Unknown tool"), ""); }
		let input = j_get(params, "arguments");
		let required = mcp_missing_scope(entry, input);
		if required { db_end(); return mcp_challenge(fd, required); }
		let error = m_take(8);
		let args = mcp_validate(j_get(tool, "inputSchema"), input, native_callback(pupler_tool_field), 0, error);
		if !args { field_error(load64(error)); }
		if !problem {
			let data = call_tool(name, scalar_text(first(mcp_tool_scopes(tool))), args);
			if !problem && !data { fail(500, "Incomplete tool result."); }
			if !problem && j_kind(data) == 7 {
				if !db_end() { return error_reply(fd, status, problem); }
				return rpc_image_reply(fd, id, j_value(data));
			}
			if !problem { result = tool_content(data, 0); }
		}
		changed = !truth(j_get(tool, "annotations"), "readOnlyHint");
	} else {
		db_end();
		return json_reply(fd, 200, mcp_rpc(id, 0, -32601, "Method not found"), "");
	}
	let encoded = 0;
	if !problem { encoded = bounded_json(mcp_rpc(id, result, 0, 0)); }
	if !db_end() { return json_reply(fd, 200, mcp_rpc(id, tool_content(0, problem), 0, 0), ""); }
	if changed { web_publish(); }
	return reply(fd, 200, "application/json", encoded, "");
}
