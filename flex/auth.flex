import "store.flex";
import "auth";
import "limits.flex";
import "policy.flex";

global viewer = 0;
global session = 0;
global session_name = 0;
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
	session_name = "pupler_flex_session";
	if m_eq(h_getenv("PUPLER_LEGACY_SESSION_COOKIE"), "1") { session_name = "pupler_session"; }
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

fn session_cookie(value, age) {
	let attributes = "; Path=/; HttpOnly; SameSite=Strict; Max-Age=";
	if starts(public_origin, "https://") { attributes = m_cat("; Secure", attributes); }
	return m_cat(m_cat("Set-Cookie: ", m_cat(session_name, "=")), m_cat(value, m_cat(attributes, m_cat(age, "\r\n"))));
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
	let value = auth_cookie(cookies, session_name);
	let source = auth_source(authorization, key, auth_token_valid(value));
	if source == 2 {
		api_key = find_text("user_api_keys", "key_hash", digest(key));
		if api_key && note_activity("user_api_keys", api_key, "last_used_at") { viewer = get("users", j_integer(api_key, "user_id")); }
		return viewer;
	}
	if source != 1 { return 0; }
	let row = find_text("user_sessions", "token_hash", digest(value));
	if row && auth_live(wall_ms(), timestamp(j_string(row, "expires_at"))) {
		if !note_activity("user_sessions", row, "last_seen_at") { return 0; }
		session = row;
		viewer = get("users", j_integer(row, "user_id"));
		csrf = digest(m_cat(csrf_seed, value));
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
	cookie_header = session_cookie(value, "2592000");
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
	if session { remove_row("user_sessions", raw_by_id("user_sessions", ident(session))); }
	cookie_header = session_cookie("", "0");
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
