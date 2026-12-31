import "store.flex";
import "auth";
import "limits.flex";
import "policy.flex";

global viewer = 0;
global session = 0;
global api_key = 0;
global cookie_header = 0;
global csrf_seed = 0;
global csrf = 0;
global dummy_hash = 0;

fn token() { return auth_token(); }
fn sha256(data, n) { return auth_sha256(data, n); }
fn digest(text) { return auth_digest(text); }
fn secure_equal(a, b) { return auth_secure_equal(a, b); }

fn password_hash(password, minimum) {
	if !auth_password_valid(password, minimum) {
		return fail(400, m_cat("Use a nonblank password with at least ", m_cat(m_int(minimum), " characters and at most 1024 bytes.")));
	}
	let out = auth_password_hash(password, minimum);
	if !out { return fail(500, "Password hashing unavailable."); }
	return out;
}

fn password_matches(user, password) {
	return auth_password_matches(j_string(user, "password_hash"), password, dummy_hash);
}

fn init_auth() {
	m_assert(auth_crypto_init(), "libsodium is required");
	csrf_seed = token();
	dummy_hash = password_hash(token(), 8);
	m_assert(dummy_hash, "Cannot initialize password hashing");
	return 1;
}

fn user_id() { return ident(viewer); }
fn admin() { return truth(viewer, "is_admin"); }
fn browser_session() { return auth_session(user_id(), session, api_key, 0, admin()); }
fn admin_session() { return auth_session(user_id(), session, api_key, 1, admin()); }
fn missing() { return fail(404, "Resource not found."); }
fn denied() { return fail(403, "Permission denied."); }

fn cookie_line(name, value, age) {
	let header = m_cat("Set-Cookie: ", m_cat(name, m_cat("=", value)));
	let attributes = "; Path=/; HttpOnly; SameSite=Strict; Max-Age=";
	if starts(public_origin, "https://") { attributes = m_cat("; Secure", attributes); }
	return m_cat(header, m_cat(attributes, m_cat(m_int(age), "\r\n")));
}

fn cookie_present(cookies, prefix) {
	if !h_has(cookies, prefix) { return 0; }
	let item = first(split(cookies, 59));
	while item {
		if starts(trim(j_value(item)), prefix) { return 1; }
		item = next(item);
	}
	return 0;
}

fn session_cookie(value, age) {
	let header = cookie_line("pupler_session", value, age);
	if !age || cookie_present(web_cookie, "pupler_flex_session=") {
		header = m_cat(header, cookie_line("pupler_flex_session", "", 0));
	}
	return header;
}

// auth_cookie returns "" for absent, empty and duplicate names. Only an
// absent cookie may be ignored when the other name supplies a session.
fn session_token(cookies, name) {
	let value = auth_cookie(cookies, name);
	if auth_token_valid(value) { return value; }
	if cookie_present(cookies, m_cat(name, "=")) { return 0; }
	return "";
}

fn live_session(value, now) {
	if !m_len(value) { return 0; }
	let row = find_text("user_sessions", "token_hash", digest(value));
	if row && auth_live(now, timestamp(j_string(row, "expires_at"))) { return row; }
	return 0;
}

fn project_fields(row, fields) {
	let result = j_object();
	let col = first(row);
	while col {
		if contains_word(fields, key(col)) { j_add(result, key(col), j_new(j_kind(col), j_value(col))); }
		col = next(col);
	}
	return result;
}

fn public_user(row) { return project_fields(row, "id name username email is_admin created_at updated_at"); }

// Record activity on reads as well as writes. Coalesce frequent toolbar
// polls and browser refreshes into a single write per credential per minute.
fn note_activity(name, row, field_name) {
	let previous = j_string(row, field_name);
	if m_len(previous) && wall_ms() - timestamp(previous) < 60000 { return 1; }
	put(row, field_name, j_text(now_iso()));
	return save(name, raw_by_id(name, ident(row)), row);
}

fn authenticate(cookies, authorization) {
	viewer = 0;
	session = 0;
	api_key = 0;
	cookie_header = "";
	csrf = csrf_seed;
	let key = auth_bearer(authorization, "pupler_");
	let value = session_token(cookies, "pupler_session");
	let flex = session_token(cookies, "pupler_flex_session");
	let source = auth_source(authorization, key, value && flex && (m_len(value) || m_len(flex)));
	if source == 2 {
		api_key = find_text("user_api_keys", "key_hash", digest(key));
		if api_key && note_activity("user_api_keys", api_key, "last_used_at") { viewer = get("users", j_integer(api_key, "user_id")); }
		return viewer;
	}
	if source != 1 { return 0; }
	let now = wall_ms();
	let row = live_session(value, now);
	let previous = live_session(flex, now);
	// Browsers that signed in again on v0.2.x can have both names. Never
	// silently switch accounts, even if the cookie order changes.
	if row && previous && j_integer(row, "user_id") != j_integer(previous, "user_id") { return 0; }
	if !row { row = previous; value = flex; }
	if !row || !note_activity("user_sessions", row, "last_seen_at") { return 0; }
	session = row;
	viewer = get("users", j_integer(row, "user_id"));
	csrf = digest(m_cat(csrf_seed, value));
	if viewer && m_len(flex) {
		// Move the same token without renewing the server-side deadline.
		cookie_header = session_cookie(value, (timestamp(j_string(row, "expires_at")) - now) / 1000);
	}
	return viewer;
}

fn sign_in(user) { return sign_in_using(user, 0); }

fn sign_in_using(user, passkey_id) {
	let issued = auth_issue("", wall_ms(), 2592000000);
	if !issued { return fail(500, "Could not issue session."); }
	let value = auth_secret(issued);
	let row = j_object();
	let expires = iso(auth_expires(issued));
	put(row, "user_id", j_number(ident(user)));
	if passkey_id { put(row, "passkey_id", j_number(passkey_id)); }
	put(row, "token_hash", j_text(auth_hash(issued)));
	put(row, "expires_at", j_text(expires));
	put(row, "last_seen_at", j_text(now_iso()));
	if !save("user_sessions", 0, row) { return 0; }
	cookie_header = session_cookie(value, 2592000);
	let result = j_object();
	j_add(result, "user", public_user(user));
	j_add(result, "expires_at", j_text(expires));
	return result;
}

fn login(body) {
	let rate = request_rate();
	if !auth_rate_check(rate, 0, 12) { return fail(429, "Too many sign-in attempts. Try again in a minute."); }
	let username = trim(j_string(body, "username"));
	let user = find_text("users", "username", username);
	if !password_matches(user, j_string(body, "password")) || !m_len(username) {
		auth_rate_take(rate, 0, 12);
		return fail(401, "Invalid username or password.");
	}
	auth_rate_clear(rate, 0);
	return sign_in(user);
}

fn sign_out() {
	if session {
		remove_row("user_sessions", raw_by_id("user_sessions", ident(session)));
		let previous = live_session(auth_cookie(web_cookie, "pupler_flex_session"), wall_ms());
		if previous && j_integer(previous, "user_id") == user_id() {
			remove_row("user_sessions", raw_by_id("user_sessions", ident(previous)));
		}
	}
	cookie_header = session_cookie("", 0);
	status = 204;
	return nothing();
}

fn expire_sessions(id, keep) {
	let rows = scan("user_sessions");
	let i = 0;
	while i < count(rows) {
		let raw = at(rows, i);
		if word(raw, 1) == id && word(raw, 0) != keep { remove_row("user_sessions", raw); }
		i = i + 1;
	}
	return !problem;
}

fn change_password(body) {
	if !browser_session() { return denied(); }
	if !password_matches(viewer, j_string(body, "current_password")) { return fail(401, "Current password is incorrect."); }
	let hash = password_hash(j_string(body, "new_password"), 8);
	if !hash { return 0; }
	put(viewer, "password_hash", j_text(hash));
	save("users", raw_by_id("users", user_id()), viewer);
	expire_sessions(user_id(), ident(session));
	status = 204;
	return nothing();
}

fn issue_key(body) {
	if !browser_session() { return denied(); }
	let name = trim(j_string(body, "name"));
	if !m_len(name) || m_len(name) > 100 { return fail(400, "Name must be 1 to 100 characters."); }
	let issued = auth_issue("pupler_", wall_ms(), 0);
	if !issued { return fail(500, "Could not issue API key."); }
	let secret = auth_secret(issued);
	let row = j_object();
	put(row, "user_id", j_number(user_id()));
	put(row, "name", j_text(name));
	put(row, "key_hash", j_text(auth_hash(issued)));
	put(row, "prefix", j_text(m_slice(secret, 15)));
	if !save("user_api_keys", 0, row) { return 0; }
	let result = project_fields(row, "id name prefix created_at");
	j_add(result, "last_used_at", nothing());
	j_add(result, "key", j_text(secret));
	status = 201;
	return result;
}
