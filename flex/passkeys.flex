import "views.flex";

global fido = 0;
global challenges = 0;
global challenge_pos = 0;

fn fido_fn(name) {
	let f = ffi_symbol(fido, name);
	m_assert(f, "Missing libfido2 function");
	return f;
}

fn init_passkeys() {
	fido = ffi_open("libfido2.so.1");
	if !fido || !ffi_symbol(fido, "fido_cred_set_attobj") || !ffi_symbol(fido, "cbor_load") {
		fido = 0;
		return 0;
	}
	ffi_call(fido_fn("fido_init"), 0, 0, 0, 0, 0, 0);
	challenges = m_take(512 * 120);
	let i = 0;
	while i < 512 { store64(challenges + i * 120, 0); i = i + 1; }
	return 1;
}

fn rp_id() {
	if public_host { return public_host; }
	if starts(web_host, "localhost:") { return "localhost"; }
	return "127.0.0.1";
}

// The most recent enrollment challenge is bound to the session or invitation.
// Consume challenges even on failure. Rotation caps untrusted login requests.
fn take_challenge(key) {
	let hash = digest(m_cat(local_origin(), m_cat("/", key)));
	let i = 0;
	while i < 512 {
		let slot = challenges + i * 120;
		if load64(slot) && secure_equal(slot + 8, hash) {
			let expires = load64(slot);
			store64(slot, 0);
			if expires > wall_ms() { return m_slice(slot + 73, 43); }
			return 0;
		}
		i = i + 1;
	}
	return 0;
}

fn new_challenge(key) {
	take_challenge(key);
	let slot = challenges + challenge_pos * 120;
	challenge_pos = (challenge_pos + 1) % 512;
	let challenge = token();
	store64(slot, wall_ms() + 300000);
	m_copy(slot + 8, digest(m_cat(local_origin(), m_cat("/", key))), 65);
	m_copy(slot + 73, challenge, 44);
	return challenge;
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
	j_add(account, "id", j_text(base64_url(id, m_len(id))));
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
	let id = j_string(credential, "id");
	if !m_eq(j_string(credential, "type"), "public-key") || !m_len(id) || m_len(id) > 1366 || !m_eq(id, j_string(credential, "rawId")) || !decode_url(id) {
		return field_error("credential");
	}
	let response = j_get(credential, "response");
	let encoded = j_string(response, "clientDataJSON");
	let bytes = decode_url(encoded);
	if !bytes || decoded_size(encoded) != m_len(bytes) || !m_utf8(bytes) { return field_error("clientDataJSON"); }
	let client = j_parse(bytes);
	if !m_eq(j_string(client, "type"), kind) || !secure_equal(j_string(client, "challenge"), expected) || !m_eq(j_string(client, "origin"), local_origin()) {
		return fail(400, "Unexpected passkey challenge or origin.");
	}
	let cross = j_get(client, "crossOrigin");
	if cross && (j_kind(cross) != 5 || j_value(cross)) { return denied(); }
	return bytes;
}

fn fido_free(name, ptr) {
	let out = m_take(8);
	store64(out, ptr);
	ffi_call(fido_fn(name), out, 0, 0, 0, 0, 0);
	return 0;
}

fn rp_matches(raw) {
	let hash = m_take(32);
	let domain = rp_id();
	if ffi_call_i32(sodium_fn("crypto_hash_sha256"), hash, domain, m_len(domain), 0, 0, 0) { return 0; }
	return !ffi_call_i32(sodium_fn("sodium_memcmp"), raw, hash, 32, 0, 0, 0);
}

fn key_size(alg) {
	if alg == -257 { return 259; }
	if alg == -8 { return 32; }
	return 64;
}

fn credential_details(cred, data, n, id, alg) {
	// Request anonymous attestation. libfido2 parses the
	// authenticator data and COSE key. Keep the COSE bytes for Bun imports.
	if ffi_call_i32(fido_fn("fido_cred_set_type"), cred, alg, 0, 0, 0, 0) { return 0; }
	if ffi_call_i32(fido_fn("fido_cred_set_attobj"), cred, data, n, 0, 0, 0) { return 0; }
	if !m_eq(ffi_call(fido_fn("fido_cred_fmt"), cred, 0, 0, 0, 0, 0), "none") { return 0; }
	if ffi_call(fido_fn("fido_cred_pubkey_len"), cred, 0, 0, 0, 0, 0) != key_size(alg) { return 0; }
	let raw = ffi_call(fido_fn("fido_cred_authdata_raw_ptr"), cred, 0, 0, 0, 0, 0);
	let size = ffi_call(fido_fn("fido_cred_authdata_raw_len"), cred, 0, 0, 0, 0, 0);
	let id_size = ffi_call(fido_fn("fido_cred_id_len"), cred, 0, 0, 0, 0, 0);
	if !raw || size <= 55 + id_size || id_size != decoded_size(id) || !rp_matches(raw) { return 0; }
	let flags = load8(raw + 32);
	if (flags & 65) != 65 || ((flags & 16) && !(flags & 8)) { return 0; }
	if !secure_equal(base64_url(raw + 55, id_size), id) { return 0; }
	let cose = raw + 55 + id_size;
	let left = size - 55 - id_size;
	let info = m_take(24);
	let map = ffi_call(fido_fn("cbor_load"), cose, left, info, 0, 0, 0);
	if !map { return 0; }
	let used = load64(info + 16);
	fido_free("cbor_decref", map);
	if !used || used > left || used > 4096 || (used != left && !(flags & 128)) { return 0; }
	let row = j_object();
	j_add(row, "credential_id", j_text(id));
	j_add(row, "public_key", j_text(base64_url(cose, used)));
	j_add(row, "counter", j_number(ffi_call(fido_fn("fido_cred_sigcount"), cred, 0, 0, 0, 0, 0) & 0xffffffff));
	return row;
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
	let bytes = decode_url(encoded);
	if !bytes || !m_len(encoded) { return field_error("attestationObject"); }
	let row = 0;
	let alg = -7;
	while !row && alg {
		let cred = ffi_call(fido_fn("fido_cred_new"), 0, 0, 0, 0, 0, 0);
		if !cred { return fail(500, "Could not initialize passkey."); }
		row = credential_details(cred, bytes, decoded_size(encoded), id, alg);
		fido_free("fido_cred_free", cred);
		if alg == -7 { alg = -8; }
		else if alg == -8 { alg = -257; }
		else { alg = 0; }
	}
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

// Decode stored WebAuthn COSE keys through libfido2's attested-credential
// parser. The synthetic header only wraps a previously registered public key.
// The assertion itself always uses the authenticator's signed, unmodified bytes.
fn read_public_key(cred, encoded, alg) {
	let size = decoded_size(encoded);
	let cose = decode_url(encoded);
	if !cose || !size || size > 4096 { return 0; }
	let raw = m_take(56 + size);
	let i = 0;
	while i < 56 { store8(raw + i, 0); i = i + 1; }
	store8(raw + 32, 65);
	store8(raw + 54, 1);
	m_copy(raw + 56, cose, size);
	if ffi_call_i32(fido_fn("fido_cred_set_type"), cred, alg, 0, 0, 0, 0) { return 0; }
	if ffi_call_i32(fido_fn("fido_cred_set_authdata_raw"), cred, raw, 56 + size, 0, 0, 0) { return 0; }
	let ptr = ffi_call(fido_fn("fido_cred_pubkey_ptr"), cred, 0, 0, 0, 0, 0);
	let len = ffi_call(fido_fn("fido_cred_pubkey_len"), cred, 0, 0, 0, 0, 0);
	if !ptr || len != key_size(alg) { return 0; }
	let prefix = "es256_pk_";
	if alg == -8 { prefix = "eddsa_pk_"; }
	if alg == -257 { prefix = "rs256_pk_"; }
	let key = ffi_call(fido_fn(m_cat(prefix, "new")), 0, 0, 0, 0, 0, 0);
	if !key { return 0; }
	if ffi_call_i32(fido_fn(m_cat(prefix, "from_ptr")), key, ptr, len, 0, 0, 0) {
		fido_free(m_cat(prefix, "free"), key);
		return 0;
	}
	return key;
}

fn verify_signature(assertion, encoded) {
	let alg = -7;
	while alg {
		let cred = ffi_call(fido_fn("fido_cred_new"), 0, 0, 0, 0, 0, 0);
		if !cred { return 0; }
		let key = read_public_key(cred, encoded, alg);
		fido_free("fido_cred_free", cred);
		if key {
			let valid = !ffi_call_i32(fido_fn("fido_assert_verify"), assertion, 0, alg, key, 0, 0);
			if alg == -7 { fido_free("es256_pk_free", key); }
			if alg == -8 { fido_free("eddsa_pk_free", key); }
			if alg == -257 { fido_free("rs256_pk_free", key); }
			return valid;
		}
		if alg == -7 { alg = -8; }
		else if alg == -8 { alg = -257; }
		else { alg = 0; }
	}
	return 0;
}

fn check_assertion(assertion, row, client, response) {
	let data = j_string(response, "authenticatorData");
	let signature = j_string(response, "signature");
	let handle = j_string(response, "userHandle");
	let user = field(row, "user_id");
	if m_len(handle) && !secure_equal(handle, base64_url(user, m_len(user))) { return 0; }
	let raw = decode_url(data);
	let sig = decode_url(signature);
	if !raw || decoded_size(data) < 37 || !sig || !decoded_size(signature) { return 0; }
	let flags = load8(raw + 32);
	if !(flags & 1) || (flags & 64) || ((flags & 16) && !(flags & 8)) { return 0; }
	if ffi_call_i32(fido_fn("fido_assert_set_count"), assertion, 1, 0, 0, 0, 0) { return 0; }
	if ffi_call_i32(fido_fn("fido_assert_set_rp"), assertion, rp_id(), 0, 0, 0, 0) { return 0; }
	if ffi_call_i32(fido_fn("fido_assert_set_up"), assertion, 2, 0, 0, 0, 0) { return 0; }
	if ffi_call_i32(fido_fn("fido_assert_set_clientdata"), assertion, client, m_len(client), 0, 0, 0) { return 0; }
	if ffi_call_i32(fido_fn("fido_assert_set_authdata_raw"), assertion, 0, raw, decoded_size(data), 0, 0) { return 0; }
	if ffi_call_i32(fido_fn("fido_assert_set_sig"), assertion, 0, sig, decoded_size(signature), 0, 0) { return 0; }
	if !verify_signature(assertion, field(row, "public_key")) { return 0; }
	let count = ffi_call(fido_fn("fido_assert_sigcount"), assertion, 0, 0, 0, 0, 0) & 0xffffffff;
	let old = j_integer(row, "counter");
	if (count || old) && count <= old { return 0; }
	put(row, "counter", j_number(count));
	put(row, "last_used_at", j_text(now_iso()));
	return 1;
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
	let assertion = ffi_call(fido_fn("fido_assert_new"), 0, 0, 0, 0, 0, 0);
	if !assertion { return fail(500, "Could not initialize passkey."); }
	let valid = check_assertion(assertion, row, client, j_get(credential, "response"));
	fido_free("fido_assert_free", assertion);
	if !valid { return fail(401, "Passkey verification failed."); }
	if !save("passkeys", raw, row) { return 0; }
	return sign_in_using(get("users", j_integer(row, "user_id")), ident(row));
}

fn create_invite(id) {
	if !admin() || api_key { return denied(); }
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
	if !raw || timestamp(word(raw, 3)) <= wall_ms() { return missing(); }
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
	if api_key || (user_id() != id && !admin()) { return denied(); }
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
