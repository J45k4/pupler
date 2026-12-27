import "monolith/permissions.flex";

global api_routes = 0;

fn api_route(methods, path, guard, handler) {
	m_assert(web_protect(api_routes, methods, path, guard, "", handler), m_cat("Invalid API route ", path));
	return 1;
}

// The same registration protects JSON requests and the destination of a
// browser form. OAuth/MCP has a separate credential and scope dispatcher.
fn init_api_routes() {
	api_routes = web_permissions("");
	let public = native_callback(api_public);
	api_route("POST", "/api/auth/setup", "public", public);
	api_route("POST", "/api/auth/login", "public", public);
	api_route("POST", "/api/auth/logout", "public", public);
	api_route("POST", "/api/auth/passkey/options", "public", public);
	api_route("POST", "/api/auth/passkey/verify", "public", public);
	api_route("GET", "/api/auth/invites/:key", "public", public);
	api_route("POST", "/api/auth/invites/:key/options", "public", public);
	api_route("POST", "/api/auth/invites/:key/verify", "public", public);

	let account = native_callback(api_account);
	api_route("GET HEAD", "/api/auth/session", "login", account);
	api_route("POST", "/api/auth/password", "browser", account);
	api_route("GET POST", "/api/auth/api-keys", "browser", account);
	api_route("DELETE", "/api/auth/api-keys/:id", "browser", account);
	api_route("GET", "/api/auth/connections", "browser", account);
	api_route("DELETE PUT PATCH", "/api/auth/connections/:key", "browser", account);
	api_route("GET POST", "/api/auth/passkeys", "browser", account);
	api_route("POST", "/api/auth/passkeys/options", "browser", account);
	api_route("DELETE", "/api/auth/passkeys/:id", "browser", account);

	let operation = native_callback(api_operation);
	api_route("GET HEAD", "/version", "login", operation);
	api_route("GET HEAD POST", "/api/update", "admin-browser", operation);
	api_route("GET", "/api/jobs/events", "admin-browser", native_callback(api_job_stream));
	api_route("GET HEAD", "/api/offline/snapshot", "browser", operation);
	api_route("GET POST", "/api/offline/sync", "login", operation);
	api_route("GET HEAD", "/api/spending", "login", operation);
	api_route("GET HEAD", "/api/product-stats", "login", operation);
	api_route("GET HEAD", "/api/time-report", "login", operation);
	api_route("GET HEAD PUT DELETE", "/api/time-quick-actions", "login", operation);
	api_route("POST", "/api/time-entries/start", "login", operation);
	api_route("POST", "/api/external-integrations/clockify", "admin-browser", operation);

	let resource_handler = native_callback(api_resource);
	let route = first(routes);
	while route {
		let name = j_value(route);
		let guard = resource_info(name, "guard");
		let path = m_cat("/api/", key(route));
		let item = m_cat(path, "/:id");
		api_route("GET HEAD", path, guard, resource_handler);
		api_route("GET HEAD", item, guard, resource_handler);
		if !m_eq(name, "jobs") {
			if !m_eq(name, "external_integrations") { api_route("POST", path, guard, resource_handler); }
			api_route("PATCH PUT DELETE", item, guard, resource_handler);
		}
		if has_picture(name) { api_route("GET HEAD POST DELETE", m_cat(item, "/picture"), guard, resource_handler); }
		if has_gallery(name) {
			api_route("GET HEAD POST", m_cat(item, "/pictures"), guard, resource_handler);
			api_route("GET HEAD DELETE", m_cat(item, "/pictures/:id"), guard, resource_handler);
		}
		if is_list(name) {
			api_route("GET POST", m_cat(item, "/members"), guard, resource_handler);
			api_route("PATCH DELETE", m_cat(item, "/members/:id"), guard, resource_handler);
		}
		route = next(route);
	}
	api_route("POST", "/api/users/:id/invite", "admin-browser", resource_handler);
	api_route("GET", "/api/users/:id/passkeys", "admin-browser", resource_handler);
	api_route("DELETE", "/api/users/:id/passkeys/:id", "admin-browser", resource_handler);
	api_route("GET HEAD", "/api/external-integrations/:id/clockify-options", "admin-browser", resource_handler);
	api_route("POST", "/api/import-schedules/:id/run", "admin-browser", resource_handler);
	api_route("POST", "/api/time-entries/:id/stop", "login", resource_handler);
	api_route("POST", "/api/projects/:id/merge", "login", resource_handler);
	return 1;
}

fn api_subject() {
	if !viewer { return 0; }
	return web_subject(api_routes, user_id(), session, api_key, admin(), "");
}

fn api_visible(method, path) {
	return web_route_status(api_routes, method, path, api_subject()) == 200;
}

fn api(method, path, body) {
	let result = web_dispatch_route(api_routes, method, path, api_subject(), body);
	if result >= 0 { return result; }
	if result == -401 || (!viewer && ((starts(path, "/api/") && !starts(path, "/api/auth/invites/")) || m_eq(path, "/version"))) {
		return fail(401, "Authentication required.");
	}
	if result == -405 || m_eq(method, "OPTIONS") { return method_error(); }
	if result == -403 {
		// Detail reads and deletions already conceal private records.
		if contains_word("GET HEAD DELETE", method) && starts(path, "/api/") {
			let id = next(first(split(path + 5, 47)));
			if id && !next(id) && m_number(j_value(id)) > 0 { return missing(); }
		}
		return denied();
	}
	return fail(404, "Route not found");
}
