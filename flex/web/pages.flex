import "reports.flex";

fn update_card(board) {
	let card = box(board, "card");
	attr(card, "data-updates", service_version());
	let head = box(card, "card-heading");
	title(head, "Software updates");
	node(head, "span", "pill", service_version());
	attr(note(card, "Check for a newer version of Pupler."), "role", "status");
	let progress = node(card, "progress", 0, 0);
	attr(progress, "max", "100");
	attr(progress, "aria-label", "Update progress");
	attr(progress, "hidden", "");
	let actions = box(card, "actions");
	attr(node(actions, "button", "quiet", "Check for updates"), "data-check-update", "");
	let install = node(actions, "button", "primary", "Update now");
	attr(install, "data-install-update", "");
	attr(install, "hidden", "");
	return card;
}

fn settings_page(parent) {
	let head = heading(parent, "Account settings");
	attr(action(head, "/api/auth/logout", "POST", "Sign out", "quiet"), "data-next", "/login");
	tabs(parent, "/settings|Account|/mcp/connections|Connected apps");
	if m_eq(web_path, "/mcp/connections") {
		let card = box(parent, "card");
		title(card, "MCP connections");
		note(card, "Connect an MCP client to this address. You can change its permissions or revoke access here.");
		node(card, "code", 0, mcp_resource());
		let grants = select_rows("oauth_grants", 0);
		let page = page_number(size_of(grants), 16);
		let i = (page - 1) * 16;
		while i < size_of(grants) && i < page * 16 {
			let row = record("oauth_grants", item_at(grants, i));
			let client = find_text("oauth_clients", "id", field(row, "client_id"));
			let line = box(card, "record connection");
			let info = box(line, "row-main");
			let heading = box(info, "inline connection-heading");
			node(heading, "strong", 0, field(client, "name"));
			moment(node(heading, "span", "muted", "Connected "), field(row, "created_at"), "instant");
			let used = field(row, "last_used_at");
			if m_len(used) { moment(node(heading, "span", "muted", "Last used "), used, "instant"); }
			else { node(heading, "span", "muted", "Never used"); }
			let enabled = account_scopes(viewer, field(row, "scope"));
			note(info, enabled);
			let revoked = field(row, "revoked_at");
			if m_len(revoked) {
				let revocation = box(line, "connection-revoked");
				label(revocation, "Revoked");
				moment(revocation, revoked, "instant");
			} else {
				let path = m_cat("/api/auth/connections/", field(row, "id"));
				let details = node(info, "details", 0, 0);
				node(details, "summary", 0, "Edit permissions");
				let permissions = form(details, path, "PATCH", "stack");
				attr(permissions, "data-permissions", "");
				scope_choices(permissions, account_scopes(viewer, oauth_scopes()), enabled);
				submit(permissions, "Save permissions", "primary");
				action(line, path, "DELETE", "Revoke", "danger");
			}
			i = i + 1;
		}
		if !i { empty_state(card, "No connected apps."); }
		pager(card, size_of(grants), page, 16);
		return card;
	}
	let board = box(parent, "board");
	let account = box(board, "card");
	title(account, field(viewer, "name"));
	note(account, m_cat("@", field(viewer, "username")));
	let pass = form(account, "/api/auth/password", "POST", "stack");
	let login = node(pass, "input", 0, 0);
	attr(login, "value", field(viewer, "username"));
	attr(login, "hidden", "");
	attr(login, "autocomplete", "username");
	attr(required(input(field_box(pass, "Current password"), "current_password", "password", 0, 0)), "autocomplete", "current-password");
	let new_pass = required(input(field_box(pass, "New password"), "new_password", "password", 0, 0));
	attr(new_pass, "autocomplete", "new-password");
	attr(new_pass, "minlength", "8");
	submit(pass, "Change password", "primary");
	let keys = box(board, "card");
	title(keys, "Personal API keys");
	let make = form(keys, "/api/auth/api-keys", "POST", "inline");
	attr(required(input(make, "name", "text", 0, "Key name")), "data-clear", "");
	submit(make, "Create key", "primary");
	let rows = select_rows("user_api_keys", 0);
	let page = named_page("keys_page", size_of(rows), 15);
	let i = (page - 1) * 15;
	while i < size_of(rows) && i < page * 15 {
		let row = record("user_api_keys", item_at(rows, i));
		let line = box(keys, "record");
		let info = box(line, "row-main");
		node(info, "strong", 0, field(row, "name"));
		node(info, "code", "muted", m_cat(field(row, "prefix"), "…"));
		if m_len(field(row, "last_used_at")) {
			let used = box(info, "muted");
			label(used, "Last used ");
			moment(used, field(row, "last_used_at"), "datetime");
		}
		action(line, m_cat("/api/auth/api-keys/", field(row, "id")), "DELETE", "Revoke", "danger");
		i = i + 1;
	}
	if !i { empty_state(keys, "No personal keys."); }
	named_pager(keys, "keys_page", size_of(rows), page, 15);
	passkey_card(board, user_id(), 1);
	if admin_session() && update_script { update_card(board); }
	return board;
}

fn render_page(main) {
	if m_eq(web_path, "/") { return overview(main); }
	if (m_eq(web_path, "/time") || starts(web_path, "/time/")) && !can("time:read") { return denied(); }
	if starts(web_path, "/spending") && !api_visible("GET", "/api/spending") { return denied(); }
	if starts(web_path, "/inventory") && !can("inventory:read") { return denied(); }
	if m_eq(web_path, "/products/stats") && !api_visible("GET", "/api/product-stats") { return denied(); }
	if m_eq(web_path, "/shoppinglist") && !can("shopping_lists:read") { return denied(); }
	if m_eq(web_path, "/todos") && !can("todos:read") { return denied(); }
	if m_eq(web_path, "/time") { return timer_page(main); }
	if contains_word("/time/overview /time/weekly /time/monthly", web_path) { return time_page_report(main); }
	if contains_word("/spending /spending/overview /spending/monthly /spending/items", web_path) { return expenses_page(main); }
	if m_eq(web_path, "/inventory") { return inventory_page(main); }
	if m_eq(web_path, "/inventory/expirations") { return expirations_page(main); }
	if m_eq(web_path, "/products/stats") { return product_stats_page(main); }
	if m_eq(web_path, "/shoppinglist") { return lists_page(main, "shoppinglists"); }
	if m_eq(web_path, "/todos") && !m_len(web_get("todo_list_id")) && !m_len(web_get("status")) && !m_len(web_get("q")) { return lists_page(main, "todo_lists"); }
	if m_eq(web_path, "/settings") || m_eq(web_path, "/mcp/connections") { return settings_page(main); }
	let section = first(split(web_path + 1, 47));
	if !section { return missing(); }
	let part = next(section);
	let name = j_string(routes, j_value(section));
	if m_eq(web_path, "/integrations") { name = "external_integrations"; }
	if m_eq(j_value(section), "inventory") {
		name = "inventory_items";
		if part && m_eq(j_value(part), "containers") { name = "inventory_containers"; part = next(part); }
		else if part && m_eq(j_value(part), "items") { part = next(part); }
	}
	if !m_len(name) { return missing(); }
	return record_page(main, name, part);
}

fn invite_page(root) {
	let secret = web_path + 8;
	let info = invitation(secret, 0, "GET", 0);
	if !info { return 0; }
	let main = node(root, "main", "auth", 0);
	let card = box(main, "card sign-in");
	brand(card);
	node(card, "h1", 0, "Set up a passkey");
	note(card, m_cat("Sign in as ", field(j_get(info, "user"), "name")));
	note(card, "This link works once. Save a passkey on this device to sign in again.");
	attr(node(card, "button", "primary", "Create passkey"), "data-passkey", m_cat("/api/auth/invites/", secret));
	return main;
}

fn page_html() {
	begin_page();
	let root = ui_node("div", "pupler", 0);
	attr(root, "data-revision", m_int(web_revision));
	attr(root, "data-user", m_int(user_id()));
	if viewer {
		attr(root, "data-account", device_key());
		attr(root, "data-access", access_revision());
	}
	if starts(web_path, "/invite/") { invite_page(root); }
	else if !viewer { auth_page(root); }
	else {
		ui_class(root, "shell");
		sidebar(root);
		let mobile = box(root, "mobile-bar");
		let menu = attr(node(mobile, "button", "more", 0), "data-menu", "");
		attr(menu, "aria-label", "Toggle navigation");
		attr(menu, "aria-expanded", "false");
		icon(menu, "menu");
		brand(mobile);
		device_link(mobile);
		let main = node(root, "main", "workspace", 0);
		render_page(main);
	}
	if problem { return 0; }
	let out = m_buffer();
	m_text(out, "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>Pupler</title><link rel=\"icon\" href=\"/favicon.png\"><link rel=\"stylesheet\" href=\"");
	m_text(out, mono_resource_url("/style.css", stylesheet));
	m_text(out, "\"><script defer src=\"");
	m_text(out, mono_resource_url("/map.js", map_js));
	m_text(out, "\"></script><script defer src=\"");
	m_text(out, mono_resource_url("/client.js", client_js));
	// The previous offline worker can still own the first page after an update.
	m_text(out, "\"></script><script type=\"module\" src=\"");
	m_text(out, mono_resource_url("/device.js", device_js));
	m_text(out, "\"></script></head><body>");
	ui_html(out, root);
	m_text(out, "<div id=\"message\" role=\"status\" hidden></div><dialog id=\"secret\"><h2>Copy your new API key</h2><p>It will only be shown once.</p><code></code><button class=\"primary\">Done</button></dialog></body></html>");
	return m_data(out);
}

fn page_request(fd) {
	if !viewer && !m_eq(web_path, "/login") && !starts(web_path, "/invite/") { return reply(fd, 302, "text/plain", "", "Location: /login\r\n"); }
	if viewer && m_eq(web_path, "/login") {
		let location = m_cat("Location: ", m_cat(login_destination(), "\r\n"));
		return reply(fd, 302, "text/plain", "", m_cat(cookie_header, location));
	}
	let html = page_html();
	if problem { return reply(fd, status, "text/plain; charset=utf-8", problem, ""); }
	return reply(fd, 200, "text/html; charset=utf-8", html, cookie_header);
}

fn form_value(name, col, value) {
	let type = type_for(name, col);
	if m_eq(name, "import_schedules") {
		if contains_word("user_ids project_ids client_ids", col) { return split(value, 44); }
		if m_eq(col, "dry_run") { type = "bool"; }
		if m_eq(col, "lookback_days") || m_eq(col, "target_client_id") { type = "int?"; }
	}
	if m_eq(col, "role") && m_eq(name, "todo_lists") { type = "int"; }
	if m_eq(col, "source_id") { type = "int"; }
	if !m_len(value) && (optional(type) || m_eq(col, "project_id") || m_eq(col, "description")) { return nothing(); }
	if starts(type, "int") {
		let n = m_number(value);
		if n < 0 { return field_error(col); }
		return j_number(n);
	}
	if starts(type, "decimal") {
		let n = j_parse(value);
		if j_kind(n) != 1 && j_kind(n) != 6 { return field_error(col); }
		return n;
	}
	if starts(type, "bool") {
		if !m_eq(value, "true") && !m_eq(value, "false") { return field_error(col); }
		return boolean(m_eq(value, "true"));
	}
	return j_text(value);
}

fn form_action() {
	if !web_form_type(web_type) { return fail(415, "Expected form data."); }
	if web_length > 65536 || !web_form(web_body, web_length) { return fail(400, "Invalid form."); }
	if !secure_equal(web_get("token"), csrf) { return fail(403, "Session changed. Reload this page."); }
	let path = web_get("action");
	let method = web_get("_method");
	if !starts(path, "/api/") || !contains_word("POST PATCH PUT DELETE", method) { return missing(); }
	let section = first(split(path + 5, 47));
	if !section { return missing(); }
	let name = j_string(routes, j_value(section));
	if m_eq(j_value(section), "time-quick-actions") { name = "time_entries"; }
	let body = j_object();
	let users = m_eq(name, "users");
	if users { form_access(body); }
	let i = 0;
	while i < web_field_count {
		let col = web_field_name(i);
		let value = web_field_value(i);
		if users && m_eq(col, "shared_lists") {
			let shares = j_parse(value);
			if j_kind(shares) != 3 { return field_error(col); }
			j_add(body, col, shares);
		}
		else if !(users && (m_eq(col, "access_mode") || starts(col, "permission_"))) && !contains_word("action token id _method _lookup", col) && !(m_eq(col, "api_key") && !m_len(value)) && !(m_eq(col, "password") && !m_len(value) && m_eq(name, "users")) {
			let v = form_value(name, col, value);
			if !v { return 0; }
			j_add(body, col, v);
		}
		i = i + 1;
	}
	web_field_clear();
	if problem { return 0; }
	return api(method, path, body);
}

fn scope_label(scope) {
	if m_eq(scope, "receipts:read") { return "View receipts, lines and images"; }
	if m_eq(scope, "receipts:write") { return "Create, edit and delete receipts, lines and images"; }
	if m_eq(scope, "products:read") {
		if !can("receipts:read") { return "Search products"; }
		return "Search products and receipt groups";
	}
	if m_eq(scope, "products:write") { return "Create products"; }
	if m_eq(scope, "inventory:read") { return "View inventory items and containers"; }
	if m_eq(scope, "inventory:write") { return "Manage inventory items and containers"; }
	if m_eq(scope, "shopping_lists:read") { return "View your shopping lists and items"; }
	if m_eq(scope, "shopping_lists:write") { return "Manage shopping lists, items and sharing"; }
	if m_eq(scope, "todos:read") { return "View your todo lists and todos"; }
	if m_eq(scope, "todos:write") { return "Manage todo lists, todos and sharing"; }
	if m_eq(scope, "time:read") { return "View your timers, time entries, shortcuts and reports"; }
	if m_eq(scope, "time:write") { return "Manage your timers, time entries and shortcuts"; }
	if m_eq(scope, "projects:read") { return "View shared projects"; }
	if m_eq(scope, "projects:write") { return "Create, change, merge and delete shared projects"; }
	if m_eq(scope, "clients:read") { return "View shared clients"; }
	if m_eq(scope, "clients:write") { return "Create, change, merge and delete shared clients"; }
	if m_eq(scope, "time:read_all") { return "View everyone's time and reports, including unassigned time"; }
	if m_eq(scope, "time:write_all") { return "Change and delete everyone's time, including unassigned time"; }
	return scope;
}

fn scope_choices(parent, options, enabled) {
	let part = first(split(options, 32));
	while part {
		let scope = j_value(part);
		let line = node(parent, "label", "permission", 0);
		let check = input(line, "scope", "checkbox", scope, 0);
		if contains_word(enabled, scope) { attr(check, "checked", ""); }
		label(line, scope_label(scope));
		part = next(part);
	}
	return parent;
}

// Consent is a conventional browser POST with its own single-use CSRF value.
// Keep it off /action so the browser follows the client's registered callback.
fn consent_page(details) {
	begin_page();
	let card = node(0, "div", "card sign-in consent", 0);
	brand(card);
	node(card, "h1", 0, m_cat("Connect ", field(details, "client_name")));
	note(card, m_cat("Choose what this app can do as ", field(viewer, "name")));
	hidden(card, "request", field(details, "request"));
	hidden(card, "csrf", field(details, "csrf"));
	let scope = field(details, "scope");
	scope_choices(box(card, "stack"), scope, effective_scopes(scope, 0));
	note(card, "After your decision you’ll return to");
	node(card, "code", 0, field(details, "redirect_uri"));
	let actions = box(card, "actions");
	attr(attr(submit(actions, "Cancel", "quiet"), "name", "decision"), "value", "deny");
	attr(attr(submit(actions, "Allow access", "primary"), "name", "decision"), "value", "allow");
	let out = m_buffer();
	m_text(out, "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>Connect to Pupler</title><link rel=\"icon\" href=\"/favicon.png\"><link rel=\"stylesheet\" href=\"");
	m_text(out, mono_resource_url("/style.css", stylesheet));
	m_text(out, "\"></head><body><main class=\"auth\"><form method=\"post\" action=\"/oauth/authorize\">");
	ui_html(out, card);
	m_text(out, "</form></main></body></html>");
	return m_data(out);
}
