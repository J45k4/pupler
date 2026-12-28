import "mcp.flex";
import "openssl.flex";

// A software authenticator for test-only credentials. OpenSSL generates
// fresh keys and signs the WebAuthn bytes. No Pupler verifier code is used.
fn append_hex(buffer, hex) { return h_append(buffer, h_unhex(hex), m_len(hex) / 2); }
fn octet(buffer, value) {
	let ptr = h_take(1);
	store8(ptr, value);
	return h_append(buffer, ptr, 1);
}
fn encode_buffer(buf) { return j_text(enc_base64url(h_data(buf), h_size(buf))); }
fn digest_bytes(text) { return h_unhex(h_sha_bytes(text, m_len(text))); }
fn append_public(buf, key, field, size) {
	let out = h_take(size);
	let slot = h_take(8);
	if field {
		check(ffi_call_i32(crypto_fn("EVP_PKEY_get_bn_param"), key, field, slot, 0, 0, 0) == 1, "Missing key field");
		let bn = load64(slot);
		check(ffi_call_i32(crypto_fn("BN_bn2binpad"), bn, out, size, 0, 0, 0) == size, "Unexpected public key size");
		ffi_call(crypto_fn("BN_free"), bn, 0, 0, 0, 0, 0);
	} else {
		store64(slot, size);
		check(ffi_call_i32(crypto_fn("EVP_PKEY_get_raw_public_key"), key, out, slot, 0, 0, 0) == 1, "Missing Ed25519 public key");
		check(load64(slot) == size, "Unexpected Ed25519 public key size");
	}
	return h_append(buf, out, size);
}
fn authenticator(algorithm, origin, domain) {
	let generate = crypto_fn("EVP_PKEY_Q_keygen");
	let key = 0;
	let cose = h_buffer();
	// CBOR COSE_Key maps with kty, alg and the public parameters for each
	// of the three combinations supported by Pupler.
	if algorithm == -7 {
		key = ffi_call(generate, 0, 0, "EC", "prime256v1", 0, 0);
		check(key, "P-256 key generation failed");
		append_hex(cose, "a5010203262001215820");
		append_public(cose, key, "qx", 32);
		append_hex(cose, "225820");
		append_public(cose, key, "qy", 32);
	} else if algorithm == -8 {
		key = ffi_call(generate, 0, 0, "ED25519", 0, 0, 0);
		check(key, "Ed25519 key generation failed");
		append_hex(cose, "a4010103272006215820");
		append_public(cose, key, 0, 32);
	} else {
		check(algorithm == -257, "Unexpected passkey algorithm");
		key = ffi_call(generate, 0, 0, "RSA", 2048, 0, 0);
		check(key, "RSA key generation failed");
		append_hex(cose, "a401030339010020590100");
		append_public(cose, key, "n", 256);
		append_hex(cose, "2143");
		append_public(cose, key, "e", 3);
	}
	let credential = pair("id", j_text(enc_base64url(random_bytes(32), 32)), "public", encode_buffer(cose));
	add(credential, "origin", j_text(origin));
	add(credential, "domain", j_text(domain));
	add(credential, "algorithm", j_number(algorithm));
	return add(credential, "signer", j_number(key));
}
fn passkey() { return authenticator(-7, base, "127.0.0.1"); }
fn client_json(device, type, challenge) {
	let data = pair("type", j_text(type), "challenge", challenge);
	add(data, "origin", j_get(device, "origin"));
	add(data, "crossOrigin", j_boolean(0));
	return j_encode(data);
}
fn public_response(device, client, fields) {
	add(fields, "clientDataJSON", j_text(enc_base64url(client, m_len(client))));
	let id = j_get(device, "id");
	let result = pair("id", id, "rawId", id);
	add(result, "type", j_text("public-key"));
	add(result, "clientExtensionResults", j_object());
	add(result, "response", fields);
	return obj("response", result);
}
fn attestation(device, options) {
	let client = client_json(device, "webauthn.create", j_get(options, "challenge"));
	let auth = h_buffer();
	h_append(auth, digest_bytes(text_at(device, "domain")), 32);
	// UP, UV, AT flags, zero counter and AAGUID, then a 32-byte credential ID.
	octet(auth, 69);
	h_append(auth, h_zero(h_take(20), 20), 20);
	append_hex(auth, "0020");
	h_append(auth, enc_base64url_decode(text_at(device, "id")), 32);
	let cose = text_at(device, "public");
	h_append(auth, enc_base64url_decode(cose), enc_base64url_size(cose));
	let data = h_buffer();
	octet(data, 163);
	octet(data, 99);
	h_text(data, "fmt");
	octet(data, 100);
	h_text(data, "none");
	octet(data, 103);
	h_text(data, "attStmt");
	octet(data, 160);
	octet(data, 104);
	h_text(data, "authData");
	let size = h_size(auth);
	if size > 255 {
		octet(data, 89);
		octet(data, size >> 8);
	} else { octet(data, 88); }
	octet(data, size);
	h_append(data, h_data(auth), size);
	let fields = pair("attestationObject", encode_buffer(data), "transports", one(j_text("internal")));
	return public_response(device, client, fields);
}
fn sign_assertion(device, message, valid) {
	let ctx = ffi_call(crypto_fn("EVP_MD_CTX_new"), 0, 0, 0, 0, 0, 0);
	check(ctx, "Cannot create signing context");
	let md = 0;
	if int_at(device, "algorithm") != -8 { md = ffi_call(crypto_fn("EVP_sha256"), 0, 0, 0, 0, 0, 0); }
	let key = int_at(device, "signer");
	check(ffi_call_i32(crypto_fn("EVP_DigestSignInit"), ctx, 0, md, 0, key, 0) == 1, "Cannot initialize signing");
	let data = h_take(512);
	let size = h_take(8);
	store64(size, 512);
	check(ffi_call_i32(crypto_fn("EVP_DigestSign"), ctx, data, size, h_data(message), h_size(message), 0) == 1, "Signing failed");
	ffi_call(crypto_fn("EVP_MD_CTX_free"), ctx, 0, 0, 0, 0, 0);
	if !valid { store8(data, load8(data) ^ 255); }
	return j_text(enc_base64url(data, load64(size)));
}
fn login_options() { return http("POST", "/api/auth/passkey/options", j_object(), anonymous(), 200); }
fn signed_login(device, counter, valid) {
	let options = login_options();
	let client = client_json(device, "webauthn.get", at(options, "options.challenge"));
	let auth = h_buffer();
	h_append(auth, digest_bytes(text_at(device, "domain")), 32);
	octet(auth, 5);
	octet(auth, counter >> 24);
	octet(auth, counter >> 16);
	octet(auth, counter >> 8);
	octet(auth, counter);
	let fields = obj("authenticatorData", encode_buffer(auth));
	h_append(auth, digest_bytes(client), 32);
	add(fields, "signature", sign_assertion(device, auth, valid));
	return add(public_response(device, client, fields), "challenge_id", j_get(options, "challenge_id"));
}
fn verify_login(proof, status) {
	let result = request("POST", "/api/auth/passkey/verify", proof, anonymous());
	require_status(result, status);
	return result;
}
fn key_login(device, counter, status) { return verify_login(signed_login(device, counter, 1), status); }
fn key_options() { return api("POST", "/api/auth/passkeys/options", j_object(), 200); }
fn enroll(device, options, status) { return api("POST", "/api/auth/passkeys", attestation(device, options), status); }
fn invite_person(name, username) {
	return create("/api/users", add(pair("name", j_text(name), "username", j_text(username)), "password", j_text("")));
}
fn invite_path(user) {
	let result = create(indexed("/api/users", user, "/invite"), j_object());
	let url = text_at(result, "url");
	let prefix = h_cat3("http://localhost:", port, "/invite/");
	check(h_starts(url, prefix), "Wrong invitation URL origin");
	let token = url + m_len(prefix);
	check(m_len(token) == 43, "Unexpected invitation token length");
	let i = 0;
	while i < 43 {
		check(enc_base64_value(load8(token + i)) >= 0, "Invalid invitation token character");
		i = i + 1;
	}
	return m_cat("/api/auth/invites/", token);
}
fn invite_options(path) { return http("POST", m_cat(path, "/options"), j_object(), anonymous(), 200); }
fn register_invite(path, device, status) {
	let data = attestation(device, invite_options(path));
	let reply = request("POST", m_cat(path, "/verify"), data, anonymous());
	require_status(reply, status);
	return reply;
}
