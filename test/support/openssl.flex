import "http.flex";

global openssl = 0;
fn crypto_fn(name) {
	if !openssl { openssl = ffi_open("libcrypto.so.3"); }
	check(openssl, "OpenSSL 3 is required");
	let symbol = ffi_symbol(openssl, name);
	check(symbol, h_cat("Missing OpenSSL symbol ", name));
	return symbol;
}
fn standard_base64(bytes) {
	let size = j_first(bytes);
	let n = (size + 2) / 3 * 4;
	let out = h_take(n + 1);
	check(ffi_call_i32(crypto_fn("EVP_EncodeBlock"), out, j_value(bytes), size, 0, 0, 0) == n, "Base64 encoding failed");
	return out;
}
