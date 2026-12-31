import "support/mcp.flex";

// Combine the pre-migration contract with the current route and resource
// declarations. Exercise an actual path for each parameterized route.
fn include_path(paths, template) {
	let pieces = j_split(template, 47);
	let segment = j_first(pieces);
	let path = h_buffer();
	while segment {
		let text = j_value(segment);
		if load8(text) == 58 { text = "1"; }
		if load8(text) { h_text(path, "/"); h_text(path, text); }
		segment = j_next(segment);
	}
	if !j_includes(paths, h_data(path)) { add(paths, 0, j_text(h_data(path))); }
	return 1;
}
fn registered_paths(paths, file, prefix, resource) {
	let lines = j_split(h_read(file), 10);
	let line = j_first(lines);
	let count = 0;
	while line {
		let text = h_trim(j_value(line));
		if h_starts(text, prefix) && (resource || h_has(text, "\", \"/")) {
			let fields = j_split(text, 34);
			let name = text_at(fields, "3");
			if resource {
				let path = m_cat("/api/", name);
				include_path(paths, path);
				include_path(paths, m_cat(path, "/:id"));
			} else if !m_eq(text_at(fields, "5"), "public") {
				include_path(paths, name);
			}
			count = count + 1;
		}
		line = j_next(line);
	}
	return check(count > 0, h_cat("No route declarations read from ", file));
}
fn protected_paths() {
	let paths = j_array();
	let legacy = j_first(json(h_read("test/fixtures/routes.json")));
	while legacy {
		include_path(paths, j_value(legacy));
		legacy = j_next(legacy);
	}
	registered_paths(paths, "flex/routes.flex", "api_route(\"", 0);
	registered_paths(paths, "flex/routes.flex", "scoped_route(\"", 0);
	registered_paths(paths, "flex/model.flex", "resource(\"", 1);
	includes_row(paths, j_text("/mcp"));
	includes_row(paths, j_text("/version"));
	return paths;
}
fn check_routes(malformed) {
	let methods = j_split("GET HEAD OPTIONS POST PUT PATCH DELETE", 32);
	let invalid = merge(cookie_header(cookie), bearer("invalid"));
	let path = j_first(protected_paths());
	while path {
		let mark = m_mark();
		let host = h_mark();
		let method = j_first(methods);
		while method {
			let verb = j_value(method);
			let body = 0;
			if malformed && (m_eq(verb, "POST") || m_eq(verb, "PUT") || m_eq(verb, "PATCH")) { body = raw("unparseable"); }
			http(verb, j_value(path), body, anonymous(), 401);
			http(verb, j_value(path), body, invalid, 401);
			if !malformed { http(verb, j_value(path), 0, cookie_header("pupler_session=invalid"), 401); }
			method = j_next(method);
		}
		operation = 0;
		m_reset(mark);
		h_reset(host);
		path = j_next(path);
	}
	return 1;
}
fn check_ownership(headers, alice, bob, input, running, unassigned) {
	let own = http("POST", "/api/time-entries/start", input, headers, 201);
	expect(own, "user_id", j_get(alice, "id"));
	let listed = http("GET", "/api/time-entries", 0, headers, 200);
	let entry = j_first(listed);
	while entry {
		expect(entry, "user_id", j_get(alice, "id"));
		entry = j_next(entry);
	}
	let other = j_first(two(running, unassigned));
	while other {
		let path = path_id("/api/time-entries", other);
		http("GET", path, 0, headers, 404);
		http("PATCH", path, j_object(), headers, 404);
		http("PUT", path, j_object(), headers, 404);
		http("DELETE", path, 0, headers, 404);
		http("POST", m_cat(path, "/stop"), j_object(), headers, 404);
		other = j_next(other);
	}
	let mine = path_id("/api/time-entries", own);
	let owner = j_first(two(j_get(bob, "id"), j_nothing()));
	while owner {
		let change = obj("user_id", owner);
		http("POST", "/api/time-entries/start", change, headers, 403);
		http("POST", "/api/time-entries", change, headers, 403);
		http("PUT", mine, change, headers, 403);
		http("PATCH", mine, change, headers, 403);
		http("GET", m_cat("/api/time-entries?user_id=", j_encode(owner)), 0, headers, 403);
		http("GET", m_cat("/api/time-report?user_id=", j_encode(owner)), 0, headers, 403);
		owner = j_next(owner);
	}
	let report = http("GET", "/api/time-report", 0, headers, 200);
	expect(report, "period.user_id", j_get(alice, "id"));
	expect(report, "running_entry.id", j_get(own, "id"));
	http("PATCH", mine, obj("description", j_text("Mine")), headers, 200);
	http("POST", m_cat(mine, "/stop"), j_object(), headers, 200);
	http("DELETE", mine, 0, headers, 204);
	return 1;
}
// The HTTP client exposes only the first Set-Cookie. Read the full header
// block to check that the browser also gets a separate deletion cookie.
fn session_headers(method_path, cookies) {
	let fd = tcp_connect("127.0.0.1", port, 5000);
	check(fd >= 0, "Could not connect for session header check");
	let line = h_cat3(method_path, " HTTP/1.1\r\nHost: 127.0.0.1:", port);
	let wire = h_cat3(line, "\r\nConnection: close\r\nContent-Length: 0\r\nCookie: ", m_cat(cookies, "\r\n\r\n"));
	let deadline = net_now() + 5000;
	check(tcp_write(fd, wire, m_len(wire), deadline), "Could not send session request");
	let response = h_buffer();
	let block = h_take(4096);
	while !h_has(h_data(response), "\r\n\r\n") {
		let n = tcp_read(fd, block, 4096, deadline);
		check(n > 0 && h_size(response) < 65536, "Missing session response headers");
		h_append(response, block, n);
	}
	tcp_close(fd);
	return h_slice(h_data(response), h_find(h_data(response), "\r\n\r\n") + 2);
}

fn run_authorization() {
	if begin_case("punisher / time ownership isolates cookies and API keys while preserving administrator access") {
		seeded(0);
		let project = create("/api/projects", obj("name", j_text("Ownership")));
		let alice = account_with_profile("alice", "ownership-password", 0, "member");
		let bob = account_with_profile("bob", "ownership-password", 0, "member");
		let auth = cookie_header(session_of(alice));
		let key = http("POST", "/api/auth/api-keys", obj("name", j_text("Ownership")), auth, 201);
		let input = obj("project_id", j_get(project, "id"));
		let running = http("POST", "/api/time-entries/start", input, cookie_header(session_of(bob)), 201);
		expect(running, "user_id", j_get(bob, "id"));
		let time = json("{\"started_at\":\"2026-01-01T00:00:00.000Z\",\"ended_at\":\"2026-01-01T01:00:00.000Z\"}");
		let unassigned = create("/api/time-entries", merge(input, time));
		check_ownership(auth, alice, bob, input, running, unassigned);
		check_ownership(bearer(text_at(key, "key")), alice, bob, input, running, unassigned);
		let path = path_id("/api/time-entries", running);
		expect(get(path), "ended_at", j_nothing());
		api("POST", m_cat(path, "/stop"), j_object(), 200);
		finish_case();
	}
	if begin_case("punisher / every protected HTTP route rejects unauthenticated requests before method or input handling") {
		seeded(0);
		check_routes(0);
		finish_case();
	}
	if begin_case("punisher / MCP rejects a browser session without an OAuth token and invalid upload links") {
		seeded(0);
		let msg = json("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":{}}");
		api("POST", "/mcp", msg, 401);
		http("PUT", "/mcp/uploads/invalid", binary(h_unhex("89504e47"), 4), mime("image/png"), 401);
		finish_case();
	}
	if begin_case("punisher / cookie-authenticated mutations reject cross-origin browser requests") {
		seeded(0);
		let path = j_first(j_split("/api/auth/logout /api/products /api/auth/password", 32));
		while path {
			http("POST", j_value(path), j_object(), obj("Origin", j_text("https://evil.example")), 403);
			http("POST", j_value(path), j_object(), obj("Sec-Fetch-Site", j_text("cross-site")), 403);
			path = j_next(path);
		}
		let session = request("GET", "/api/auth/session", 0, 0);
		require_status(session, 200);
		str_eq(header_of(session, "cache-control"), "no-store");
		finish_case();
	}
	if begin_case("punisher / PUBLIC_ORIGIN permits HTTPS proxy mutations and rejects other origins and forged forwarding headers") {
		let site = "https://pupler.example.com:8443";
		seed_user(0);
		launch_fixture(obj("PUBLIC_ORIGIN", j_text(m_cat(site, "/"))));
		let product = json("{\"name\":\"Proxy test\",\"category\":\"food\",\"default_unit\":\"pcs\",\"is_perishable\":false}");
		let headers = pair("Origin", j_text(site), "Sec-Fetch-Site", j_text("same-origin"));
		http("POST", "/api/products", product, headers, 201);
		let origins = json("[\"http://pupler.example.com:8443\",\"https://pupler.example.com\",\"https://evil.example\",\"null\"]");
		let origin = j_first(add(origins, 0, j_text(base)));
		while origin {
			let forged = json("{\"X-Forwarded-Host\":\"pupler.example.com:8443\",\"X-Forwarded-Proto\":\"https\"}");
			http("POST", "/api/products", product, add(forged, "Origin", origin), 403);
			origin = j_next(origin);
		}
		http("POST", "/api/products", product, replace(headers, "Sec-Fetch-Site", j_text("cross-site")), 403);
		let account = json("{\"username\":\"test\",\"password\":\"test-password\"}");
		http("POST", "/api/auth/login", account, add(anonymous(), "Origin", j_text(site)), 200);
		finish_case();
	}
	if begin_case("punisher / active content cannot be uploaded or served inline as an image") {
		seeded(0);
		let product = create(
			"/api/products",
			json("{\"name\":\"Security test\",\"category\":\"food\",\"barcode\":\"security-test\",\"default_unit\":\"pcs\",\"is_perishable\":false}")
		);
		let path = indexed("/api/products", product, "/picture");
		let svg = raw("<svg xmlns=\"http://www.w3.org/2000/svg\"><script>alert(1)</script></svg>");
		require_status(upload_picture(path, "attack.svg", "image/svg+xml", svg), 400);
		require_status(upload_picture(path, "safe.png", "image/png", binary(h_unhex("89504e47"), 4)), 200);
		let image = request("GET", path, 0, 0);
		require_status(image, 200);
		str_eq(header_of(image, "x-content-type-options"), "nosniff");
		str_eq(header_of(image, "content-security-policy"), "sandbox");
		finish_case();
	}
	if begin_case("punisher / in-app updates are admin-only and unavailable in source-server mode") {
		seeded(0);
		expect(get("/api/update"), "supported", j_boolean(0));
		has(get("/api/update?check=1"), json("{\"supported\":false,\"available\":false}"));
		http("GET", "/api/update?check=1", 0, anonymous(), 401);
		let viewer = session_of(new_account("update-viewer", "viewer-password", 0));
		http("GET", "/api/update?check=1", 0, cookie_header(viewer), 403);
		api("POST", "/api/update", 0, 409);
		http("GET", "/api/update", 0, merge(cookie_header(cookie), bearer("invalid")), 401);
		finish_case();
	}
	if begin_case("native / every protected route requires authentication before parsing a request") {
		setup();
		check_routes(1);
		let other = other_member();
		http("GET", "/api/update", 0, cookie_header(other), 403);
		api("POST", "/api/update", j_object(), 409);
		has(get("/api/update"), json("{\"supported\":false,\"available\":false}"));
		get("/version");
		finish_case();
	}
	if begin_case("native / first account, authorization, origin, tokens and session revocation") {
		setup();
		http("POST", "/api/auth/setup", credentials(), anonymous(), 409);
		http("GET", "/api/auth/session", 0, anonymous(), 401);
		http("POST", "/api/groups", obj("name", j_text("ignored")), obj("Origin", j_text("https://other.invalid")), 403);
		equal(get("/api/groups"), j_array());
		expect(get("/api/users"), "0.password_hash", 0);
		api("PATCH", "/api/users/1", obj("password", j_text("")), 400);
		let other = other_member();
		http("GET", "/api/users", 0, cookie_header(other), 403);
		let key = create("/api/auth/api-keys", obj("name", j_text("test")));
		expect(key, "last_used_at", j_nothing());
		let auth = bearer(text_at(key, "key"));
		http("GET", "/api/products", 0, auth, 200);
		kind_is(at(get("/api/auth/api-keys"), "0.last_used_at"), 2);
		http("GET", "/api/auth/api-keys", 0, auth, 403);
		expect(get("/api/auth/api-keys"), "0.key_hash", 0);
		remove(path_id("/api/auth/api-keys", key));
		http("GET", "/api/products", 0, merge(cookie_header(cookie), auth), 401);
		api("POST", "/api/auth/logout", j_object(), 204);
		api("GET", "/api/auth/session", 0, 401);
		finish_case();
	}
	if begin_case("native / session cookies are unique and explicit authorization never falls back to a cookie") {
		setup();
		session_check(h_cat3("other=1; ", cookie, "; another=2"), 200);
		session_check(h_cat3(cookie, "; ", cookie), 401);
		session_check(m_cat(cookie, "; pupler_session="), 401);
		session_check(m_cat("pupler_session=wrong; ", cookie), 401);
		http("GET", "/api/auth/session", 0, merge(cookie_header(cookie), bearer("invalid")), 401);
		http("GET", "/api/auth/session", 0, add(cookie_header(cookie), "Authorization", j_text("Basic abcd")), 401);
		session_check(cookie, 200);
		finish_case();
	}
	if begin_case("native / Flexscript session cookies migrate in place and logout clears both names") {
		setup_with(obj("PUBLIC_ORIGIN", j_text("https://pupler.example.test")));
		let flex = h_replace(cookie, "pupler_session=", "pupler_flex_session=");
		let migrated = request("GET", "/api/auth/session", 0, cookie_header(flex));
		expect(require_status(migrated, 200), "user.id", j_number(1));
		str_eq(session_of(migrated), cookie);
		let headers = session_headers("GET /api/auth/session", flex);
		let attributes = "; Secure; Path=/; HttpOnly; SameSite=Strict; Max-Age=";
		let clear = h_cat3("\r\nSet-Cookie: pupler_flex_session=", attributes, "0\r\n");
		check(h_has(headers, h_cat3("\r\nSet-Cookie: ", cookie, attributes)), "Missing secure migrated cookie");
		check(h_has(headers, clear), "Flexscript cookie not retired");
		let current = request("GET", "/api/auth/session", 0, cookie_header(cookie));
		require_status(current, 200);
		str_eq(session_of(current), "");
		let logout = session_headers("POST /api/auth/logout", flex);
		check(h_has(logout, h_cat3("\r\nSet-Cookie: pupler_session=", attributes, "0\r\n")), "Session cookie not cleared");
		check(h_has(logout, clear), "Flexscript cookie not cleared on logout");
		session_check(cookie, 401);
		session_check(flex, 401);
		finish_case();
	}
	if begin_case("native / mixed session cookies reject ambiguous accounts and preserve bearer precedence") {
		setup();
		let flex = h_replace(login("test", "A test password!"), "pupler_session=", "pupler_flex_session=");
		let other = other_member();
		session_check(h_cat3(flex, "; ", other), 401);
		session_check(h_cat3(other, "; ", flex), 401);
		let stale = login("other", "A test password!");
		http("POST", "/api/auth/logout", 0, cookie_header(stale), 204);
		let recovered = request("GET", "/api/auth/session", 0, cookie_header(h_cat3(stale, "; ", flex)));
		expect(require_status(recovered, 200), "user.id", j_number(1));
		str_eq(session_of(recovered), h_replace(flex, "pupler_flex_session=", "pupler_session="));
		session_check(h_cat3(flex, "; ", flex), 401);
		session_check(h_cat3(cookie, "; pupler_flex_session=; ", flex), 401);
		session_check(h_cat3(flex, "; pupler_session=wrong; ", cookie), 401);
		session_check(h_cat3("other_pupler_session=ignored; ", flex, "; name=pupler_session=ignored"), 200);
		http("GET", "/api/auth/session", 0, merge(cookie_header(flex), bearer("invalid")), 401);
		let key = create("/api/auth/api-keys", obj("name", j_text("CLI")));
		let mixed = merge(cookie_header(h_cat3(other, "; ", flex)), bearer(text_at(key, "key")));
		let api_session = request("GET", "/api/auth/session", 0, mixed);
		expect(require_status(api_session, 200), "user.id", j_number(1));
		str_eq(session_of(api_session), "");
		let both = cookie_header(h_cat3(flex, "; ", cookie));
		let selected = request("GET", "/api/auth/session", 0, both);
		require_status(selected, 200);
		str_eq(session_of(selected), cookie);
		http("POST", "/api/auth/logout", 0, both, 204);
		session_check(cookie, 401);
		session_check(flex, 401);
		session_check(other, 200);
		finish_case();
	}
	if begin_case("native / registered routes enforce the current role and credential before decoding a body") {
		setup();
		let other = cookie_header(other_member());
		let key = create("/api/auth/api-keys", obj("name", j_text("admin CLI")));
		let auth = merge(cookie_header(cookie), bearer(text_at(key, "key")));
		let plain = mime("text/plain");
		let methods = json(h_cat3(
			h_cat(
				"{\"auth/api-keys\":\"POST\",\"auth/api-keys/1\":\"DELETE\",\"auth/password\":\"POST\",",
				"\"auth/passkeys/options\":\"POST\",\"auth/connections/abc_123\":\"PATCH\",\"users\":\"POST\","
			),
			"\"users/2\":\"PATCH\",\"users/2/invite\":\"POST\",\"update\":\"POST\",",
			"\"external-integrations/clockify\":\"POST\",\"import-schedules/1/run\":\"POST\"}"
		));
		let method = j_first(methods);
		while method {
			let path = m_cat("/api/", j_key(method));
			http(j_value(method), path, j_object(), merge(plain, auth), 403);
			http(j_value(method), path, j_object(), plain, 415);
			method = j_next(method);
		}
		http("GET", "/api/offline/snapshot", 0, auth, 403);
		http("GET", "/api/products", 0, auth, 200);
		http("GET", "/api/jobs/events", 0, other, 403);
		http("GET", "/api/auth/connections", 0, other, 200);
		http("GET", "/api/users/1", 0, other, 404);
		http("POST", "/api/users", j_object(), merge(plain, other), 403);
		patch("/api/users/2", obj("is_admin", j_boolean(1)));
		http("GET", "/api/users/1", 0, other, 200);
		patch("/api/users/2", obj("is_admin", j_boolean(0)));
		http("GET", "/api/users", 0, other, 403);
		http("GET", "/api/users/1", 0, other, 404);
		count_is(get("/api/users"), 2);
		finish_case();
	}
	if begin_case("native / only registered methods and complete paths reach the resource handler") {
		setup();
		let group = create("/api/groups", obj("name", j_text("Keep")));
		let path = path_id("/api/groups", group);
		let invalid = j_first(j_split("1/ 1/extra /1 :id %31 01 1/anything/2", 32));
		while invalid {
			api("DELETE", m_cat("/api/groups/", j_value(invalid)), 0, 404);
			invalid = j_next(invalid);
		}
		api("POST", path, obj("name", j_text("Changed")), 405);
		api("HEAD", path, 0, 200);
		expect(get(path), "name", j_text("Keep"));
		http("POST", "/api/auth/invites/anything/new", j_object(), anonymous(), 404);
		http("POST", "/api/auth/password", j_object(), anonymous(), 401);
		finish_case();
	}
	return 0;
}
