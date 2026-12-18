import "store.flex";
import "limits.flex";

global sodium = 0;
global viewer = 0;
global session = 0;
global api_key = 0;
global cookie_header = 0;
global csrf_seed = 0;
global csrf = 0;
global dummy_hash = 0;

fn sodium_fn(name) {
	let f = ffi_symbol(sodium, name);
	m_assert(f, "Missing libsodium function");
	return f;
}

fn token() {
	let bytes = m_take(32);
	let text = m_take(44);
	ffi_call(sodium_fn("randombytes_buf"), bytes, 32, 0, 0, 0, 0);
	m_assert(ffi_call(sodium_fn("sodium_bin2base64"), text, 44, bytes, 32, 7, 0) == text, "Cannot encode token");
	return text;
}

fn sha256(data, n) {
	let bytes = m_take(32);
	let digest = m_take(65);
	m_assert(!ffi_call_i32(sodium_fn("crypto_hash_sha256"), bytes, data, n, 0, 0, 0), "Cannot hash token");
	return ffi_call(sodium_fn("sodium_bin2hex"), digest, 65, bytes, 32, 0, 0);
}

fn digest(text) { return sha256(text, m_len(text)); }

fn secure_equal(a, b) {
	return a && b && m_len(a) == m_len(b) && !ffi_call_i32(sodium_fn("sodium_memcmp"), a, b, m_len(a), 0, 0, 0);
}

fn password_hash(password, minimum) {
	if m_len(password) > 1024 || utf8_length(password) < minimum || !m_len(trim(password)) {
		return fail(400, m_cat("Use a nonblank password with at least ", m_cat(m_int(minimum), " characters and at most 1024 bytes.")));
	}
	let out = m_take(128);
	if ffi_call_i32(sodium_fn("crypto_pwhash_str"), out, password, m_len(password), 2, 67108864, 0) {
		return fail(500, "Password hashing unavailable.");
	}
	return out;
}

fn password_matches(user, password) {
	let hash = j_string(user, "password_hash");
	if !m_len(hash) { hash = dummy_hash; }
	if m_len(password) > 1024 { return 0; }
	let ok = !ffi_call_i32(sodium_fn("crypto_pwhash_str_verify"), hash, password, m_len(password), 0, 0, 0);
	return ok && hash != dummy_hash;
}

fn init_auth() {
	sodium = ffi_open("libsodium.so");
	if !sodium { sodium = ffi_open("libsodium.so.26"); }
	if !sodium { sodium = ffi_open("libsodium.so.23"); }
	m_assert(sodium && ffi_call_i32(sodium_fn("sodium_init"), 0, 0, 0, 0, 0, 0) >= 0, "libsodium is required");
	csrf_seed = token();
	dummy_hash = password_hash(token(), 8);
	m_assert(dummy_hash, "Cannot initialize password hashing");
	return 1;
}

fn user_id() { return ident(viewer); }
fn admin() { return truth(viewer, "is_admin"); }
fn missing() { return fail(404, "Resource not found."); }
fn denied() { return fail(403, "Permission denied."); }

fn session_cookie(value, age) {
	let attributes = "; Path=/; HttpOnly; SameSite=Strict; Max-Age=";
	if starts(public_origin, "https://") { attributes = m_cat("; Secure", attributes); }
	return m_cat("Set-Cookie: pupler_flex_session=", m_cat(value, m_cat(attributes, m_cat(age, "\r\n"))));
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

fn cookie_value(cookies, prefix) {
	let cookie = first(split(cookies, 59));
	while cookie {
		let value = trim(j_value(cookie));
		if starts(value, prefix) { return value + m_len(prefix); }
		cookie = next(cookie);
	}
	return "";
}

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
	if authorization {
		if starts(authorization, "Bearer pupler_") && m_len(authorization) == 57 {
			api_key = find_text("user_api_keys", "key_hash", digest(authorization + 7));
			if api_key && note_activity("user_api_keys", api_key, "last_used_at") { viewer = get("users", j_integer(api_key, "user_id")); }
		}
		return viewer;
	}
	let value = cookie_value(cookies, "pupler_flex_session=");
	if m_len(value) != 43 { return 0; }
	let row = find_text("user_sessions", "token_hash", digest(value));
	if row && timestamp(j_string(row, "expires_at")) > wall_ms() {
		if !note_activity("user_sessions", row, "last_seen_at") { return 0; }
		session = row;
		viewer = get("users", j_integer(row, "user_id"));
		csrf = digest(m_cat(csrf_seed, value));
	}
	return viewer;
}

fn sign_in(user) { return sign_in_using(user, 0); }

fn sign_in_using(user, passkey_id) {
	let value = token();
	let row = j_object();
	let expires = iso(wall_ms() + 2592000000);
	put(row, "user_id", j_number(ident(user)));
	if passkey_id { put(row, "passkey_id", j_number(passkey_id)); }
	put(row, "token_hash", j_text(digest(value)));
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
	if !rate || load64(rate + 8) >= 12 { return fail(429, "Too many sign-in attempts. Try again in a minute."); }
	let username = trim(j_string(body, "username"));
	let user = find_text("users", "username", username);
	if !password_matches(user, j_string(body, "password")) || !m_len(username) {
		store64(rate + 8, load64(rate + 8) + 1);
		return fail(401, "Invalid username or password.");
	}
	store64(rate + 8, 0);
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
	if api_key { return denied(); }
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
	if api_key { return denied(); }
	let name = trim(j_string(body, "name"));
	if !m_len(name) || m_len(name) > 100 { return fail(400, "Name must be 1 to 100 characters."); }
	let secret = m_cat("pupler_", token());
	let row = j_object();
	put(row, "user_id", j_number(user_id()));
	put(row, "name", j_text(name));
	put(row, "key_hash", j_text(digest(secret)));
	put(row, "prefix", j_text(m_slice(secret, 15)));
	if !save("user_api_keys", 0, row) { return 0; }
	let result = project_fields(row, "id name prefix created_at");
	j_add(result, "last_used_at", nothing());
	j_add(result, "key", j_text(secret));
	status = 201;
	return result;
}
