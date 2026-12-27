import "web/pages.flex";
import "copy.flex";

fn app_init(path) {
	init_runtime();
	if !init_origin() || !init_limits() || !open_store(path) { m_print(2, m_cat(problem, "\n")); return 1; }
	default_zone = h_getenv("TZ");
	init_auth();
	init_credentials();
	if !init_jobs() { return 1; }
	init_assets();
	init_passkeys();
	init_resources();
	init_api_routes();
	init_mcp();
	if !init_offline() { m_print(2, m_cat(problem, "\n")); return 1; }
	return 0;
}

fn app_tick() {
	cleanup_tick();
	let lookup = lookup_tick();
	return worker_tick() || lookup;
}

fn request_json() {
	if !web_length { return j_object(); }
	if mono_mp_prefix_type(web_type, "multipart/form-data") && web_prefix("/api/") {
		let action = next(next(first(split(web_path + 5, 47))));
		if action && contains_word("picture pictures", j_value(action)) { return j_object(); }
	}
	if !mono_mp_prefix_type(web_type, "application/json") { return fail(415, "Expected JSON."); }
	let limit = 65536;
	if m_eq(web_path, "/mcp") { limit = 1048576; }
	if m_eq(web_path, "/api/offline/sync") { limit = 256000; }
	if web_length > limit { return fail(413, "JSON body is too large."); }
	let body = j_parse_bytes(web_body, web_length);
	if !body { return fail(400, "Invalid JSON."); }
	if j_kind(body) != 4 { return fail(400, "Expected a JSON object."); }
	return body;
}

fn app_request(fd) {
	if reading() {
		if m_eq(web_path, "/health") { return reply(fd, 200, "text/plain", "ok", ""); }
		if m_eq(web_path, "/style.css") { return asset(fd, stylesheet); }
		if m_eq(web_path, "/map.js") { return asset(fd, map_js); }
		if m_eq(web_path, "/calendar.js") { return asset(fd, calendar_js); }
		if m_eq(web_path, "/client.js") { return asset(fd, client_js); }
		if m_eq(web_path, "/device.js") { return asset(fd, device_js); }
		if m_eq(web_path, "/device-store.js") { return asset(fd, device_store); }
		if m_eq(web_path, "/device-model.js") { return asset(fd, device_model); }
		if m_eq(web_path, "/flexscript/libs/monolith/sync.js") { return asset(fd, sync_model); }
		if m_eq(web_path, "/flexscript/libs/monolith/sync-store.js") { return asset(fd, sync_store); }
		if m_eq(web_path, "/flexscript/libs/monolith/sync-decisions.js") { return asset(fd, sync_decisions); }
		if m_eq(web_path, "/offline") { return reply(fd, 200, "text/html; charset=utf-8", mono_resource_data(device_shell), ""); }
		if m_eq(web_path, "/service-worker.js") { return reply(fd, 200, "text/javascript; charset=utf-8", device_worker, "Service-Worker-Allowed: /\r\n"); }
		if m_eq(web_path, "/favicon.ico") || m_eq(web_path, "/favicon.png") { return asset(fd, icon_file); }
	}
	let write = !reading();
	if !db_start(write || web_cookie || authorization || m_eq(web_path, "/oauth/authorize")) { return error_reply(fd, 500, "Storage unavailable."); }
	authenticate(web_cookie, authorization);
	if problem { db_end(); return error_reply(fd, status, problem); }
	if web_prefix("/oauth/") || web_prefix("/.well-known/") { return oauth_request(fd); }
	if m_eq(web_path, "/mcp") || web_prefix("/mcp/uploads/") { return mcp_request(fd); }
	if web_route("GET", "/api/jobs/events") {
		api(web_method, web_path, 0);
		if !db_end() { return error_reply(fd, status, problem); }
		return 1;
	}
	if web_route("GET", "/events") {
		db_end();
		if !browser_session() { return error_reply(fd, 401, "Sign in to subscribe."); }
		return web_subscribe();
	}
	if reading() && !web_prefix("/api/") && !m_eq(web_path, "/version") {
		if api_key { db_end(); return error_reply(fd, 403, "Browser sign-in required."); }
		page_request(fd);
		db_end();
		return 1;
	}
	let result = 0;
	let action = web_route("POST", "/action");
	if action { result = form_action(); }
	else { result = api(web_method, web_path, 0); }
	if web_deferred() { db_end(); return 1; }
	if !problem && !write && j_kind(result) == 7 {
		picture_reply(fd, j_value(result));
		db_end();
		return 1;
	}
	let encoded = 0;
	if !problem { encoded = bounded_json(result); }
	if !db_end() { return error_reply(fd, status, problem); }
	if write { web_publish(); }
	if action && !m_eq(web_accept, "application/json") {
		return reply(fd, 303, "text/plain", "", m_cat(cookie_header, "Location: /\r\n"));
	}
	return reply(fd, status, "application/json; charset=utf-8", encoded, cookie_header);
}

fn main(argc, argv) {
	if mono_source_entry(load64(argv)) { return mono_native(argc, argv); }
	h_environment(argc, argv);
	let backup = argc > 1 && m_eq(load64(argv + 8), "--backup");
	if backup && argc == 4 { return backup_store(load64(argv + 16), load64(argv + 24)); }
	if backup || argc > 3 || (argc > 1 && m_eq(load64(argv + 8), "--help")) {
		m_print(1, "Usage: pupler-flex [PORT [FILE.flexdb]]\n       pupler-flex --backup SOURCE.flexdb NEW.flexdb\nDefaults to localhost:5996 and pupler.flexdb\n");
		return backup || argc > 3;
	}
	let port = 5996;
	let path = "pupler.flexdb";
	if argc > 1 { port = m_number(load64(argv + 8)); }
	if argc > 2 { path = load64(argv + 16); }
	m_assert(port > 0 && port <= 65535, "Invalid port");
	if app_init(path) { return 1; }
	return serve_local(port);
}
