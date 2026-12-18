import "receipts.flex";

fn authenticate_mcp() {
	viewer = 0;
	session = 0;
	api_key = 0;
	mcp_grant = 0;
	if !authorization || !starts(authorization, "Bearer pmcp_") || !url_token(authorization + 12) { return 0; }
	let access = find_text("oauth_tokens", "hash", digest(authorization + 7));
	if !oauth_valid(access) || !m_eq(field(access, "kind"), "access") { return 0; }
	mcp_grant = access_grant(field(access, "grant_id"));
	if !mcp_grant { return 0; }
	viewer = get("users", j_integer(mcp_grant, "user_id"));
	if !viewer { return 0; }
	if writing {
		let raw = by_value("oauth_grants", "id", field(mcp_grant, "id"), 1);
		put(mcp_grant, "last_used_at", j_text(now_iso()));
		if !save("oauth_grants", raw, mcp_grant) { return 0; }
	}
	return 1;
}

fn mcp_challenge(fd, scope) {
	let value = j_object();
	let out = m_buffer();
	let code = 401;
	m_text(out, "WWW-Authenticate: Bearer ");
	if scope {
		code = 403;
		m_text(out, "error=\"insufficient_scope\", ");
		j_add(value, "error", j_text("insufficient_scope"));
		j_add(value, "scope", j_text(scope));
	} else {
		j_add(value, "error", j_text("unauthorized"));
		scope = oauth_scopes();
	}
	m_text(out, "resource_metadata=\"");
	m_text(out, local_origin());
	m_text(out, "/.well-known/oauth-protected-resource/mcp\", scope=\"");
	m_text(out, scope);
	m_text(out, "\"\r\n");
	return json_reply(fd, code, value, m_data(out));
}

fn rpc_message(id, result, code, message) {
	let out = j_object();
	j_add(out, "jsonrpc", j_text("2.0"));
	if id { j_add(out, "id", j_new(j_kind(id), j_value(id))); }
	else { j_add(out, "id", nothing()); }
	if code {
		let error = j_add(out, "error", j_object());
		j_add(error, "code", j_number(code));
		j_add(error, "message", j_text(message));
	} else { j_add(out, "result", result); }
	return out;
}

fn rpc_init(params) {
	let out = j_object();
	let protocol = field(params, "protocolVersion");
	if !contains_word("2024-11-05 2025-03-26 2025-06-18 2025-11-25", protocol) { protocol = "2025-11-25"; }
	j_add(out, "protocolVersion", j_text(protocol));
	j_add(out, "capabilities", j_parse("{\"tools\":{}}"));
	j_add(out, "serverInfo", j_parse("{\"name\":\"pupler\",\"version\":\"1.0.0\"}"));
	j_add(out, "instructions", j_text("Manage Pupler receipts, inventory and shopping lists. Search products first and ask about ambiguous matches or unreadable amounts. Upload original bytes using prepare_receipt_image_upload, then create_receipt with all lines and image_id. Reuse the idempotency key on retry. Only members see shopping lists. Editors can change items and sharing. Hiding a list affects only you. Inventory is shared. Consume items when used up."));
	return out;
}

fn call_tool(name, scope, args) {
	if m_eq(name, "get_account") {
		let out = j_object();
		j_add(out, "user", project_fields(viewer, "id name username"));
		j_add(out, "scopes", split(field(mcp_grant, "scope"), 32));
		j_add(out, "shared_receipts", boolean(1));
		return out;
	}
	if starts(scope, "shopping_lists:") { return mcp_shopping(name, args); }
	if starts(scope, "inventory:") { return mcp_inventory(name, args); }
	return mcp_receipts(name, args);
}

fn tool_content(data, error) {
	let result = j_object();
	let array = j_add(result, "content", j_array());
	let text = j_add(array, 0, j_object());
	j_add(text, "type", j_text("text"));
	if error {
		j_add(text, "text", j_text(error));
		j_add(result, "isError", boolean(1));
	} else {
		let encoded = bounded_json(data);
		if !encoded { return 0; }
		j_add(text, "text", j_text(encoded));
		j_add(result, "structuredContent", data);
	}
	return result;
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
	let method = j_string(body, "method");
	let params = j_get(body, "params");
	if !m_eq(j_string(body, "jsonrpc"), "2.0") || !m_len(method) || (id && j_kind(id) != 1 && j_kind(id) != 2) ||
		(j_kind(id) == 2 && m_len(j_value(id)) > 1024) || (params && j_kind(params) != 4) {
		db_end();
		return json_reply(fd, 400, rpc_message(0, 0, -32600, "Invalid Request"), "");
	}
	if !id {
		if !db_end() { return error_reply(fd, status, problem); }
		return reply(fd, 202, "text/plain", "", "");
	}
	let result = 0;
	let changed = 0;
	if m_eq(method, "initialize") { result = rpc_init(params); }
	else if m_eq(method, "ping") { result = j_object(); }
	else if m_eq(method, "tools/list") {
		result = j_object();
		j_add(result, "tools", mcp_catalog);
	} else if m_eq(method, "tools/call") {
		let name = j_string(params, "name");
		let tool = j_value(j_get(mcp_definitions, name));
		if !tool { db_end(); return json_reply(fd, 200, rpc_message(id, 0, -32602, "Unknown tool"), ""); }
		let scope = mcp_scope(tool);
		if m_len(scope) && !contains_word(field(mcp_grant, "scope"), scope) { db_end(); return mcp_challenge(fd, scope); }
		let input = j_get(params, "arguments");
		if !input { input = j_object(); }
		let args = mcp_argument("arguments", j_get(tool, "inputSchema"), input);
		if !problem {
			let data = call_tool(name, scope, args);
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
		return json_reply(fd, 200, rpc_message(id, 0, -32601, "Method not found"), "");
	}
	let encoded = 0;
	if !problem { encoded = bounded_json(rpc_message(id, result, 0, 0)); }
	if !db_end() { return json_reply(fd, 200, rpc_message(id, tool_content(0, problem), 0, 0), ""); }
	if changed { web_publish(); }
	return reply(fd, 200, "application/json", encoded, "");
}
