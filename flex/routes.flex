import "monolith/permissions.flex";

global api_routes = 0;

fn scoped_route(methods, path, guard, scopes, handler) {
	m_assert(web_protect(api_routes, methods, path, guard, scopes, handler), m_cat("Invalid API route ", path));
	return 1;
}

fn api_route(methods, path, guard, handler) {
	return scoped_route(methods, path, guard, "", handler);
}

// The same registration protects JSON requests and the destination of a
// browser form. OAuth/MCP has a separate credential and scope dispatcher.
fn init_api_routes() {
	api_routes = web_permissions(access_scopes());
	access_index = web_scope_index(api_routes);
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
	scoped_route("GET HEAD", "/api/spending", "login", "spending:read receipts:read", operation);
	scoped_route("GET HEAD", "/api/product-stats", "login", "products:read receipts:read spending:read inventory:read", operation);
	scoped_route("GET HEAD", "/api/time-report", "login", "time:read", operation);
	scoped_route("GET HEAD", "/api/time-quick-actions", "login", "time:read", operation);
	scoped_route("PUT DELETE", "/api/time-quick-actions", "login", "time:write", operation);
	scoped_route("POST", "/api/time-entries/start", "login", "time:write", operation);
	api_route("POST", "/api/external-integrations/clockify", "admin-browser", operation);

	let resource_handler = native_callback(api_resource);
	let route = first(routes);
	while route {
		let name = j_value(route);
		let guard = resource_info(name, "guard");
		let path = m_cat("/api/", key(route));
		let item = m_cat(path, "/:id");
		let read = resource_info(name, "read");
		let write = resource_info(name, "write");
		scoped_route("GET HEAD", path, guard, read, resource_handler);
		scoped_route("GET HEAD", item, guard, read, resource_handler);
		if !m_eq(name, "jobs") {
			if !m_eq(name, "external_integrations") { scoped_route("POST", path, guard, write, resource_handler); }
			scoped_route("PATCH PUT DELETE", item, guard, write, resource_handler);
		}
		if has_picture(name) {
			scoped_route("GET HEAD", m_cat(item, "/picture"), guard, read, resource_handler);
			scoped_route("POST DELETE", m_cat(item, "/picture"), guard, write, resource_handler);
		}
		if has_gallery(name) {
			scoped_route("GET HEAD", m_cat(item, "/pictures"), guard, read, resource_handler);
			scoped_route("POST", m_cat(item, "/pictures"), guard, write, resource_handler);
			scoped_route("GET HEAD", m_cat(item, "/pictures/:id"), guard, read, resource_handler);
			scoped_route("DELETE", m_cat(item, "/pictures/:id"), guard, write, resource_handler);
		}
		if is_list(name) {
			scoped_route("GET POST", m_cat(item, "/members"), guard, write, resource_handler);
			scoped_route("PATCH DELETE", m_cat(item, "/members/:id"), guard, write, resource_handler);
		}
		route = next(route);
	}
	api_route("POST", "/api/users/:id/invite", "admin-browser", resource_handler);
	api_route("GET", "/api/users/:id/passkeys", "admin-browser", resource_handler);
	api_route("DELETE", "/api/users/:id/passkeys/:id", "admin-browser", resource_handler);
	api_route("GET HEAD", "/api/external-integrations/:id/clockify-options", "admin-browser", resource_handler);
	api_route("POST", "/api/import-schedules/:id/run", "admin-browser", resource_handler);
	scoped_route("POST", "/api/time-entries/:id/stop", "login", "time:write", resource_handler);
	scoped_route("POST", "/api/projects/:id/merge", "login", "projects:write", resource_handler);
	return 1;
}

fn api_subject() {
	if !viewer { return 0; }
	return web_bind_subject(m_take(40), api_routes, user_id(), session, api_key, admin(), actor_access);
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
