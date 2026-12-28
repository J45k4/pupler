import "../mcp/server.flex";
import "http.flex";

global openssl = 0;
global encryption_key = 0;

fn crypto_fn(name) {
	let f = ffi_symbol(openssl, name);
	m_assert(f, "Missing OpenSSL function");
	return f;
}

fn standard_base64(data, n) {
	let size = (n + 2) / 3 * 4 + 1;
	if size > 65536 { return fail(400, "Credential too large."); }
	let text = m_take(size);
	return ffi_call(auth_sodium_fn("sodium_bin2base64"), text, size, data, n, 1, 0);
}

fn binary_base64(text, expected) {
	let n = m_len(text);
	if !n || n > 65536 { return 0; }
	let url = m_slice(text, n);
	while n && load8(url + n - 1) == 61 { n = n - 1; }
	if m_len(text) - n > 2 { return 0; }
	store8(url + n, 0);
	let i = 0;
	while i < n {
		let c = load8(url + i);
		if c == 43 { store8(url + i, 45); }
		if c == 47 { store8(url + i, 95); }
		i = i + 1;
	}
	if enc_base64url_size(url) != expected { return 0; }
	return enc_base64url_decode(url);
}

fn init_credentials() {
	openssl = ffi_open("libcrypto.so.3");
	m_assert(openssl, "OpenSSL 3 is required");
	let raw = h_getenv("PUPLER_ENCRYPTION_KEY");
	if raw { encryption_key = binary_base64(raw, 32); }
	return 1;
}

// Same v1 AES-256-GCM envelope as Pupler's legacy service. OpenSSL checks the
// authentication tag before any decrypted JSON can be used as credentials.
fn seal_bytes(input, n, iv, tag, encrypt) {
	if !encryption_key { return fail(500, "Set PUPLER_ENCRYPTION_KEY to a base64-encoded 32-byte key."); }
	let ctx = ffi_call(crypto_fn("EVP_CIPHER_CTX_new"), 0, 0, 0, 0, 0, 0);
	if !ctx { return fail(500, "Cannot create cipher context."); }
	let cipher = ffi_call(crypto_fn("EVP_aes_256_gcm"), 0, 0, 0, 0, 0, 0);
	let out = m_take(n + 32);
	let size = m_take(8);
	store64(size, 0);
	let ok = ffi_call_i32(crypto_fn("EVP_CipherInit_ex"), ctx, cipher, 0, encryption_key, iv, encrypt) == 1;
	if ok { ok = ffi_call_i32(crypto_fn("EVP_CipherUpdate"), ctx, out, size, input, n, 0) == 1 && load64(size) == n; }
	if ok && !encrypt { ok = ffi_call_i32(crypto_fn("EVP_CIPHER_CTX_ctrl"), ctx, 0x11, 16, tag, 0, 0) == 1; }
	if ok { ok = ffi_call_i32(crypto_fn("EVP_CipherFinal_ex"), ctx, out + n, size, 0, 0, 0) == 1 && !load64(size); }
	if ok && encrypt { ok = ffi_call_i32(crypto_fn("EVP_CIPHER_CTX_ctrl"), ctx, 0x10, 16, tag, 0, 0) == 1; }
	ffi_call(crypto_fn("EVP_CIPHER_CTX_free"), ctx, 0, 0, 0, 0, 0);
	if !ok { return fail(500, "Could not authenticate integration credentials."); }
	store8(out + n, 0);
	return out;
}

fn seal_credentials(secret) {
	let iv = m_take(12);
	let tag = m_take(16);
	ffi_call(auth_sodium_fn("randombytes_buf"), iv, 12, 0, 0, 0, 0);
	let data = j_object();
	j_add(data, "api_key", j_text(secret));
	let plain = j_encode(data);
	let n = m_len(plain);
	let bytes = seal_bytes(plain, n, iv, tag, 1);
	if !bytes { return 0; }
	let envelope = j_object();
	j_add(envelope, "version", j_number(1));
	j_add(envelope, "algorithm", j_text("aes-256-gcm"));
	j_add(envelope, "iv", j_text(standard_base64(iv, 12)));
	j_add(envelope, "tag", j_text(standard_base64(tag, 16)));
	j_add(envelope, "ciphertext", j_text(standard_base64(bytes, n)));
	return j_encode(envelope);
}

fn valid_api_secret(secret) {
	let n = m_len(secret);
	if !n || n > 2048 { return 0; }
	let i = 0;
	while i < n {
		if load8(secret + i) <= 32 || load8(secret + i) >= 127 { return 0; }
		i = i + 1;
	}
	return 1;
}

fn open_credentials(row) {
	let envelope = j_parse(field(row, "credentials_encrypted_json"));
	if j_integer(envelope, "version") != 1 || !m_eq(j_string(envelope, "algorithm"), "aes-256-gcm") { return fail(500, "Unsupported credentials format."); }
	let iv = binary_base64(j_string(envelope, "iv"), 12);
	let tag = binary_base64(j_string(envelope, "tag"), 16);
	let cipher = j_string(envelope, "ciphertext");
	let n = m_len(cipher);
	while n && load8(cipher + n - 1) == 61 { n = n - 1; }
	n = n * 6 / 8;
	let data = binary_base64(cipher, n);
	if !data || !iv || !tag { return fail(500, "Invalid encrypted credentials."); }
	let plain = seal_bytes(data, n, iv, tag, 0);
	if !plain { return 0; }
	let secret = j_string(j_parse(plain), "api_key");
	if !valid_api_secret(secret) { return fail(500, "Invalid integration credentials."); }
	return secret;
}
