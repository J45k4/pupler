import "monolith/support.flex";
import "json/nodes.flex";
import "json/decimal.flex";
import "encoding";
import "datetime";
import "intervals.flex";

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

fn first(node) { return j_first(node); }
fn next(node) { return j_next(node); }
fn key(node) { return j_key(node); }
fn boolean(value) { return j_boolean(value); }
fn nothing() { return j_nothing(); }
fn truth(row, field) { return j_value(j_get(row, field)) == 1; }
fn ident(row) { return j_integer(row, "id"); }

fn put(row, name, value) { return j_put(row, name, value); }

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

fn split(text, delimiter) { return j_split(text, delimiter); }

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

fn pad(n, width) { return dt_pad(n, width); }
fn wall_ms() { return dt_wall_ms(); }
fn date_part(ms, format, local) { return dt_date_part(ms, format, local); }
fn iso(ms) { return dt_iso(ms); }
fn now_iso() { return dt_now_iso(); }
fn instant(text) { return dt_instant(text); }
fn duration(ms) { return dt_duration(ms); }

// For nonnegative clocks such as session deadlines. Calendar values use
// instant() and valid_instant(), including the real instant -1.
fn timestamp(text) {
	let value = instant(text);
	if value < 0 || !valid_instant(value) { return -1; }
	return value;
}

fn scaled(text, places) {
	let value = j_scaled(text, places);
	if value == j_invalid_decimal() { return fail(400, "Invalid or out of range decimal."); }
	return value;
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
