import "support/mcp.flex";

fn check_pkce(verifier, valid) {
	let pending = pending_with("todos:read", cookie, verifier, 0);
	let reply = token_form(exchange_for(pending));
	if valid { expect(require_status(reply, 200), "token_type", j_text("Bearer")); }
	else { expect(require_status(reply, 400), "error", j_text("invalid_grant")); }
	return 1;
}
fn age_oauth(minutes) {
	stop_server();
	let copy = temp("oauth-test-copy.flexdb");
	if !h_exists(copy) {
		let contents = file_bytes(db_file);
		h_save_bytes(copy, j_value(contents), j_first(contents), 384);
	}
	let fixture = h_absolute("dist/pupler-age-oauth");
	let result = run_test(h_args(fixture, m_int(minutes), 0, 0, 0, 0), "", 0);
	let deadlines = json(success(result));
	launch(copy, 0, port);
	return deadlines;
}
fn deadline(value, minutes, before, after) {
	let issued = value - minutes * 60000;
	return check(issued >= before && issued <= after, "OAuth deadline outside the issuance window");
}
fn run_oauth() {
	if begin_case("native / OAuth registration rate limits use only the trusted end of a configured proxy chain") {
		setup();
		let uri = oauth_callback();
		let i = 1;
		while i <= 20 {
			require_status(register_client(uri, m_cat("198.51.100.", m_int(i)), 0), 201);
			i = i + 1;
		}
		require_status(register_client(uri, "203.0.113.1", 0), 429);
		stop_server();
		launch(db_file, obj("TRUSTED_PROXY_IPS", j_text("127.0.0.1, 2001:db8::1")), 0);
		i = 0;
		while i < 20 {
			require_status(register_client(uri, "198.51.100.1, 2001:db8::1", 0), 201);
			i = i + 1;
		}
		require_status(register_client(uri, "203.0.113.1, 198.51.100.1, 2001:db8:0::1", 0), 429);
		require_status(register_client(uri, "198.51.100.2", 0), 201);
		i = 0;
		while i < 20 {
			require_status(register_client(uri, "malformed", 0), 201);
			i = i + 1;
		}
		require_status(register_client(uri, "198.51.100.2, invalid", 0), 429);
		require_status(register_client(uri, "198.51.100.2", 0), 201);
		stop_server();
		let invalid = temp("bad.flexdb");
		reject_start(invalid, obj("TRUSTED_PROXY_IPS", j_text("127.0.0.1,example.invalid")), 0);
		check(!h_exists(invalid), "Invalid proxy created a database");
		finish_case();
	}
	if begin_case("native / OAuth discovery, registered callbacks, explicit session-bound consent, PKCE and single-use codes") {
		setup();
		let other = other_member();
		let meta = http("GET", "/.well-known/oauth-authorization-server", 0, anonymous(), 200);
		expect(meta, "issuer", j_text(base));
		expect(meta, "code_challenge_methods_supported", one(j_text("S256")));
		expect(meta, "registration_endpoint", j_text(m_cat(base, "/oauth/register")));
		let resource = http("GET", "/.well-known/oauth-protected-resource/mcp", 0, anonymous(), 200);
		expect(resource, "resource", j_text(oauth_resource()));
		let uri = j_first(j_split(
			"http://remote.invalid/path http://localhost@evil.invalid/path https://evil.invalid/foo#fragment https://example.org/cb?code=bad",
			32
		));
		while uri {
			require_status(register_client(j_value(uri), 0, 0), 400);
			uri = j_next(uri);
		}
		let pending = pending_auth("products:read receipts:read receipts:write", cookie);
		let approval = j_get(pending, "approval");
		let login = request("GET", text_at(pending, "location"), 0, anonymous());
		str_eq(header_of(login, "location"), m_cat("/login?connect=", text_at(approval, "request")));
		let invalid = json("{\"code_challenge_method\":\"plain\",\"redirect_uri\":\"https://unknown.invalid\",\"scope\":\"admin\"}");
		add(invalid, "resource", j_text(m_cat(base, "/api")));
		let field = j_first(invalid);
		while field {
			require_status(consent_start(replace(j_get(pending, "params"), j_key(field), field)), 400);
			field = j_next(field);
		}
		let scopes = "products:read receipts:read";
		require_status(post_approval(approval, other, scopes), 400);
		require_status(post_approval(replace(approval, "csrf", j_text("bad")), cookie, scopes), 400);
		require_status(post_approval(approval, cookie, "inventory:write"), 400);
		equal(grants(cookie), j_array());
		let exchange = exchange_for(replace(pending, "scope", j_text(scopes)));
		require_status(post_approval(approval, cookie, scopes), 400);
		require_status(token_form(replace(exchange, "code_verifier", j_text(h_repeat("v", 43)))), 400);
		let issued = require_status(token_form(exchange), 200);
		has(issued, json("{\"expires_in\":900,\"token_type\":\"Bearer\"}"));
		expect(issued, "scope", j_text(scopes));
		require_status(token_form(exchange), 400);
		http("GET", "/api/products", 0, merge(cookie_header(cookie), bearer(access(issued))), 401);
		let connections = grants(cookie);
		count_is(connections, 1);
		expect(connections, "0.client.name", j_text("Test connector"));
		expect(connections, "0.scope", j_text(scopes));
		let path = connection_path(item(connections, 0));
		http("DELETE", path, 0, cookie_header(other), 404);
		patch(path, obj("scope", j_text("receipts:read")));
		let refresh = refresh_fields(replace(issued, "client_id", j_get(exchange, "client_id")));
		let rotated = require_status(token_form(refresh), 200);
		expect(rotated, "scope", j_text("receipts:read"));
		different(j_get(rotated, "refresh_token"), j_get(issued, "refresh_token"));
		require_status(token_form(refresh), 400);
		require_status(token_form(replace(refresh, "refresh_token", j_get(rotated, "refresh_token"))), 400);
		equal(grants(cookie), j_array());
		finish_case();
	}
	if begin_case("native / OAuth client grant types survive backup and restore, and code-only clients receive no refresh token") {
		setup();
		let types = j_first(json("[[],[\"refresh_token\"],[\"authorization_code\",\"client_credentials\"]]"));
		while types {
			require_status(register_client(oauth_callback(), 0, types), 400);
			types = j_next(types);
		}
		let limited = pending_with("todos:read", cookie, 0, one(j_text("authorization_code")));
		let normal = pending_with("todos:read", cookie, 0, json("[\"refresh_token\",\"authorization_code\"]"));
		stop_server();
		let restored = temp("restored.flexdb");
		backup(db_file, restored, 0);
		launch(restored, 0, port);
		let simple = redeem(limited);
		ping(access(simple), 200);
		expect(simple, "refresh_token", 0);
		let fake = replace(simple, "refresh_token", j_get(simple, "access_token"));
		require_status(token_form(refresh_fields(fake)), 400);
		let issued = redeem(normal);
		ping(access(issued), 200);
		kind_is(j_get(issued, "refresh_token"), 2);
		require_status(token_form(refresh_fields(issued)), 200);
		finish_case();
	}
	if begin_case("native / PKCE validates the verifier length and alphabet even when its S256 challenge matches") {
		setup();
		check_pkce(h_repeat("v", 42), 0);
		check_pkce(h_repeat("v", 43), 1);
		check_pkce(m_cat(h_repeat("v", 124), ".~-_"), 1);
		check_pkce(h_repeat("v", 129), 0);
		check_pkce(m_cat(h_repeat("v", 42), "="), 0);
		check_pkce(h_repeat("+", 43), 0);
		check_pkce(h_cat3(h_repeat("v", 21), " ", h_repeat("v", 21)), 0);
		check_pkce(h_repeat("ä", 43), 0);
		finish_case();
	}
	if begin_case("native / native OAuth deadlines survive restarts, expire independently and never extend on refresh") {
		setup();
		let before = dt_wall_ms();
		let auth = authorize("receipts:write", cookie);
		let upload = prepare_image(access(auth));
		let pending = pending_auth("products:read", cookie);
		let approved = exchange_for(pending_auth("products:read", cookie));
		let after = dt_wall_ms();
		let initial = age_oauth(6);
		count_is(j_get(initial, "authorizations"), 3);
		let row = j_first(j_get(initial, "authorizations"));
		while row {
			let minutes = 10;
			if j_value(j_get(row, "issued")) { minutes = 5; }
			deadline(int_at(row, "expires"), minutes, before, after);
			row = j_next(row);
		}
		deadline(int_at(initial, "uploads.0.expires"), 15, before, after);
		let tokens = j_get(initial, "tokens");
		deadline(int_at(member_of(tokens, "kind", j_text("access")), "expires"), 15, before, after);
		let absolute = int_at(member_of(tokens, "kind", j_text("refresh")), "expires");
		deadline(absolute, 43200, before, after);
		require_status(token_form(approved), 400);
		ping(access(auth), 200);
		let consent = require_status(consent_prompt(text_at(pending, "location"), cookie), 200);
		let refresh = refresh_fields(auth);
		let next = require_status(token_form(refresh), 200);
		let middle = age_oauth(5);
		let expiry = j_array();
		row = j_first(j_get(middle, "tokens"));
		while row {
			if m_eq(j_string(row, "kind"), "refresh") { add(expiry, 0, j_get(row, "expires")); }
			row = j_next(row);
		}
		equal(expiry, two(j_number(absolute - 360000), j_number(absolute - 360000)));
		let current = replace(j_get(pending, "approval"), "csrf", j_get(consent, "csrf"));
		require_status(post_approval(current, cookie, text_at(pending, "scope")), 400);
		ping(access(auth), 200);
		age_oauth(5);
		ping(access(auth), 401);
		http("PUT", text_at(upload, "upload_url"), favicon(), anonymous(), 401);
		ping(access(next), 200);
		age_oauth(43200);
		ping(access(next), 401);
		require_status(token_form(replace(refresh, "refresh_token", j_get(next, "refresh_token"))), 400);
		get("/api/auth/connections");
		finish_case();
	}
	if begin_case("native / OAuth cancellation consumes approval and revocation survives a restart") {
		setup();
		let pending = pending_auth(0, cookie);
		let denial = replace(j_get(pending, "approval"), "decision", j_text("deny"));
		let denied = form("/oauth/authorize", denial, browser_auth(cookie));
		require_status(denied, 303);
		str_eq(param(header_of(denied, "location"), "error"), "access_denied");
		require_status(approve(pending), 400);
		equal(grants(cookie), j_array());
		let grant = authorize(0, cookie);
		let fields = pair("client_id", j_get(grant, "client_id"), "token", j_get(grant, "access_token"));
		require_status(form("/oauth/revoke", fields, 0), 200);
		restart();
		equal(grants(cookie), j_array());
		finish_case();
	}
	return 0;
}
