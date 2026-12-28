import "views.flex";

global fido = 0;
global challenges = 0;

fn init_passkeys() {
	fido = auth_passkeys_init();
	if !fido { return 0; }
	challenges = auth_challenges(512);
	return !!challenges;
}

fn rp_id() {
	if public_host { return public_host; }
	if starts(web_host, "localhost:") { return "localhost"; }
	return "127.0.0.1";
}

fn take_challenge(key) {
	return auth_challenge_take(challenges, local_origin(), key, wall_ms());
}

fn new_challenge(key) {
	return auth_challenge_issue(challenges, local_origin(), key, wall_ms(), 300000);
}

fn login_options() {
	if !fido { return fail(503, "Passkeys require libfido2."); }
	let id = token();
	let out = j_object();
	j_add(out, "challenge_id", j_text(id));
	let options = j_add(out, "options", j_object());
	j_add(options, "challenge", j_text(new_challenge(m_cat("login/", id))));
	j_add(options, "rpId", j_text(rp_id()));
	j_add(options, "userVerification", j_text("preferred"));
	j_add(options, "timeout", j_number(60000));
	return out;
}

fn registration_options(user, challenge_key) {
	if !fido { return fail(503, "Passkeys require libfido2."); }
	let options = j_parse("{\"attestation\":\"none\",\"timeout\":60000,\"pubKeyCredParams\":[{\"type\":\"public-key\",\"alg\":-7},{\"type\":\"public-key\",\"alg\":-257},{\"type\":\"public-key\",\"alg\":-8}],\"authenticatorSelection\":{\"residentKey\":\"required\",\"requireResidentKey\":true,\"userVerification\":\"preferred\"}}");
	j_add(options, "challenge", j_text(new_challenge(challenge_key)));
	let rp = j_add(options, "rp", j_object());
	j_add(rp, "id", j_text(rp_id()));
	j_add(rp, "name", j_text("Pupler"));
	let account = j_add(options, "user", j_object());
	let id = field(user, "id");
	let name = field(user, "username");
	if !m_len(name) { name = field(user, "name"); }
	j_add(account, "id", j_text(enc_base64url(id, m_len(id))));
	j_add(account, "name", j_text(name));
	j_add(account, "displayName", j_text(field(user, "name")));
	let exclude = j_add(options, "excludeCredentials", j_array());
	let keys = scan("passkeys");
	let i = 0;
	while i < count(keys) {
		let row = at(keys, i);
		if word(row, 1) == ident(user) {
			let item = j_add(exclude, 0, j_object());
			j_add(item, "id", j_text(word(row, 2)));
			j_add(item, "type", j_text("public-key"));
		}
		i = i + 1;
	}
	return options;
}

fn expected_challenge(key) {
	if !fido { return fail(503, "Passkeys require libfido2."); }
	let expected = take_challenge(key);
	if !expected { return fail(400, "Passkey challenge missing or expired."); }
	return expected;
}

fn client_data(credential, expected, kind) {
	if !expected { return 0; }
	let error = m_take(8);
	let bytes = auth_passkey_client(credential, expected, kind, local_origin(), error);
	if bytes { return bytes; }
	if load64(error) == 1 { return field_error("credential"); }
	if load64(error) == 2 { return field_error("clientDataJSON"); }
	if load64(error) == 4 { return denied(); }
	if m_eq(kind, "webauthn.get") { return fail(401, "Passkey verification failed."); }
	return fail(400, "Unexpected passkey challenge or origin.");
}

fn passkey_info(row) {
	let out = project_fields(row, "id created_at last_used_at");
	set_default(out, "last_used_at", nothing());
	let methods = j_parse(j_string(row, "transports"));
	if j_kind(methods) != 3 { methods = j_array(); }
	j_add(out, "transports", methods);
	return out;
}

fn enroll(user, key, body) {
	let credential = j_get(body, "response");
	if !client_data(credential, expected_challenge(key), "webauthn.create") { return 0; }
	let response = j_get(credential, "response");
	let id = j_string(credential, "id");
	let encoded = j_string(response, "attestationObject");
	if !m_len(encoded) { return field_error("attestationObject"); }
	let row = auth_passkey_enroll(rp_id(), id, encoded);
	if !row { return fail(400, "Passkey registration failed."); }
	if by_value("passkeys", "credential_id", id, 1) { return fail(409, "Passkey already registered."); }
	let transports = j_get(response, "transports");
	if transports {
		if j_kind(transports) != 3 || array_len(transports) > 12 { return field_error("transports"); }
		let t = first(transports);
		while t {
			if j_kind(t) != 2 || m_len(j_value(t)) > 32 { return field_error("transports"); }
			t = next(t);
		}
		j_add(row, "transports", j_text(j_encode(transports)));
	}
	j_add(row, "user_id", j_number(ident(user)));
	if !save("passkeys", 0, row) { return 0; }
	status = 201;
	return passkey_info(row);
}

fn passkey_login(body) {
	let credential = j_get(body, "response");
	let expected = expected_challenge(m_cat("login/", j_string(body, "challenge_id")));
	if !expected { return 0; }
	let raw = by_value("passkeys", "credential_id", j_string(credential, "id"), 1);
	if !raw { return fail(401, "Unknown passkey."); }
	let client = client_data(credential, expected, "webauthn.get");
	if !client { return 0; }
	let row = record("passkeys", raw);
	let user = field(row, "user_id");
	let counter = auth_passkey_verify(rp_id(), field(row, "public_key"), enc_base64url(user, m_len(user)), j_integer(row, "counter"), client, j_get(credential, "response"));
	if counter < 0 { return fail(401, "Passkey verification failed."); }
	put(row, "counter", j_number(counter));
	put(row, "last_used_at", j_text(now_iso()));
	if !save("passkeys", raw, row) { return 0; }
	return sign_in_using(get("users", j_integer(row, "user_id")), ident(row));
}

fn create_invite(id) {
	if !admin_session() { return denied(); }
	if !get("users", id) { return missing(); }
	if !fido { return fail(503, "Passkeys require libfido2."); }
	if !dependents("user_invites", "user_id", id, "delete") { return 0; }
	let secret = token();
	let expires = iso(wall_ms() + 604800000);
	let row = j_object();
	j_add(row, "user_id", j_number(id));
	j_add(row, "token_hash", j_text(digest(secret)));
	j_add(row, "expires_at", j_text(expires));
	if !save("user_invites", 0, row) { return 0; }
	let result = j_object();
	j_add(result, "url", j_text(m_cat(browser_origin(), m_cat("/invite/", secret))));
	j_add(result, "expires_at", j_text(expires));
	status = 201;
	return result;
}

fn invitation(secret, action, method, body) {
	if m_len(secret) != 43 { return missing(); }
	let hash = digest(secret);
	let raw = by_value("user_invites", "token_hash", hash, 1);
	if !raw || !auth_live(wall_ms(), timestamp(word(raw, 3))) { return missing(); }
	let user = get("users", word(raw, 1));
	if !user { return missing(); }
	let key = m_cat("invite/", hash);
	if !action && m_eq(method, "GET") {
		let out = j_object();
		j_add(out, "user", project_fields(user, "name username"));
		j_add(out, "expires_at", j_text(word(raw, 3)));
		return out;
	}
	if !m_eq(method, "POST") { return method_error(); }
	if m_eq(action, "options") { return registration_options(user, key); }
	if m_eq(action, "verify") {
		let passkey = enroll(user, key, body);
		if !passkey || !remove_row("user_invites", raw) { return 0; }
		status = 200;
		return sign_in_using(user, ident(passkey));
	}
	return missing();
}

fn manage_passkeys(id, target, method, body) {
	if !auth_passkeys(user_id(), id, session, api_key, admin(), m_eq(method, "POST")) { return denied(); }
	let user = get("users", id);
	if !user { return missing(); }
	if m_eq(method, "POST") && user_id() == id {
		let key = m_cat("enroll/", field(session, "token_hash"));
		if !target { return enroll(user, key, body); }
		if m_eq(target, "options") { return registration_options(user, key); }
	}
	let list = j_array();
	let raw = 0;
	let rows = scan("passkeys");
	let i = 0;
	while i < count(rows) {
		let item = at(rows, i);
		if word(item, 1) == id {
			if target && word(item, 0) == m_number(target) { raw = item; }
			j_add(list, 0, passkey_info(record("passkeys", item)));
		}
		i = i + 1;
	}
	if !target && m_eq(method, "GET") { return list; }
	if !target || !m_eq(method, "DELETE") { return method_error(); }
	if !raw { return missing(); }
	if id == user_id() && !m_len(field(user, "password_hash")) && array_len(list) == 1 { return fail(409, "Add a password or another passkey first."); }
	if !dependents("user_sessions", "passkey_id", word(raw, 0), "delete") || !remove_row("passkeys", raw) { return 0; }
	status = 204;
	return nothing();
}
