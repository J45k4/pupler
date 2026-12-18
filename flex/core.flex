import "monolith/support.flex";
import "json/tree.flex";

global libc = 0;
global towlower = 0;
global status = 200;
global problem = 0;

fn fail(code, message) {
	if !problem {
		status = code;
		problem = message;
	}
	return 0;
}

fn first(node) { if !node { return 0; } return load64(node + 16); }
fn next(node) { if !node { return 0; } return load64(node + 24); }
fn key(node) { return load64(node + 32); }
fn boolean(value) { return j_new(5, !!value); }
fn nothing() { return j_new(0, 0); }
fn truth(row, field) { return j_value(j_get(row, field)) == 1; }
fn ident(row) { return j_integer(row, "id"); }

fn put(row, name, value) {
	let old = j_get(row, name);
	if !old { return j_add(row, name, value); }
	store64(old, j_kind(value));
	store64(old + 8, j_value(value));
	store64(old + 16, first(value));
	store64(old + 40, load64(value + 40));
	return old;
}

fn scalar_text(node) {
	if j_kind(node) == 1 { return j_signed(j_value(node)); }
	if j_kind(node) == 2 || j_kind(node) == 6 { return j_value(node); }
	if j_kind(node) == 5 {
		if j_value(node) { return "true"; }
		return "false";
	}
	return "";
}

fn field(row, name) { return scalar_text(j_get(row, name)); }

fn utf8_length(text) {
	let n = 0;
	while load8(text) {
		if (load8(text) & 192) != 128 { n = n + 1; }
		text = text + 1;
	}
	return n;
}

fn trim(value) {
	if !value { return ""; }
	while load8(value) && load8(value) <= 32 { value = value + 1; }
	let size = m_len(value);
	while size && load8(value + size - 1) <= 32 { size = size - 1; }
	return m_slice(value, size);
}

fn starts(text, prefix) {
	if !text || !prefix { return 0; }
	let i = 0;
	while load8(prefix + i) {
		if load8(text + i) != load8(prefix + i) { return 0; }
		i = i + 1;
	}
	return 1;
}

fn contains_word(words, word) {
	let length = m_len(word);
	if !length { return 0; }
	let i = 0;
	while i < length { if load8(word + i) <= 32 { return 0; } i = i + 1; }
	while load8(words) {
		if starts(words, word) && (!load8(words + length) || load8(words + length) == 32) { return 1; }
		while load8(words) && load8(words) != 32 { words = words + 1; }
		if load8(words) { words = words + 1; }
	}
	return 0;
}

fn split(text, delimiter) {
	let result = j_array();
	while text && load8(text) {
		let n = 0;
		while load8(text + n) && load8(text + n) != delimiter { n = n + 1; }
		j_add(result, 0, j_text(m_slice(text, n)));
		text = text + n;
		if load8(text) { text = text + 1; }
	}
	return result;
}

fn compare(a, b) {
	let i = 0;
	while load8(a + i) && load8(a + i) == load8(b + i) { i = i + 1; }
	return load8(a + i) - load8(b + i);
}

// Use the UTF-8 C locale for case-insensitive product and person names.
// In particular, "Ä" occupies two bytes and cannot be folded byte by byte.
fn lowercase(value) {
	let n = m_len(value);
	let out = m_slice(value, n);
	let i = 0;
	while i < n {
		let c = load8(value + i);
		if c >= 128 {
			let wide = m_take((n + 1) * 4);
			let count = ffi_call(ffi_symbol(libc, "mbstowcs"), wide, value, n + 1, 0, 0, 0);
			if count < 0 { return out; }
			i = 0;
			while i < count {
				let p = wide + i * 4;
				let code = ffi_call_i32(towlower, load64(p) & 0xffffffff, 0, 0, 0, 0, 0);
				store64(p, (load64(p) & 0xffffffff00000000) | code);
				i = i + 1;
			}
			let bytes = m_take(4 * count + 1);
			if ffi_call(ffi_symbol(libc, "wcstombs"), bytes, wide, 4 * count + 1, 0, 0, 0) < 0 { return out; }
			return bytes;
		}
		if c >= 65 && c <= 90 { store8(out + i, c + 32); }
		i = i + 1;
	}
	return out;
}

fn text_matches(haystack, needle, partial) {
	if !haystack { return 0; }
	let a = lowercase(haystack);
	let b = lowercase(needle);
	if partial { return ffi_call(ffi_symbol(libc, "strstr"), a, b, 0, 0, 0, 0) != 0; }
	return m_eq(a, b);
}

fn pad(n, width) {
	let text = m_int(n);
	while m_len(text) < width { text = m_cat("0", text); }
	return text;
}

fn wall_ms() {
	let t = m_take(16);
	m_assert(syscall(228, 0, t, 0, 0, 0, 0) == 0, "Clock unavailable");
	return load64(t) * 1000 + load64(t + 8) / 1000000;
}

fn date_part(ms, format, local) {
	let seconds = m_take(8);
	store64(seconds, ms / 1000);
	let parts = m_take(64);
	let fn_name = "gmtime_r";
	if local { fn_name = "localtime_r"; }
	if !ffi_call(ffi_symbol(libc, fn_name), seconds, parts, 0, 0, 0, 0) { return ""; }
	let out = m_take(64);
	if !ffi_call(ffi_symbol(libc, "strftime"), out, 64, format, parts, 0, 0) { return ""; }
	return out;
}

fn iso(ms) { return m_cat(date_part(ms, "%Y-%m-%dT%H:%M:%S.", 0), m_cat(pad(ms % 1000, 3), "Z")); }
fn now_iso() { return iso(wall_ms()); }

// Accept UTC or an explicit offset. Round-trip the calendar to reject invalid
// dates that libc would otherwise normalize into the following month.
fn timestamp(text) {
	let size = m_len(text);
	if size < 20 || size > 35 { return -1; }
	let tm = m_take(64);
	let i = 0;
	while i < 64 { store64(tm + i, 0); i = i + 8; }
	let format = "%Y-%m-%dT%H:%M:%S";
	let tail = ffi_call(ffi_symbol(libc, "strptime"), text, format, tm, 0, 0, 0);
	if tail != text + 19 { return -1; }
	let s = ffi_call(ffi_symbol(libc, "timegm"), tm, 0, 0, 0, 0, 0);
	if s < 0 || !m_eq(date_part(s * 1000, format, 0), m_slice(text, 19)) { return -1; }
	let ms = s * 1000;
	if load8(tail) == 46 {
		tail = tail + 1;
		let factor = 100;
		while load8(tail) >= 48 && load8(tail) <= 57 {
			ms = ms + (load8(tail) - 48) * factor;
			factor = factor / 10;
			tail = tail + 1;
		}
		if factor == 100 { return -1; }
	}
	if m_eq(tail, "Z") { return ms; }
	if m_len(tail) != 6 || (load8(tail) != 43 && load8(tail) != 45) || load8(tail + 3) != 58 { return -1; }
	let h = m_number(m_slice(tail + 1, 2));
	let m = m_number(tail + 4);
	if h < 0 || h > 23 || m < 0 || m > 59 { return -1; }
	let offset = (h * 60 + m) * 60000;
	if load8(tail) == 43 { return ms - offset; }
	return ms + offset;
}

fn duration(ms) {
	if ms < 0 { ms = 0; }
	let s = ms / 1000;
	return m_cat(pad(s / 3600, 2), m_cat(":", m_cat(pad(s / 60 % 60, 2), m_cat(":", pad(s % 60, 2)))));
}

// Parse the JSON decimal directly, including scientific notation. Round the
// requested fixed-point value once, without an intermediate binary float.
fn scaled(text, places) {
	let length = m_len(text);
	if !length || length > 128 { return fail(400, "Invalid decimal."); }
	let negative = load8(text) == 45;
	let i = negative;
	let digits = m_take(length);
	let n = 0;
	let point = -1;
	while i < length && load8(text + i) != 101 && load8(text + i) != 69 {
		let c = load8(text + i);
		if c == 46 && point < 0 { point = n; }
		else if c >= 48 && c <= 57 { store8(digits + n, c - 48); n = n + 1; }
		else { return fail(400, "Invalid decimal."); }
		i = i + 1;
	}
	if !n || point == n { return fail(400, "Invalid decimal."); }
	if point < 0 { point = n; }
	if i < length {
		i = i + 1;
		let minus = load8(text + i) == 45;
		if minus || load8(text + i) == 43 { i = i + 1; }
		let exponent = m_number(text + i);
		if exponent < 0 || exponent > 324 { return fail(400, "Invalid exponent."); }
		if minus { point = point - exponent; } else { point = point + exponent; }
	}
	let end = point + places;
	let value = 0;
	i = 0;
	while i < end {
		let digit = 0;
		if i < n { digit = load8(digits + i); }
		if value > (9007199254740991 - digit) / 10 { return fail(400, "Number is out of range."); }
		value = value * 10 + digit;
		i = i + 1;
	}
	if end >= 0 && end < n && load8(digits + end) >= 5 { value = value + 1; }
	if negative { return -value; }
	return value;
}

fn round_div(n, divisor) {
	if n < 0 { return -((-n + divisor / 2) / divisor); }
	return (n + divisor / 2) / divisor;
}

fn fixed_text(n, unit, places) {
	let prefix = "";
	if n < 0 { prefix = "-"; n = -n; }
	return m_cat(prefix, m_cat(m_int(n / unit), m_cat(".", pad(n % unit, places))));
}

fn cents_text(n) { return fixed_text(n, 100, 2); }

// Monolith caps individual output buffers at eight MiB. Check the escaped
// representation before encoding so large selections fail without exiting.
fn quoted_size(text) {
	let size = 2;
	while load8(text) {
		let c = load8(text);
		if c == 34 || c == 92 { size = size + 2; }
		else if c < 32 { size = size + 6; }
		else { size = size + 1; }
		text = text + 1;
	}
	return size;
}

fn json_size(value) {
	let kind = j_kind(value);
	if kind == 2 { return quoted_size(j_value(value)); }
	if kind == 6 { return m_len(j_value(value)); }
	if kind == 1 { return m_len(j_signed(j_value(value))); }
	if kind == 7 { return 8388608; }
	if kind == 5 && !j_value(value) { return 5; }
	if kind != 3 && kind != 4 { return 4; }
	let part = first(value);
	let size = 2;
	while part && size < 8388608 {
		if kind == 4 { size = size + quoted_size(key(part)) + 1; }
		size = size + json_size(part);
		part = next(part);
		if part { size = size + 1; }
	}
	return size;
}

fn bounded_json(value) {
	if json_size(value) >= 8388608 { return fail(413, "Response too large. Request fewer records."); }
	return j_encode(value);
}

fn unreserved(c) {
	return (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 45 || c == 46 || c == 95 || c == 126;
}

fn url_encode(text) {
	let out = m_buffer();
	let hex = "0123456789ABCDEF";
	while load8(text) {
		let c = load8(text);
		if unreserved(c) { m_append(out, text, 1); }
		else {
			m_text(out, "%");
			m_append(out, hex + (c >> 4), 1);
			m_append(out, hex + (c & 15), 1);
		}
		text = text + 1;
	}
	return m_data(out);
}
