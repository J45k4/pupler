import "passkeys.flex";

global oauth_error = 0;
global oauth_location = 0;
global oauth_consent = 0;
global last_cleanup = 0;
global oauth_changed = 0;
global oauth_window = 0;
global authorizations = 0;
global exchanges = 0;
fn oauth_scopes() { return "receipts:read receipts:write products:read products:write inventory:read inventory:write shopping_lists:read shopping_lists:write"; }

fn mcp_resource() { return m_cat(local_origin(), "/mcp"); }
fn invalid_oauth(code, description) {
	oauth_error = code;
	return fail(400, description);
}
fn bad_grant() { return invalid_oauth("invalid_grant", "Invalid, expired or already used credentials."); }
fn bad_consent() { return invalid_oauth("invalid_request", "Connection expired. Start again from your app."); }
fn oauth_redirect(url) { oauth_location = url; return nothing(); }

fn query_present(name) {
	let i = 0;
	while i < web_field_count {
		if m_eq(load64(web_fields + i * 16), name) { return 1; }
		i = i + 1;
	}
	return 0;
}

fn oauth_limit() {
	let now = wall_ms();
	if now - oauth_window >= 60000 {
		oauth_window = now;
		authorizations = 0;
		exchanges = 0;
	}
	if m_eq(web_path, "/oauth/register") {
		let rate = request_rate();
		if !rate || load64(rate + 16) >= 20 { return 0; }
		store64(rate + 16, load64(rate + 16) + 1);
		return 1;
	}
	if m_eq(web_path, "/oauth/authorize") { authorizations = authorizations + 1; return authorizations <= 100; }
	exchanges = exchanges + 1;
	return exchanges <= 300;
}

fn oauth_metadata() {
	let out = j_object();
	let origin = local_origin();
	if m_eq(web_path, "/.well-known/oauth-authorization-server") {
		j_add(out, "issuer", j_text(origin));
		j_add(out, "authorization_endpoint", j_text(m_cat(origin, "/oauth/authorize")));
		j_add(out, "registration_endpoint", j_text(m_cat(origin, "/oauth/register")));
		j_add(out, "token_endpoint", j_text(m_cat(origin, "/oauth/token")));
		j_add(out, "revocation_endpoint", j_text(m_cat(origin, "/oauth/revoke")));
		j_add(out, "response_types_supported", split("code", 32));
		j_add(out, "grant_types_supported", split("authorization_code refresh_token", 32));
		j_add(out, "token_endpoint_auth_methods_supported", split("none", 32));
		j_add(out, "revocation_endpoint_auth_methods_supported", split("none", 32));
		j_add(out, "code_challenge_methods_supported", split("S256", 32));
		j_add(out, "authorization_response_iss_parameter_supported", boolean(1));
	} else if m_eq(web_path, "/.well-known/oauth-protected-resource") || m_eq(web_path, "/.well-known/oauth-protected-resource/mcp") {
		j_add(out, "resource", j_text(mcp_resource()));
		j_add(out, "authorization_servers", split(origin, 32));
	} else { return missing(); }
	j_add(out, "scopes_supported", split(oauth_scopes(), 32));
	return out;
}

fn permission_list(input, allowed) {
	let list = first(split(input, 32));
	let result = "";
	while list {
		let scope = j_value(list);
		if m_len(scope) {
			if !contains_word(allowed, scope) { return invalid_oauth("invalid_scope", "Unsupported permission."); }
			if !contains_word(result, scope) {
				if m_len(result) { result = m_cat(result, " "); }
				result = m_cat(result, scope);
			}
		}
		list = next(list);
	}
	if !m_len(result) { return invalid_oauth("invalid_scope", "Choose at least one permission."); }
	return result;
}

// Only registered redirects are ever used. Keep their authority unambiguous,
// reject control bytes and preserve callback parameters other than OAuth's.
fn valid_callback(uri) {
	if m_len(uri) > 2048 { return 0; }
	let http = starts(uri, "http://");
	if !http && !starts(uri, "https://") { return 0; }
	let p = uri + 8 - http;
	let host = p;
	if starts(p, "[::1]") { p = p + 5; }
	else {
		while (base64_digit(load8(p)) >= 0 && load8(p) != 95) || load8(p) == 46 { p = p + 1; }
	}
	if p == host { return 0; }
	let name = m_slice(host, p - host);
	if http && !contains_word("127.0.0.1 localhost [::1]", name) { return 0; }
	if load8(p) == 58 {
		p = p + 1;
		let start = p;
		while load8(p) >= 48 && load8(p) <= 57 { p = p + 1; }
		let port = m_number(m_slice(start, p - start));
		if port < 1 || port > 65535 { return 0; }
	}
	if load8(p) && load8(p) != 47 && load8(p) != 63 { return 0; }
	let params = 0;
	while load8(p) {
		let c = load8(p);
		if c <= 32 || c >= 127 || c == 35 || c == 92 { return 0; }
		if c == 63 && !params { params = p + 1; }
		p = p + 1;
	}
	if params {
		let part = first(split(params, 38));
		while part {
			let key = first(split(j_value(part), 61));
			if !key { return 0; }
			let name = web_decode(j_value(key), m_len(j_value(key)));
			if !name || contains_word("code error iss state", name) { return 0; }
			part = next(part);
		}
	}
	return 1;
}

fn registered_uri(client, uri) {
	if !client || !valid_callback(uri) { return 0; }
	let item = first(j_parse(j_string(client, "redirect_uris")));
	while item {
		if j_kind(item) == 2 && m_eq(j_value(item), uri) { return 1; }
		item = next(item);
	}
	return 0;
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
		if n > 10 || j_kind(item) != 2 || !valid_callback(j_value(item)) {
			return invalid_oauth("invalid_redirect_uri", "Use an HTTPS or loopback HTTP callback.");
		}
		item = next(item);
	}
	let grants = j_get(input, "grant_types");
	if !grants { grants = split("authorization_code refresh_token", 32); }
	if j_kind(grants) != 3 || !first(grants) || next(next(first(grants))) { return fail(400, "Invalid grant types."); }
	let code = 0;
	item = first(grants);
	while item {
		if j_kind(item) != 2 || !contains_word("authorization_code refresh_token", j_value(item)) { return fail(400, "Invalid grant type."); }
		if m_eq(j_value(item), "authorization_code") { code = 1; }
		item = next(item);
	}
	let types = j_get(input, "response_types");
	if !code || (types && !m_eq(j_encode(types), "[\"code\"]")) { return fail(400, "Authorization code required."); }
	let client = j_object();
	let id = token();
	j_add(client, "id", j_text(id));
	j_add(client, "name", j_text(name));
	j_add(client, "redirect_uris", j_text(j_encode(uris)));
	if !save("oauth_clients", 0, client) { return 0; }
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

fn url_token(value) {
	if m_len(value) != 43 { return 0; }
	let i = 0;
	while i < 43 { if base64_digit(load8(value + i)) < 0 { return 0; } i = i + 1; }
	return 1;
}

fn oauth_valid(row) { return row && timestamp(j_string(row, "expires_at")) > wall_ms(); }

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
	if !registered_uri(client, uri) { return fail(400, "Unknown client or callback URL."); }
	if !m_eq(web_get("response_type"), "code") || !m_eq(web_get("code_challenge_method"), "S256") || !url_token(web_get("code_challenge")) {
		return fail(400, "Authorization code with PKCE S256 is required.");
	}
	if !m_eq(web_get("resource"), mcp_resource()) { return invalid_oauth("invalid_target", "Resource must be this server's MCP URL."); }
	if m_len(web_get("state")) > 2048 { return fail(400, "State is too long."); }
	let scopes = oauth_scopes();
	if query_present("scope") { scopes = permission_list(web_get("scope"), oauth_scopes()); }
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
	j_add(row, "expires_at", j_text(iso(wall_ms() + 600000)));
	j_add(row, "consumed", boolean(0));
	if !save("oauth_authorizations", 0, row) { return 0; }
	return oauth_redirect(m_cat("/oauth/authorize?request=", id));
}

fn authorize() {
	let id = web_get("request");
	if !m_len(id) { return begin_authorization(); }
	let raw = by_value("oauth_authorizations", "id", id, 1);
	let row = record("oauth_authorizations", raw);
	if !url_token(id) || !oauth_valid(row) || truth(row, "consumed") || m_len(field(row, "code_hash")) || !m_eq(field(row, "resource"), mcp_resource()) { return bad_consent(); }
	if !viewer || !session { return oauth_redirect(m_cat("/login?connect=", id)); }
	let client = find_text("oauth_clients", "id", field(row, "client_id"));
	if !registered_uri(client, field(row, "redirect_uri")) { return bad_consent(); }
	let secret = token();
	put(row, "user_id", j_number(user_id()));
	put(row, "session_hash", j_text(field(session, "token_hash")));
	put(row, "csrf_hash", j_text(digest(secret)));
	if !save("oauth_authorizations", raw, row) { return 0; }
	let consent = project_fields(row, "redirect_uri scope");
	j_add(consent, "request", j_text(id));
	j_add(consent, "csrf", j_text(secret));
	j_add(consent, "client_name", j_text(field(client, "name")));
	oauth_consent = !m_eq(web_accept, "application/json");
	return consent;
}

fn oauth_callback(row, result) {
	let uri = field(row, "redirect_uri");
	let p = uri;
	while load8(p) && load8(p) != 63 { p = p + 1; }
	let out = m_buffer();
	m_text(out, uri);
	if load8(p) { m_text(out, "&"); } else { m_text(out, "?"); }
	m_text(out, result);
	m_text(out, "&state=");
	m_text(out, url_encode(field(row, "state")));
	m_text(out, "&iss=");
	m_text(out, url_encode(local_origin()));
	return oauth_redirect(m_data(out));
}

// Consent checkboxes repeat "scope". All other parameters must be unique.
fn approval_form() {
	let row = j_object();
	let i = 0;
	let n = 0;
	while i < web_length {
		let start = i;
		while i < web_length && load8(request_bytes + i) != 38 { i = i + 1; }
		if n >= 12 || !web_form(request_bytes + start, i - start) || web_field_count != 1 { return fail(400, "Invalid form."); }
		let name = load64(web_fields);
		let value = load64(web_fields + 8);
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
	if !web_origin || !m_eq(web_origin, local_origin()) { return denied(); }
	if !viewer || !session { return fail(401, "Please sign in again."); }
	let form = approval_form();
	if !form { return 0; }
	let raw = by_value("oauth_authorizations", "id", field(form, "request"), 1);
	let row = record("oauth_authorizations", raw);
	if !oauth_valid(row) || truth(row, "consumed") || m_len(field(row, "code_hash")) || j_integer(row, "user_id") != user_id() ||
		!secure_equal(field(row, "session_hash"), field(session, "token_hash")) || !secure_equal(field(row, "csrf_hash"), digest(field(form, "csrf"))) ||
		!m_eq(field(row, "resource"), mcp_resource()) { return bad_consent(); }
	let client = find_text("oauth_clients", "id", field(row, "client_id"));
	if !registered_uri(client, field(row, "redirect_uri")) { return bad_consent(); }
	put(row, "csrf_hash", nothing());
	if m_eq(field(form, "decision"), "deny") {
		put(row, "consumed", boolean(1));
		if !save("oauth_authorizations", raw, row) { return 0; }
		return oauth_callback(row, "error=access_denied");
	}
	if !m_eq(field(form, "decision"), "allow") { return fail(400, "Choose Allow or Cancel."); }
	let scope = permission_list(field(form, "scope"), field(row, "scope"));
	if !scope { return 0; }
	let code = token();
	let grant = project_fields(row, "client_id user_id resource");
	j_add(grant, "id", j_text(token()));
	j_add(grant, "scope", j_text(scope));
	if !save("oauth_grants", 0, grant) { return 0; }
	put(row, "code_hash", j_text(digest(code)));
	put(row, "grant_id", j_text(field(grant, "id")));
	put(row, "expires_at", j_text(iso(wall_ms() + 300000)));
	if !save("oauth_authorizations", raw, row) { return 0; }
	oauth_changed = 1;
	return oauth_callback(row, m_cat("code=", code));
}

fn access_grant(id) {
	let grant = find_text("oauth_grants", "id", id);
	if !grant || m_len(field(grant, "revoked_at")) || !m_eq(field(grant, "resource"), mcp_resource()) { return 0; }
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

fn store_token(grant, secret, kind, expiry) {
	let row = j_object();
	j_add(row, "hash", j_text(digest(secret)));
	j_add(row, "grant_id", j_text(field(grant, "id")));
	j_add(row, "kind", j_text(kind));
	j_add(row, "expires_at", j_text(expiry));
	return save("oauth_tokens", 0, row);
}

fn issue_tokens(grant, refresh_expiry) {
	let access = m_cat("pmcp_", token());
	let refresh = m_cat("prfr_", token());
	if !expire_oauth("oauth_tokens", 3) { return 0; }
	if !store_token(grant, access, "access", iso(wall_ms() + 900000)) || !store_token(grant, refresh, "refresh", refresh_expiry) { return 0; }
	let out = j_object();
	j_add(out, "access_token", j_text(access));
	j_add(out, "token_type", j_text("Bearer"));
	j_add(out, "expires_in", j_number(900));
	j_add(out, "refresh_token", j_text(refresh));
	j_add(out, "scope", j_text(field(grant, "scope")));
	return out;
}

fn verify_pkce(challenge, verifier) {
	let n = m_len(verifier);
	if n < 43 || n > 128 { return 0; }
	let i = 0;
	while i < n {
		if !unreserved(load8(verifier + i)) { return 0; }
		i = i + 1;
	}
	let bytes = m_take(32);
	if ffi_call_i32(sodium_fn("crypto_hash_sha256"), bytes, verifier, n, 0, 0, 0) { return 0; }
	return secure_equal(challenge, base64_url(bytes, 32));
}

fn exchange_tokens() {
	let kind = web_get("grant_type");
	if m_eq(kind, "authorization_code") {
		let raw = by_value("oauth_authorizations", "code_hash", digest(web_get("code")), 1);
		let row = record("oauth_authorizations", raw);
		if !oauth_valid(row) || truth(row, "consumed") || !m_eq(field(row, "client_id"), web_get("client_id")) ||
			!m_eq(field(row, "redirect_uri"), web_get("redirect_uri")) || !m_eq(field(row, "resource"), web_get("resource")) ||
			!verify_pkce(field(row, "challenge"), web_get("code_verifier")) { return bad_grant(); }
		let grant = access_grant(field(row, "grant_id"));
		if !grant { return bad_grant(); }
		put(row, "consumed", boolean(1));
		if !save("oauth_authorizations", raw, row) { return 0; }
		return issue_tokens(grant, iso(wall_ms() + 2592000000));
	}
	if m_eq(kind, "refresh_token") {
		let raw = by_value("oauth_tokens", "hash", digest(web_get("refresh_token")), 1);
		let row = record("oauth_tokens", raw);
		let grant = access_grant(field(row, "grant_id"));
		if !oauth_valid(row) || !m_eq(field(row, "kind"), "refresh") || !grant || !m_eq(field(grant, "client_id"), web_get("client_id")) ||
			(query_present("resource") && !m_eq(field(grant, "resource"), web_get("resource"))) { return bad_grant(); }
		if m_len(field(row, "used_at")) {
			// Commit revocation before returning invalid_grant to the caller.
			if !revoke_grant(grant) { return 0; }
			oauth_error = "invalid_grant";
			return 0;
		}
		put(row, "used_at", j_text(now_iso()));
		if !save("oauth_tokens", raw, row) { return 0; }
		return issue_tokens(grant, field(row, "expires_at"));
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
	if !web_form(request_bytes, web_length) { return fail(400, "Invalid form."); }
	if m_eq(web_path, "/oauth/token") { return exchange_tokens(); }
	if m_eq(web_path, "/oauth/revoke") {
		let row = find_text("oauth_tokens", "hash", digest(web_get("token")));
		let grant = access_grant(field(row, "grant_id"));
		if grant && m_eq(web_get("client_id"), field(grant, "client_id")) { revoke_grant(grant); }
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
	if oauth_location { return reply(fd, 303, "text/plain", "", m_cat("Location: ", m_cat(oauth_location, "\r\n"))); }
	if oauth_consent { return reply(fd, 200, "text/html; charset=utf-8", result, ""); }
	return json_reply(fd, status, result, "");
}

fn public_connection(row) {
	let client = find_text("oauth_clients", "id", field(row, "client_id"));
	let out = project_fields(row, "id scope created_at last_used_at");
	j_add(out, "client", project_fields(client, "name"));
	return out;
}

fn connections(method, id, body) {
	if !session { return denied(); }
	if !id && m_eq(method, "GET") {
		let rows = scan("oauth_grants");
		let result = j_array();
		let i = count(rows);
		while i {
			i = i - 1;
			let raw = at(rows, i);
			if word(raw, 2) == user_id() && !word(raw, 7) { j_add(result, 0, public_connection(record("oauth_grants", raw))); }
		}
		return result;
	}
	if !id || !contains_word("DELETE PUT PATCH", method) { return method_error(); }
	let raw = by_value("oauth_grants", "id", id, 1);
	let row = record("oauth_grants", raw);
	if !visible("oauth_grants", row) || m_len(field(row, "revoked_at")) { return missing(); }
	if m_eq(method, "DELETE") {
		if !revoke_grant(row) { return 0; }
		status = 204;
		return nothing();
	}
	let scope = permission_list(j_string(body, "scope"), oauth_scopes());
	if !scope { return 0; }
	put(row, "scope", j_text(scope));
	if !save("oauth_grants", raw, row) { return 0; }
	return public_connection(row);
}
