import "oauth";
import "passkeys.flex";
import "scopes.flex";

global oauth_error = 0;
global oauth_location = 0;
global oauth_consent = 0;
global last_cleanup = 0;
global oauth_changed = 0;
global oauth_window = 0;
global authorizations = 0;
global exchanges = 0;

fn grant_scopes(grant) {
	let user = get("users", j_integer(grant, "user_id"));
	return account_scopes(user, field(grant, "scope"));
}

fn mcp_resource() { return m_cat(local_origin(), "/mcp"); }
fn invalid_oauth(code, description) {
	oauth_error = code;
	return fail(400, description);
}

fn permission_list(input, offered, is_admin) {
	let selection = scope_mask(input);
	if !selection { return invalid_oauth("invalid_scope", "Choose at least one permission."); }
	let allowed = policy_select(scope_mask(offered), selection, is_admin);
	if !allowed { return invalid_oauth("invalid_scope", "Unsupported permission."); }
	return scope_names(input, allowed);
}

fn bad_grant() { return invalid_oauth("invalid_grant", "Invalid, expired or already used credentials."); }
fn bad_consent() { return invalid_oauth("invalid_request", "Connection expired. Start again from your app."); }
fn oauth_redirect(url) { oauth_location = url; return nothing(); }

fn oauth_limit() {
	let now = wall_ms();
	if now - oauth_window >= 60000 {
		oauth_window = now;
		authorizations = 0;
		exchanges = 0;
	}
	if m_eq(web_path, "/oauth/register") {
		let rate = request_rate();
		if !auth_rate_take(rate, 1, 20) { return 0; }
		return 1;
	}
	if m_eq(web_path, "/oauth/authorize") { authorizations = authorizations + 1; return authorizations <= 100; }
	exchanges = exchanges + 1;
	return exchanges <= 300;
}

fn oauth_metadata() {
	if m_eq(web_path, "/.well-known/oauth-authorization-server") {
		return oauth_server_metadata(local_origin(), oauth_scopes());
	}
	if m_eq(web_path, "/.well-known/oauth-protected-resource") || m_eq(web_path, "/.well-known/oauth-protected-resource/mcp") {
		return oauth_resource_metadata(local_origin(), mcp_resource(), oauth_scopes());
	}
	return missing();
}

fn registered_uri(client, uri) {
	return client && oauth_registered_uri(j_parse(j_string(client, "redirect_uris")), uri);
}

fn register_client() {
	if web_length > 16384 { return fail(413, "Client metadata too large."); }
	let input = request_json();
	if !input { return 0; }
	let name = "MCP client";
	if j_get(input, "client_name") { name = trim(j_string(input, "client_name")); }
	let uris = j_get(input, "redirect_uris");
	if !m_len(name) || m_len(name) > 100 || j_kind(uris) != 3 || !first(uris) { return fail(400, "Invalid client metadata."); }
	if j_get(input, "token_endpoint_auth_method") && !m_eq(j_string(input, "token_endpoint_auth_method"), "none") { return fail(400, "Public clients only."); }
	let item = first(uris);
	let n = 0;
	while item {
		n = n + 1;
		if n > 10 || j_kind(item) != 2 || !oauth_valid_callback(j_value(item)) {
			return invalid_oauth("invalid_redirect_uri", "Use an HTTPS or loopback HTTP callback.");
		}
		item = next(item);
	}
	let grants = j_get(input, "grant_types");
	if !grants { grants = split("authorization_code refresh_token", 32); }
	let refresh = oauth_grant_types(grants);
	if refresh < 0 { return fail(400, "Invalid grant types."); }
	let types = j_get(input, "response_types");
	if types && !m_eq(j_encode(types), "[\"code\"]") { return fail(400, "Authorization code required."); }
	let client = j_object();
	let id = token();
	j_add(client, "id", j_text(id));
	j_add(client, "name", j_text(name));
	j_add(client, "redirect_uris", j_text(j_encode(uris)));
	if !save("oauth_clients", 0, client) { return 0; }
	if !flexdb_insert(table("oauth_client_modes"), oauth_client_modes_values(query, id, refresh)) { return db_error(); }
	let out = j_object();
	j_add(out, "client_id", j_text(id));
	j_add(out, "client_name", j_text(name));
	j_add(out, "client_id_issued_at", j_number(wall_ms() / 1000));
	j_add(out, "grant_types", j_parse(j_encode(grants)));
	j_add(out, "response_types", split("code", 32));
	j_add(out, "token_endpoint_auth_method", j_text("none"));
	j_add(out, "redirect_uris", j_parse(j_encode(uris)));
	status = 201;
	return out;
}

fn url_token(value) { return auth_token_valid(value); }

fn oauth_valid(row) { return row && auth_live(wall_ms(), timestamp(j_string(row, "expires_at"))); }

fn oauth_expiry(lifetime) {
	let deadline = auth_deadline(wall_ms(), lifetime);
	if !deadline { return fail(500, "Invalid credential lifetime."); }
	return iso(deadline);
}

fn authorization_phase(row) {
	return oauth_phase(oauth_valid(row), truth(row, "consumed"), m_len(field(row, "code_hash")), m_eq(field(row, "resource"), mcp_resource()));
}

fn expire_oauth(name, index) {
	let rows = scan(name);
	let now = now_iso();
	let i = 0;
	while i < count(rows) {
		let row = at(rows, i);
		if compare(word(row, index), now) <= 0 { remove_row(name, row); }
		i = i + 1;
	}
	return !problem;
}


fn cleanup_tick() {
	let now = m_now();
	if last_cleanup && now - last_cleanup < 60000 { return 0; }
	last_cleanup = now;
	if db_start(1) {
		discard_uploads(0);
		expire_oauth("oauth_authorizations", 7);
		expire_oauth("oauth_tokens", 3);
		expire_oauth("user_invites", 3);
		expire_oauth("user_sessions", 3);
	}
	return db_end();
}

fn erase_grant_records(name, id) {
	let rows = scan(name);
	let index = flexdb_column_index(table(name), "grant_id");
	let i = 0;
	while i < count(rows) && !problem {
		let row = at(rows, i);
		if m_eq(word(row, index), id) { remove_row(name, row); }
		i = i + 1;
	}
	return !problem;
}

fn erase_user_grants(user) {
	let rows = scan("oauth_grants");
	let i = 0;
	while i < count(rows) && !problem {
		let grant = at(rows, i);
		if word(grant, 2) == user {
			let id = word(grant, 0);
			discard_uploads(id);
			erase_grant_records("oauth_tokens", id);
			erase_grant_records("mcp_imports", id);
			remove_row("oauth_grants", grant);
		}
		i = i + 1;
	}
	return !problem;
}

fn begin_authorization() {
	let client = find_text("oauth_clients", "id", web_get("client_id"));
	let uri = web_get("redirect_uri");
	let registered = registered_uri(client, uri);
	let local = m_eq(web_get("resource"), mcp_resource());
	if !oauth_start(registered, m_eq(web_get("response_type"), "code"), m_eq(web_get("code_challenge_method"), "S256"),
		url_token(web_get("code_challenge")), local) {
		if !registered { return fail(400, "Unknown client or callback URL."); }
		if !local { return invalid_oauth("invalid_target", "Resource must be this server's MCP URL."); }
		return fail(400, "Authorization code with PKCE S256 is required.");
	}
	if m_len(web_get("state")) > 2048 { return fail(400, "State is too long."); }
	let scopes = oauth_scopes();
	// A client can request team permissions before sign-in. Consent checks the
	// actual user's role both when showing and when submitting the request.
	if web_has("scope") { scopes = permission_list(web_get("scope"), oauth_scopes(), 1); }
	if !scopes || !expire_oauth("oauth_authorizations", 7) { return 0; }
	let id = token();
	let row = j_object();
	j_add(row, "id", j_text(id));
	j_add(row, "client_id", j_text(field(client, "id")));
	j_add(row, "redirect_uri", j_text(uri));
	j_add(row, "resource", j_text(mcp_resource()));
	j_add(row, "scope", j_text(scopes));
	j_add(row, "state", j_text(web_get("state")));
	j_add(row, "challenge", j_text(web_get("code_challenge")));
	j_add(row, "expires_at", j_text(oauth_expiry(600000)));
	j_add(row, "consumed", boolean(0));
	if !save("oauth_authorizations", 0, row) { return 0; }
	return oauth_redirect(m_cat("/oauth/authorize?request=", id));
}

fn authorize() {
	let id = web_get("request");
	if !m_len(id) { return begin_authorization(); }
	let raw = by_value("oauth_authorizations", "id", id, 1);
	let row = record("oauth_authorizations", raw);
	if !url_token(id) || authorization_phase(row) != 1 { return bad_consent(); }
	if !browser_session() { return oauth_redirect(m_cat("/login?connect=", id)); }
	let available = account_scopes(viewer, field(row, "scope"));
	if !m_len(available) { return invalid_oauth("invalid_scope", "This account cannot grant the requested permissions."); }
	let client = find_text("oauth_clients", "id", field(row, "client_id"));
	if !registered_uri(client, field(row, "redirect_uri")) { return bad_consent(); }
	let secret = token();
	put(row, "user_id", j_number(user_id()));
	put(row, "session_hash", j_text(field(session, "token_hash")));
	put(row, "csrf_hash", j_text(digest(secret)));
	if !save("oauth_authorizations", raw, row) { return 0; }
	let consent = project_fields(row, "redirect_uri");
	j_add(consent, "scope", j_text(available));
	j_add(consent, "request", j_text(id));
	j_add(consent, "csrf", j_text(secret));
	j_add(consent, "client_name", j_text(field(client, "name")));
	oauth_consent = !m_eq(web_accept, "application/json");
	return consent;
}

fn oauth_callback(row, code) {
	let url = oauth_callback_url(field(row, "redirect_uri"), code, field(row, "state"), local_origin());
	if !url { return bad_consent(); }
	return oauth_redirect(url);
}

// Consent checkboxes repeat "scope". All other parameters must be unique.
fn approval_form() {
	let maximum = 3 + array_len(split(oauth_scopes(), 32));
	let row = j_object();
	let i = 0;
	let n = 0;
	while i < web_length {
		let start = i;
		while i < web_length && load8(web_body + i) != 38 { i = i + 1; }
		if n >= maximum || !web_form(web_body + start, i - start) || web_field_count != 1 { return fail(400, "Invalid form."); }
		let name = web_field_name(0);
		let value = web_field_value(0);
		if j_get(row, name) {
			if !m_eq(name, "scope") { return fail(400, "Duplicate form parameter."); }
			value = m_cat(field(row, name), m_cat(" ", value));
		}
		put(row, name, j_text(value));
		n = n + 1;
		i = i + 1;
	}
	return row;
}

fn approval() {
	let same_origin = web_origin && m_eq(web_origin, local_origin());
	if !auth_browser(user_id(), session, api_key, same_origin) {
		if !same_origin { return denied(); }
		return fail(401, "Please sign in again.");
	}
	let form = approval_form();
	if !form { return 0; }
	let raw = by_value("oauth_authorizations", "id", field(form, "request"), 1);
	let row = record("oauth_authorizations", raw);
	let client = find_text("oauth_clients", "id", field(row, "client_id"));
	let bound = oauth_consent_bound(authorization_phase(row), user_id(), j_integer(row, "user_id"),
		secure_equal(field(row, "session_hash"), field(session, "token_hash")), secure_equal(field(row, "csrf_hash"), digest(field(form, "csrf"))),
		registered_uri(client, field(row, "redirect_uri")));
	if !bound { return bad_consent(); }
	let decision = oauth_decision(bound, m_eq(field(form, "decision"), "allow"), m_eq(field(form, "decision"), "deny"));
	put(row, "csrf_hash", nothing());
	if decision == 1 {
		put(row, "consumed", boolean(1));
		if !save("oauth_authorizations", raw, row) { return 0; }
		return oauth_callback(row, 0);
	}
	if decision != 2 { return fail(400, "Choose Allow or Cancel."); }
	let scope = permission_list(field(form, "scope"), account_scopes(viewer, field(row, "scope")), admin());
	if !scope { return 0; }
	let code = token();
	let grant = project_fields(row, "client_id user_id resource");
	j_add(grant, "id", j_text(token()));
	j_add(grant, "scope", j_text(scope));
	if !save("oauth_grants", 0, grant) { return 0; }
	put(row, "code_hash", j_text(digest(code)));
	put(row, "grant_id", j_text(field(grant, "id")));
	put(row, "expires_at", j_text(oauth_expiry(300000)));
	if !save("oauth_authorizations", raw, row) { return 0; }
	oauth_changed = 1;
	return oauth_callback(row, code);
}

fn access_grant(id) {
	let grant = find_text("oauth_grants", "id", id);
	let owner = j_integer(grant, "user_id");
	if !oauth_active_grant(owner, raw_by_id("users", owner), m_eq(field(grant, "resource"), mcp_resource()), m_len(field(grant, "revoked_at"))) { return 0; }
	return grant;
}

fn revoke_grant(grant) {
	let raw = by_value("oauth_grants", "id", field(grant, "id"), 1);
	if !raw { return missing(); }
	put(grant, "revoked_at", j_text(now_iso()));
	if !discard_uploads(field(grant, "id")) { return 0; }
	oauth_changed = 1;
	return save("oauth_grants", raw, grant);
}

fn store_token(grant, credential, kind) {
	let row = j_object();
	j_add(row, "hash", j_text(auth_hash(credential)));
	j_add(row, "grant_id", j_text(field(grant, "id")));
	j_add(row, "kind", j_text(kind));
	j_add(row, "expires_at", j_text(iso(auth_expires(credential))));
	return save("oauth_tokens", 0, row);
}

fn client_can_refresh(id) {
	let registered = by_value("oauth_clients", "id", id, 1);
	let mode = by_value("oauth_client_modes", "client_id", id, 1);
	// Clients predating oauth_client_modes supported rotation.
	return oauth_refresh_allowed(registered, mode, word(mode, 1), 1);
}

fn issue_tokens(grant, previous, allowed) {
	let pair = oauth_issue(wall_ms(), "pmcp_", 900000, "prfr_", 2592000000, allowed, previous, timestamp(field(previous, "expires_at")));
	if !pair && previous { return bad_grant(); }
	if !pair { return fail(500, "Invalid token deadline."); }
	if !expire_oauth("oauth_tokens", 3) { return 0; }
	if !store_token(grant, oauth_access_token(pair), "access") { return 0; }
	let refresh = oauth_refresh_token(pair);
	if refresh && !store_token(grant, refresh, "refresh") { return 0; }
	return oauth_token_response(pair, grant_scopes(grant));
}

fn exchange_tokens() {
	let kind = web_get("grant_type");
	if m_eq(kind, "authorization_code") {
		let raw = by_value("oauth_authorizations", "code_hash", digest(web_get("code")), 1);
		let row = record("oauth_authorizations", raw);
		let grant = access_grant(field(row, "grant_id"));
		let client = web_get("client_id");
		if !oauth_exchange(authorization_phase(row), grant, j_integer(row, "user_id"), j_integer(grant, "user_id"),
			m_eq(field(row, "client_id"), client), m_eq(field(grant, "client_id"), client),
			m_eq(field(row, "redirect_uri"), web_get("redirect_uri")), m_eq(field(row, "resource"), web_get("resource")),
			oauth_verify_pkce(field(row, "challenge"), web_get("code_verifier"))) { return bad_grant(); }
		put(row, "consumed", boolean(1));
		if !save("oauth_authorizations", raw, row) { return 0; }
		return issue_tokens(grant, 0, client_can_refresh(client));
	}
	if m_eq(kind, "refresh_token") {
		let raw = by_value("oauth_tokens", "hash", digest(web_get("refresh_token")), 1);
		let row = record("oauth_tokens", raw);
		let grant = access_grant(field(row, "grant_id"));
		let allowed = client_can_refresh(field(grant, "client_id"));
		let action = oauth_refresh(oauth_valid(row), allowed && m_eq(field(row, "kind"), "refresh"), grant,
			m_eq(field(grant, "client_id"), web_get("client_id")), web_has("resource"),
			m_eq(field(grant, "resource"), web_get("resource")), m_len(field(row, "used_at")));
		if !action { return bad_grant(); }
		if action == -1 {
			// Commit revocation before returning invalid_grant to the caller.
			if !revoke_grant(grant) { return 0; }
			oauth_error = "invalid_grant";
			return 0;
		}
		if web_has("scope") && !permission_list(web_get("scope"), grant_scopes(grant), 1) { return 0; }
		put(row, "used_at", j_text(now_iso()));
		if !save("oauth_tokens", raw, row) { return 0; }
		return issue_tokens(grant, row, allowed);
	}
	return invalid_oauth("unsupported_grant_type", "Use an authorization code or refresh token.");
}

fn oauth_dispatch() {
	if web_origin && !m_eq(web_origin, local_origin()) { return denied(); }
	if starts(web_path, "/.well-known/") {
		if !reading() { return method_error(); }
		return oauth_metadata();
	}
	if !oauth_limit() { return fail(429, "Too many requests. Try again in a minute."); }
	if m_eq(web_path, "/oauth/authorize") && m_eq(web_method, "GET") { return authorize(); }
	if !m_eq(web_method, "POST") { return method_error(); }
	if m_eq(web_path, "/oauth/register") { return register_client(); }
	if !web_form_type(web_type) || web_length > 16384 { return fail(400, "Expected URL-encoded form data."); }
	if m_eq(web_path, "/oauth/authorize") { return approval(); }
	if !web_form(web_body, web_length) { return fail(400, "Invalid form."); }
	if m_eq(web_path, "/oauth/token") { return exchange_tokens(); }
	if m_eq(web_path, "/oauth/revoke") {
		let row = find_text("oauth_tokens", "hash", digest(web_get("token")));
		let grant = access_grant(field(row, "grant_id"));
		if oauth_revoke(grant, m_eq(web_get("client_id"), field(grant, "client_id"))) { revoke_grant(grant); }
		return j_object();
	}
	return missing();
}

fn oauth_request(fd) {
	oauth_error = 0;
	oauth_location = 0;
	oauth_consent = 0;
	oauth_changed = 0;
	let result = oauth_dispatch();
	if oauth_consent && !problem { result = consent_page(result); }
	if db_end() && oauth_changed { web_publish(); }
	if !problem && !result && oauth_error { bad_grant(); }
	if problem {
		let out = j_object();
		if !oauth_error { oauth_error = "invalid_request"; }
		if status == 500 { oauth_error = "server_error"; }
		if status == 429 { oauth_error = "temporarily_unavailable"; }
		j_add(out, "error", j_text(oauth_error));
		j_add(out, "error_description", j_text(problem));
		return json_reply(fd, status, out, "");
	}
	if oauth_location {
		let location = m_cat("Location: ", m_cat(oauth_location, "\r\n"));
		return reply(fd, 303, "text/plain", "", m_cat(cookie_header, location));
	}
	if oauth_consent { return reply(fd, 200, "text/html; charset=utf-8", result, cookie_header); }
	if m_eq(web_path, "/oauth/authorize") { return json_reply(fd, status, result, cookie_header); }
	return json_reply(fd, status, result, "");
}

fn public_connection(row) {
	let client = find_text("oauth_clients", "id", field(row, "client_id"));
	let out = project_fields(row, "id created_at last_used_at");
	j_add(out, "scope", j_text(account_scopes(viewer, field(row, "scope"))));
	j_add(out, "client", project_fields(client, "name"));
	return out;
}

fn connections(method, id, body) {
	let browser = browser_session();
	if !browser { return denied(); }
	if !id && m_eq(method, "GET") {
		let rows = scan("oauth_grants");
		let result = j_array();
		let i = count(rows);
		while i {
			i = i - 1;
			let raw = at(rows, i);
			if policy_connection(browser, user_id(), word(raw, 2), word(raw, 7)) { j_add(result, 0, public_connection(record("oauth_grants", raw))); }
		}
		return result;
	}
	if !id || !contains_word("DELETE PUT PATCH", method) { return method_error(); }
	let raw = by_value("oauth_grants", "id", id, 1);
	let row = record("oauth_grants", raw);
	if !policy_connection(browser, user_id(), j_integer(row, "user_id"), m_len(field(row, "revoked_at"))) { return missing(); }
	if m_eq(method, "DELETE") {
		if !revoke_grant(row) { return 0; }
		status = 204;
		return nothing();
	}
	let scope = permission_list(j_string(body, "scope"), account_scopes(viewer, oauth_scopes()), admin());
	if !scope { return 0; }
	put(row, "scope", j_text(scope));
	if !save("oauth_grants", raw, row) { return 0; }
	return public_connection(row);
}
