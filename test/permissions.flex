import "support/policy.flex";

// An unrecognized input stops otherwise permitted calls before they change
// data. A missing scope must be rejected even earlier, before input decoding.
fn probe_permission(name, gates, allowed, audience, team) {
	let mark = m_mark();
	let host = h_mark();
	let args = replace(audience, "permission_probe", j_boolean(1));
	let missing = missing_permission(gates, allowed, team);
	if missing { forbidden(mcp_token, name, args, missing); }
	else { check(h_has(rejected(name, args), "permission_probe"), "Permission probe reached an operation"); }
	operation = 0;
	m_reset(mark);
	h_reset(host);
	return 1;
}
fn probe_selection(path, tools, gates, allowed) {
	patch(path, obj("scope", j_text(join_strings(allowed, " "))));
	expect(mcp("get_account", 0), "scopes", allowed);
	let entry = j_first(tools);
	while entry {
		let name = text_at(entry, "name");
		let required = j_get(gates, name);
		let props = at(entry, "inputSchema.properties");
		probe_permission(name, required, allowed, 0, 0);
		if j_get(props, "user_id") {
			probe_permission(name, required, allowed, obj("user_id", j_number(1)), 0);
			probe_permission(name, required, allowed, obj("user_id", j_number(2)), 1);
			probe_permission(name, required, allowed, obj("user_id", j_nothing()), 1);
		}
		if j_get(props, "all_users") {
			probe_permission(name, required, allowed, obj("all_users", j_boolean(1)), 1);
		}
		entry = j_next(entry);
	}
	return 1;
}
fn grant_error(fields, reason) {
	let body = require_status(token_form(fields), 400);
	return expect(body, "error", j_text(reason));
}
fn invalid_grant(fields) { return grant_error(fields, "invalid_grant"); }
fn token_race(fields, n) {
	let headers = merge(anonymous(), mime("application/x-www-form-urlencoded"));
	let results = race("POST", "/oauth/token", raw(encode_form(fields)), headers, n);
	return response_body(one_winner(results, 200, 400));
}

fn run_permissions() {
	if begin_case("permissions / all MCP tool gates agree with the policy for single permissions, complements and every time audience") {
		seeded(0);
		let groups = expected_groups();
		let scopes = expected_scopes(groups);
		let gates = expected_gates(groups);
		let meta = http("GET", "/.well-known/oauth-authorization-server", 0, anonymous(), 200);
		expect(meta, "scopes_supported", scopes);
		connect_mcp(join_strings(scopes, " "));
		let path = connection_path(item(grants(cookie), 0));
		let tools = list_tools(mcp_token);
		count_is(tools, j_count(gates));
		let gate = j_first(gates);
		while gate {
			operation = m_cat("Discover MCP tool ", j_key(gate));
			let entry = member_of(tools, "name", j_text(j_key(gate)));
			check(entry, h_cat("Missing tool ", j_key(gate)));
			expect(entry, "_meta.securitySchemes.0.scopes", gate);
			gate = j_next(gate);
		}
		probe_selection(path, tools, gates, scopes);
		let scope = j_first(scopes);
		while scope {
			probe_selection(path, tools, gates, one(scope));
			probe_selection(path, tools, gates, select_except(scopes, scope));
			scope = j_next(scope);
		}
		finish_case();
	}
	if begin_case("permissions / consent is bound to the latest form, session and origin and accepts only exact offered words") {
		seeded(0);
		let pending = pending_auth("products:read receipts:write time:read", cookie);
		let approval = j_get(pending, "approval");
		let fields = replace(approval, "scope", j_get(pending, "scope"));
		let path = "/oauth/authorize";
		let second = login("test", "test-password");
		check(!m_eq(second, cookie), "A second login reused a session");
		require_status(approve(replace(pending, "cookie", j_text(second))), 400);
		require_status(form(path, fields, cookie_header(cookie)), 403);
		let bad_origin = add(cookie_header(cookie), "Origin", j_text("https://other.invalid"));
		require_status(form(path, fields, bad_origin), 403);
		require_status(form(path, fields, add(anonymous(), "Origin", j_text(base))), 401);
		require_status(form(path, add(fields, "decision", j_text("deny")), browser_auth(cookie)), 400);

		let invalid = json(
			"[\"\",\" \",\"products:rea\",\"Products:read\",\"products:read\\ttime:read\",\"time:read_all\",\"products:read products:write\"]"
		);
		let scope = j_first(invalid);
		while scope {
			let response = post_approval(approval, cookie, j_value(scope));
			expect(require_status(response, 400), "error", j_text("invalid_scope"));
			scope = j_next(scope);
		}
		let prompt = require_status(consent_prompt(text_at(pending, "location"), second), 200);
		different(j_get(prompt, "csrf"), j_get(approval, "csrf"));
		require_status(approve(pending), 400);
		let current = replace(approval, "csrf", j_get(prompt, "csrf"));
		require_status(post_approval(current, cookie, text_at(pending, "scope")), 400);
		count_is(grants(cookie), 0);
		let allowed = approval_fields(current, "time:read  products:read time:read");
		let headers = add(browser_auth(second), "Content-Type", j_text("application/x-www-form-urlencoded"));
		let result = one_winner(race("POST", path, raw(encode_form(allowed)), headers, 2), 303, 400);
		equal(project_values(grants(cookie), "scope"), one(j_text("time:read products:read")));
		let code = param(header_of(result, "location"), "code");
		let exchange = replace(j_get(pending, "redeem"), "code", j_text(code));
		expect(require_status(token_form(exchange), 200), "scope", j_text("time:read products:read"));
		finish_case();
	}
	if begin_case("permissions / only one bound code exchange succeeds and a racing refresh revokes the whole token family") {
		seeded(0);
		let pending = pending_auth("receipts:write", cookie);
		let other = j_get(registration(0), "client_id");
		let exchange = exchange_for(pending);
		let bad_resource = j_text(m_cat(oauth_resource(), "/"));
		invalid_grant(replace(exchange, "client_id", other));
		invalid_grant(replace(exchange, "resource", bad_resource));
		invalid_grant(replace(exchange, "redirect_uri", j_text(m_cat(oauth_callback(), "?x=1"))));
		invalid_grant(replace(exchange, "code_verifier", j_text(h_repeat("a", 43))));
		invalid_grant(replace(exchange, "code", j_text("")));
		let first = token_race(exchange, 4);
		let refresh = refresh_fields(replace(first, "client_id", j_get(exchange, "client_id")));
		let revoke = pair("token", j_get(first, "access_token"), "client_id", other);
		require_status(form("/oauth/revoke", revoke, 0), 200);
		invalid_grant(replace(refresh, "refresh_token", j_get(first, "access_token")));
		invalid_grant(replace(refresh, "client_id", other));
		invalid_grant(replace(refresh, "resource", bad_resource));
		grant_error(replace(refresh, "scope", j_text("receipts:write products:read")), "invalid_scope");
		ping(access(first), 200);
		let next = require_status(token_form(refresh), 200);
		// A mismatched client or resource must not trigger replay revocation.
		invalid_grant(replace(refresh, "client_id", other));
		invalid_grant(replace(refresh, "resource", j_text(m_cat(base, "/api"))));
		ping(access(next), 200);
		let file = json("{\"filename\":\"pending.png\",\"content_type\":\"image/png\"}");
		let url = text_at(mcp_with("prepare_receipt_image_upload", file, access(next)), "upload_url");
		let last = token_race(replace(refresh, "refresh_token", j_get(next, "refresh_token")), 2);
		let tokens = j_first(add(two(first, next), 0, last));
		while tokens {
			ping(access(tokens), 401);
			invalid_grant(replace(refresh, "refresh_token", j_get(tokens, "refresh_token")));
			tokens = j_next(tokens);
		}
		http("PUT", url, favicon(), anonymous(), 401);
		count_is(grants(cookie), 0);
		finish_case();
	}
	if begin_case("permissions / a connection requires the owning browser session and revocation also blocks an outstanding code") {
		seeded(0);
		let session = session_of(new_account("owner", "other-password", 0));
		let owner = cookie_header(session);
		let exchange = exchange_for(pending_auth("todos:read", session));
		let path = connection_path(item(grants(session), 0));
		let key = http("POST", "/api/auth/api-keys", obj("name", j_text("API only")), owner, 201);
		let auth = merge(owner, bearer(text_at(key, "key")));
		count_is(grants(cookie), 0);
		http("GET", "/api/auth/connections", 0, auth, 403);
		let method = j_first(j_split("PUT PATCH DELETE", 32));
		while method {
			let input = obj("scope", j_text("todos:write"));
			api(j_value(method), path, input, 404);
			http(j_value(method), path, input, auth, 403);
			method = j_next(method);
		}
		let scope = j_first(json("[\"todos:read time:read_all\",\"time:write_all\",\"todos:read extra\",\"todos:read\\ntodos:write\"]"));
		while scope {
			http("PATCH", path, obj("scope", scope), owner, 400);
			scope = j_next(scope);
		}
		equal(project_values(grants(session), "scope"), one(j_text("todos:read")));
		http("DELETE", path, 0, owner, 204);
		invalid_grant(exchange);
		http("PATCH", path, obj("scope", j_text("todos:read")), owner, 404);
		count_is(grants(session), 0);
		finish_case();
	}
	if begin_case("permissions / an administrator's API key and MCP bearer cannot inherit a browser session on account or administration routes") {
		seeded(0);
		let scopes = join_strings(expected_scopes(expected_groups()), " ");
		connect_mcp(scopes);
		let key = text_at(create("/api/auth/api-keys", obj("name", j_text("Automation"))), "key");
		// Include the valid admin cookie alongside each explicit credential.
		let auth = merge(cookie_header(cookie), bearer(key));
		let oauth = merge(cookie_header(cookie), bearer(mcp_token));
		http("GET", "/api/products", 0, auth, 200);
		ping(key, 401);
		let section = j_first(j_split(
			"users jobs external-integrations import-schedules update auth/connections auth/api-keys auth/passkeys",
			32
		));
		while section {
			let path = m_cat("/api/", j_value(section));
			get(path);
			http("GET", path, 0, auth, 403);
			http("GET", path, 0, oauth, 401);
			section = j_next(section);
		}
		section = j_first(j_split("users users/1/invite auth/password auth/api-keys auth/passkeys/options", 32));
		while section {
			http("POST", m_cat("/api/", j_value(section)), j_object(), auth, 403);
			section = j_next(section);
		}
		equal(project_values(grants(cookie), "scope"), one(j_text(scopes)));
		finish_case();
	}
	return 0;
}
