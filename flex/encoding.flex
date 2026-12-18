import "core.flex";

fn base64_url(data, n) {
	let size = (n + 2) / 3 * 4 + 1;
	if size > 8388608 { return fail(413, "Value too large to encode."); }
	let text = m_take(size);
	return ffi_call(sodium_fn("sodium_bin2base64"), text, size, data, n, 7, 0);
}

fn base64_digit(c) {
	if c >= 65 && c <= 90 { return c - 65; }
	if c >= 97 && c <= 122 { return c - 71; }
	if c >= 48 && c <= 57 { return c + 4; }
	if c == 45 { return 62; }
	if c == 95 { return 63; }
	return -1;
}

fn decoded_size(text) { return m_len(text) * 6 / 8; }

// Strict unpadded URL alphabet. The decoded bytes may contain zeroes.
fn decode_url(text) {
	let n = m_len(text);
	if n % 4 == 1 || n > 8388608 { return 0; }
	let raw = m_take(n * 6 / 8 + 1);
	let value = 0;
	let bits = 0;
	let count = 0;
	let i = 0;
	while i < n {
		let k = base64_digit(load8(text + i));
		if k < 0 { return 0; }
		value = (value << 6) | k;
		bits = bits + 6;
		if bits >= 8 {
			bits = bits - 8;
			store8(raw + count, value >> bits);
			count = count + 1;
			value = value & ((1 << bits) - 1);
		}
		i = i + 1;
	}
	if value { return 0; }
	store8(raw + count, 0);
	return raw;
}
