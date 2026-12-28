import "check.flex";
import "http/client.flex";

global base = 0;
global cookie = 0;
global port = 0;

// Allocate a loopback port using the kernel's ephemeral range.
fn free_port() {
	let fd = syscall(41, 2, 0x80001, 0, 0, 0, 0);
	let addr = h_zero(h_take(16), 16);
	let size = h_take(8);
	store64(addr, 0x0100007f00000002);
	store64(size, 16);
	check(fd >= 0 && !syscall(49, fd, addr, 16, 0, 0, 0), "Cannot reserve test port");
	check(!syscall(51, fd, addr, size, 0, 0, 0), "Cannot read test port");
	h_close(fd);
	return m_int(load8(addr + 2) * 256 + load8(addr + 3));
}
fn localhost(p) { return m_cat("http://127.0.0.1:", p); }
fn use_port(p) { port = p; base = localhost(p); return p; }
fn cookie_header(value) { return obj("Cookie", j_text(value)); }
fn anonymous() { return cookie_header(""); }
fn bearer(token) { return obj("Authorization", j_text(m_cat("Bearer ", token))); }
fn mime(type) { return obj("Content-Type", j_text(type)); }

fn http_open(method, url, headers, data, size) {
	let opt = http_client_options();
	check(opt, "Cannot allocate HTTP options");
	store64(opt, 15000);
	store64(opt + 8, 33554432);
	store64(opt + 16, 0);
	let r = http_client_start(method, url, headers, data, size, opt);
	http_client_options_free(opt);
	return r;
}
fn start_request(method, path, body, headers) {
	let url = path;
	if load8(path) == 47 { url = m_cat(base, path); }
	check(h_starts(url, "http://127.0.0.1:") || h_starts(url, "http://localhost:"), "Expected a loopback URL");
	let route = path;
	if h_starts(route, "http://") || h_starts(route, "/mcp/uploads/") { route = "<loopback URL>"; }
	let query = h_find(route, "?");
	if query >= 0 { route = h_slice(route, query); }
	operation = h_cat3(method, " ", route);
	let lines = h_buffer();
	let header = j_first(headers);
	let auth = 0;
	let type = 0;
	while header {
		let key = j_key(header);
		if hc_equal(key, "cookie") || hc_equal(key, "authorization") { auth = 1; }
		if hc_equal(key, "content-type") { type = 1; }
		check(j_kind(header) == 2, "Expected string HTTP header");
		h_text(lines, h_cat3(key, ": ", j_value(header)));
		h_text(lines, "\r\n");
		header = j_next(header);
	}
	if !auth && m_len(cookie) { h_text(lines, h_cat3("Cookie: ", cookie, "\r\n")); }
	let data = 0;
	let size = 0;
	if body {
		if j_kind(body) == 7 {
			data = j_value(body);
			size = j_first(body);
		} else {
			if !type { h_text(lines, "Content-Type: application/json\r\n"); }
			data = j_encode(body);
			size = m_len(data);
		}
	}
	let r = http_open(method, url, h_data(lines), data, size);
	if !r { check(0, http_client_message); }
	return r;
}

fn binary(data, size) {
	let out = j_new(7, data);
	store64(out + 16, size);
	return out;
}
fn raw(text) { return binary(text, m_len(text)); }
fn check_bytes(body, bytes, n) {
	return check(j_kind(body) == 7 && j_first(body) == n && h_bytes(j_value(body), bytes, n), "Response bytes differ");
}
fn copy_header(dest, r, name) {
	let value = http_client_header(r, name);
	if value { j_add(dest, name, j_text(m_slice(value, m_len(value)))); }
	return value;
}
// Back off while waiting for the server. Drain available bytes immediately
// so large replies aren't throttled by a separate sleep per 16 KiB read.
fn wait_local(r) {
	let delay = h_zero(h_take(16), 16);
	let steps = 0;
	let state = http_client_step(r);
	while !state {
		if steps > 3 {
			if steps < 20 { store64(delay + 8, 100000); }
			else { store64(delay + 8, 1000000); }
			syscall(35, delay, 0, 0, 0, 0, 0);
		}
		let before = http_client_size(r);
		state = http_client_step(r);
		if http_client_size(r) > before { steps = 0; }
		else { steps = steps + 1; }
	}
	return state;
}
fn finish_request(r) {
	if wait_local(r) < 0 { check(0, http_client_error(r)); }
	let code = http_client_status(r);
	let headers = j_object();
	let type = copy_header(headers, r, "content-type");
	let set = copy_header(headers, r, "set-cookie");
	copy_header(headers, r, "location");
	copy_header(headers, r, "cache-control");
	copy_header(headers, r, "www-authenticate");
	copy_header(headers, r, "content-security-policy");
	copy_header(headers, r, "x-content-type-options");
	let result = j_object();
	j_add(result, "headers", headers);
	j_add(result, "status", j_number(code));
	let session = "";
	if set { session = j_value(j_first(j_split(set, 59))); }
	j_add(result, "cookie", j_text(session));
	let n = http_client_size(r);
	let data = http_client_data(r);
	let value = j_nothing();
	if n && type && (h_has(type, "application/json") || h_has(type, "+json")) {
		value = j_parse_bytes(data, n);
		check(value, "Malformed JSON response");
	} else if n {
		if type && h_starts(type, "text/") { value = j_text(h_slice(data, n)); }
		else { value = binary(h_slice(data, n), n); }
	}
	j_add(result, "body", value);
	http_client_free(r);
	return result;
}
fn request(method, path, body, headers) { return finish_request(start_request(method, path, body, headers)); }
fn code_of(response) { return int_at(response, "status"); }
fn response_body(response) { return j_get(response, "body"); }
fn header_of(response, key) { return j_string(j_get(response, "headers"), key); }
fn session_of(response) { return j_string(response, "cookie"); }
fn require_status(response, code) {
	if code_of(response) != code {
		let detail = h_cat3("Expected HTTP ", m_int(code), m_cat(", received ", m_int(code_of(response))));
		let body = response_body(response);
		if j_kind(body) == 4 && j_string(body, "error") { detail = h_cat3(detail, " ", j_string(body, "error")); }
		check(0, detail);
	}
	check(1, "");
	return response_body(response);
}
fn http(method, path, body, headers, code) { return require_status(request(method, path, body, headers), code); }
fn api(method, path, body, code) { return http(method, path, body, 0, code); }
fn get(path) { return api("GET", path, 0, 200); }
fn create(path, body) { return api("POST", path, body, 201); }
fn patch(path, body) { return api("PATCH", path, body, 200); }
fn remove(path) { return api("DELETE", path, 0, 204); }

fn healthy() {
	let r = http_open("GET", m_cat(base, "/health"), "", 0, 0);
	if !r { return 0; }
	let ok = http_client_wait(r) > 0 && http_client_status(r) == 200 && m_eq(http_client_data(r), "ok");
	http_client_free(r);
	return ok;
}

// Start all requests before waiting. Step them round-robin so a slow first
// response cannot delay another request from reaching the server.
fn collect(pending) {
	let ready = 0;
	while !ready {
		ready = 1;
		let i = 0;
		while i < h_count(pending) {
			let client = h_at(pending, i);
			let rc = http_client_step(client);
			if rc < 0 { check(0, http_client_error(client)); }
			if rc == 0 { ready = 0; }
			i = i + 1;
		}
		if !ready { h_sleep(1); }
	}
	let results = j_array();
	let i = 0;
	while i < h_count(pending) {
		add(results, 0, finish_request(h_at(pending, i)));
		i = i + 1;
	}
	return results;
}
fn race(method, path, body, headers, n) {
	let pending = h_vec();
	let i = 0;
	while i < n {
		h_add(pending, start_request(method, path, body, headers));
		i = i + 1;
	}
	return collect(pending);
}
fn one_winner(results, success_code, loser_code) {
	let winner = 0;
	let reply = j_first(results);
	while reply {
		if code_of(reply) == success_code {
			check(!winner, "More than one concurrent request succeeded");
			winner = reply;
		} else { require_status(reply, loser_code); }
		reply = j_next(reply);
	}
	check(winner, "No concurrent request succeeded");
	return winner;
}
fn file_bytes(path) {
	let data = h_read(path);
	return binary(data, h_file_size);
}
fn favicon() { return file_bytes("flex/web/favicon.png"); }

fn join_strings(array, delimiter) {
	let buf = h_buffer();
	let member = j_first(array);
	while member {
		if member != j_first(array) { h_text(buf, delimiter); }
		h_text(buf, text_at(member, ""));
		member = j_next(member);
	}
	return h_data(buf);
}
fn encode_form(fields) {
	let buf = h_buffer();
	let entry = j_first(fields);
	while entry {
		if entry != j_first(fields) { h_text(buf, "&"); }
		h_text(buf, enc_url_component(j_key(entry)));
		h_text(buf, "=");
		h_text(buf, enc_url_component(as_text(entry)));
		entry = j_next(entry);
	}
	return h_data(buf);
}
fn param(url, key) {
	let p = h_find(url, "?");
	if p < 0 { return 0; }
	let pair = j_first(j_split(url + p + 1, 38));
	while pair {
		let value = j_value(pair);
		let start = h_find(value, "=");
		if start >= 0 && m_eq(key, enc_url_decode(value, start, 1)) {
			return enc_url_decode(value + start + 1, m_len(value) - start - 1, 1);
		}
		pair = j_next(pair);
	}
	return 0;
}
fn form(path, fields, headers) {
	let type = mime("application/x-www-form-urlencoded");
	if !headers { headers = anonymous(); }
	return request("POST", path, raw(encode_form(fields)), merge(type, headers));
}
fn image64() { return "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="; }
fn image_bytes() {
	let data = h_replace(h_replace(h_replace(image64(), "+", "-"), "/", "_"), "=", "");
	return binary(enc_base64url_decode(data), enc_base64url_size(data));
}
fn same_bytes(actual, expected) {
	return check_bytes(actual, j_value(expected), j_first(expected));
}
fn picture_part(buf, filename, type, body) {
	h_text(buf, "--native-boundary\r\nContent-Disposition: form-data; name=\"file\"; filename=\"");
	h_text(buf, filename);
	h_text(buf, "\"\r\nContent-Type: ");
	h_text(buf, type);
	h_text(buf, "\r\n\r\n");
	h_append(buf, j_value(body), j_first(body));
	h_text(buf, "\r\n");
	return buf;
}
fn upload_picture(path, filename, type, body) {
	return upload_parts(path, picture_part(h_buffer(), filename, type, body));
}
fn upload_parts(path, buf) {
	h_text(buf, "--native-boundary--\r\n");
	return request("POST", path, binary(h_data(buf), h_size(buf)), mime("multipart/form-data; boundary=native-boundary"));
}
