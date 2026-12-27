import "config.flex";
global lookups = 0;

fn clockify_request(integration, page, from, to) {
	let config = integration_config(integration);
	let workspace = j_string(config, "workspace_id");
	let key = open_credentials(integration);
	if !key { return 0; }
	let url = field(config, "api_base_url");
	let method = "GET";
	let suffix = m_cat("/users?page=", m_cat(m_int(page), "&page-size=200"));
	let body = 0;
	if from {
		method = "POST";
		url = field(config, "reports_base_url");
		suffix = "/reports/detailed";
		let data = j_object();
		j_add(data, "dateRangeStart", j_text(from));
		j_add(data, "dateRangeEnd", j_text(to));
		let filter = j_add(data, "detailedFilter", j_object());
		j_add(filter, "page", j_number(page));
		j_add(filter, "pageSize", j_number(1000));
		body = j_encode(data);
	}
	url = provider_url(url);
	if !url || !m_len(workspace) || m_eq(workspace, ".") || m_eq(workspace, "..") { return fail(400, "Invalid Clockify endpoint."); }
	url = m_cat(url, m_cat("/workspaces/", m_cat(enc_url_component(workspace), suffix)));
	let headers = m_cat("Accept: application/json\r\nContent-Type: application/json\r\nX-Api-Key: ", key);
	let options = http_client_options();
	if !options { return fail(500, "Could not initialize the HTTP client."); }
	store64(options, 15000);
	store64(options + 8, 4194304);
	// The API key must never be forwarded by an automatic redirect.
	store64(options + 16, 0);
	let request = http_client_start(method, url, headers, body, m_len(body), options);
	http_client_options_free(options);
	if !request { return fail(502, "Cannot start the Clockify request."); }
	return request;
}

fn provider_response(request, rc) {
	let code = http_client_status(request);
	if rc < 0 { return fail(502, "Could not reach Clockify."); }
	if code < 200 || code >= 300 { return fail(502, m_cat("Clockify returned HTTP ", m_int(code))); }
	let data = http_client_data(request);
	if !data || m_len(data) != http_client_size(request) || !m_utf8(data) { return fail(502, "Invalid Clockify response."); }
	let parsed = j_parse(data);
	if j_kind(parsed) != 3 && j_kind(parsed) != 4 { return fail(502, "Invalid Clockify JSON."); }
	return parsed;
}

fn provider_text(row, names) {
	let part = first(split(names, 32));
	while part {
		let value = trim(j_string(row, j_value(part)));
		if m_len(value) { return value; }
		part = next(part);
	}
	return 0;
}

fn remote_field(row, fields, nested, nested_fields) {
	let text = provider_text(row, fields);
	if !text { text = provider_text(j_get(row, nested), nested_fields); }
	return text;
}

fn user_option(users, id, name, email) {
	if !m_len(id) { return 0; }
	if !m_len(name) { name = email; }
	if !m_len(name) { name = m_cat("Clockify user ", id); }
	let user = group_by(users, id);
	put(user, "id", j_text(id));
	put(user, "name", j_text(name));
	put(user, "email", maybe_text(email));
	return user;
}

fn available_options(id, remote) {
	let out = j_object();
	let users = buckets(j_add(out, "users", j_array()), 512);
	let clients = buckets(j_add(out, "clients", j_array()), 256);
	let projects = j_add(out, "projects", j_array());
	let links = scan("clockify_project_links");
	let i = 0;
	while i < count(links) {
		let link = at(links, i);
		if word(link, 1) == id {
			let project = j_add(projects, 0, j_object());
			j_add(project, "id", j_text(word(link, 4)));
			j_add(project, "name", j_text(word(link, 6)));
			j_add(project, "client_id", maybe_text(word(link, 5)));
			j_add(project, "client_name", maybe_text(word(link, 7)));
			if word(link, 5) {
				let client = group_by(clients, word(link, 5));
				put(client, "id", j_text(word(link, 5)));
				let label = word(link, 7);
				if !label { label = "No client"; }
				put(client, "name", j_text(label));
			}
		}
		i = i + 1;
	}
	links = scan("clockify_time_entry_links");
	i = 0;
	while i < count(links) {
		let link = at(links, i);
		if word(link, 1) == id && word(link, 6) {
			let entry = raw_by_id("time_entries", word(link, 2));
			let user = raw_by_id("users", word(entry, 1));
			user_option(users, word(link, 6), word(user, 1), word(user, 3));
		}
		i = i + 1;
	}
	let item = first(remote);
	while item {
		user_option(users, field(item, "id"), field(item, "name"), field(item, "email"));
		item = next(item);
	}
	sort_groups(j_get(out, "users"), "", "name");
	sort_groups(j_get(out, "clients"), "", "name");
	sort_groups(projects, "", "name");
	return out;
}

// A pending lookup owns a private arena and its HTTP request. Never retain
// database rows or a request arena across polls. Recheck the session and
// integration on each page, including immediately before returning a result.

fn clockify_options(id) {
	if !admin_session() { return denied(); }
	let integration = get("external_integrations", id);
	if !integration { return missing(); }
	if j_integer(integration, "status") != 1 { return fail(400, "Integration is disabled."); }
	if lookups >= 4 { return fail(503, "Workspace lookups are busy. Try again shortly."); }
	let request = clockify_request(integration, 1, 0, 0);
	if !request { return 0; }
	let outer = m_state();
	m_fresh();
	let state = m_take(16);
	let data = j_object();
	j_add(data, "session", j_number(ident(session)));
	j_add(data, "integration", j_number(id));
	j_add(data, "version", j_text(digest(field(integration, "updated_at"))));
	j_add(data, "head", boolean(m_eq(web_method, "HEAD")));
	j_add(data, "page", j_number(1));
	j_add(data, "users", j_array());
	j_add(data, "request", j_new(7, request));
	j_add(data, "bytes", j_number(0));
	store64(state + 8, data);
	store64(state, m_state());
	m_restore(outer);
	if !web_defer(state) {
		http_client_free(request);
		m_free_state(load64(state));
		return fail(503, "Cannot defer the request.");
	}
	lookups = lookups + 1;
	return 1;
}

fn close_lookup(slot) {
	let state = http_connection_context(slot);
	http_client_free(j_value(j_get(load64(state + 8), "request")));
	m_free_state(load64(state));
	web_close(slot);
	lookups = lookups - 1;
	return 0;
}

fn append_users(state, body) {
	let data = load64(state + 8);
	let outer = m_state();
	m_restore(load64(state));
	let users = j_get(data, "users");
	let item = first(body);
	let n = 0;
	while item {
		let row = j_add(users, 0, j_object());
		j_add(row, "id", j_text(trim(j_string(item, "id"))));
		j_add(row, "name", j_text(trim(j_string(item, "name"))));
		j_add(row, "email", j_text(trim(j_string(item, "email"))));
		n = n + 1;
		item = next(item);
	}
	let bytes = j_integer(data, "bytes") + http_client_size(j_value(j_get(data, "request")));
	put(data, "bytes", j_number(bytes));
	put(data, "page", j_number(j_integer(data, "page") + 1));
	store64(state, m_state());
	m_restore(outer);
	return n;
}

fn lookup_page(state, rc) {
	let data = load64(state + 8);
	let login = get("user_sessions", j_integer(data, "session"));
	if !oauth_valid(login) || !truth(get("users", j_integer(login, "user_id")), "is_admin") { return denied(); }
	let id = j_integer(data, "integration");
	let integration = get("external_integrations", id);
	if !integration || j_integer(integration, "status") != 1 || !m_eq(field(data, "version"), digest(field(integration, "updated_at"))) {
		return fail(409, "Clockify settings changed during lookup.");
	}
	let request = j_get(data, "request");
	let body = provider_response(j_value(request), rc);
	if j_kind(body) != 3 { return fail(502, "Invalid workspace users response."); }
	if j_integer(data, "bytes") + http_client_size(j_value(request)) > 8388608 { return fail(502, "Workspace user response too large."); }
	if append_users(state, body) < 200 { return bounded_json(available_options(id, j_get(data, "users"))); }
	let page = j_integer(data, "page");
	if page >= 1000 { return fail(502, "Too many workspace user pages."); }
	http_client_free(j_value(request));
	store64(request + 8, clockify_request(integration, page, 0, 0));
	return 0;
}

fn lookup_tick() {
	if !lookups { return 0; }
	let i = 0;
	while i < web_capacity() {
		let slot = web_pending(i);
		if slot {
			let state = http_connection_context(slot);
			let data = load64(state + 8);
			let rc = http_client_step(j_value(j_get(data, "request")));
			if m_now() - http_connection_since(slot) > 60000 { rc = -1; }
			if rc {
				let encoded = 0;
				if db_start(0) { encoded = lookup_page(state, rc); }
				db_end();
				if encoded || problem {
					web_method = "GET";
					if truth(data, "head") { web_method = "HEAD"; }
					if problem { error_reply(http_connection_fd(slot), status, problem); }
					else { reply(http_connection_fd(slot), 200, "application/json; charset=utf-8", encoded, ""); }
					close_lookup(slot);
					web_method = "";
				}
			}
		}
		i = i + 1;
	}
	return lookups > 0;
}
