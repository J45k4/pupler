import "monolith/web.flex";

// Monolith's small web loop accepts GET/HEAD and form posts. Pupler also
// serves REST verbs, bearer clients, JSON and image bodies. Keep its web
// helpers, resource cache, form parser and SSE slots with a bounded reader.
global authorization = 0;
global request_bytes = 0;
global request_slot = 0;
global request_csrf = 0;
global extra_bytes = 0;
global body_limit = 31477760;
global public_origin = 0;
global public_authority = 0;
global public_host = 0;

// The listener stays on loopback. A reverse proxy may preserve the public
// Host header or supply the local listener address. Forwarding headers never
// determine the OAuth issuer, WebAuthn relying party or allowed Origin.
fn init_origin() {
	let value = h_getenv("PUBLIC_ORIGIN");
	if !value { return 1; }
	let message = "PUBLIC_ORIGIN must be an HTTPS origin or an HTTP loopback origin.";
	let n = m_len(value);
	if n && load8(value + n - 1) == 47 { n = n - 1; }
	if n < 8 || n > 280 { return fail(400, message); }
	let url = m_slice(value, n);
	let i = 0;
	while i < n {
		let c = load8(url + i);
		store8(url + i, web_lower(c));
		if c == 63 || (c == 47 && i > 7) { return fail(400, message); }
		i = i + 1;
	}
	if !valid_callback(url) { return fail(400, message); }
	let secure = starts(url, "https://");
	let authority = url + 7 + secure;
	let end = 0;
	if starts(authority, "[::1]") { end = 5; }
	else { while load8(authority + end) && load8(authority + end) != 58 { end = end + 1; } }
	if !end || end > 253 || load8(authority) == 46 || load8(authority + end - 1) == 46 { return fail(400, message); }
	public_host = m_slice(authority, end);
	public_authority = public_host;
	if load8(authority + end) {
		let port = m_number(authority + end + 1);
		if (secure && port != 443) || (!secure && port != 80) { public_authority = m_cat(public_host, m_cat(":", m_int(port))); }
	}
	public_origin = m_cat(m_slice(url, 7 + secure), public_authority);
	return 1;
}

fn browser_origin() {
	if public_origin { return public_origin; }
	return m_cat("http://localhost:", m_int(web_port));
}

fn local_origin() {
	if public_origin { return public_origin; }
	return m_cat("http://", web_host);
}

fn reading() { return m_eq(web_method, "GET") || m_eq(web_method, "HEAD"); }

fn reason(code) {
	if code == 201 { return "201 Created"; }
	if code == 202 { return "202 Accepted"; }
	if code == 204 { return "204 No Content"; }
	if code == 302 { return "302 Found"; }
	if code == 502 { return "502 Bad Gateway"; }
	return web_status(code);
}

fn reply_headers(fd, code, type, size, headers) {
	let out = m_buffer();
	m_text(out, "HTTP/1.1 ");
	m_text(out, reason(code));
	m_text(out, "\r\nConnection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n");
	if code == 302 || code == 303 { m_text(out, "Referrer-Policy: no-referrer\r\n"); }
	else { m_text(out, "Referrer-Policy: same-origin\r\n"); }
	if !starts(headers, "Content-Disposition: ") {
		m_text(out, "Content-Security-Policy: default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data: https://tile.openstreetmap.org; connect-src 'self'; worker-src 'self'; form-action 'self'");
		if m_eq(web_path, "/oauth/authorize") { m_text(out, " https: http://localhost:* http://127.0.0.1:*"); }
		m_text(out, "; base-uri 'none'; frame-ancestors 'none'\r\n");
	}
	if code != 204 {
		m_text(out, "Content-Type: ");
		m_text(out, type);
		m_text(out, "\r\nContent-Length: ");
		m_text(out, m_int(size));
		m_text(out, "\r\n");
	}
	m_text(out, headers);
	m_text(out, "\r\n");
	return m_send(fd, m_data(out), load64(out + 8));
}

fn reply_bytes(fd, code, type, data, size, headers) {
	if !reply_headers(fd, code, type, size, headers) { return 0; }
	if m_eq(web_method, "HEAD") || code == 204 || !size { return 1; }
	return m_send(fd, data, size);
}

fn reply(fd, code, type, body, headers) { return reply_bytes(fd, code, type, body, m_len(body), headers); }
fn json_reply(fd, code, body, headers) { return reply(fd, code, "application/json; charset=utf-8", j_encode(body), headers); }
fn error_reply(fd, code, text) {
	let out = j_object();
	j_add(out, "error", j_text(text));
	return json_reply(fd, code, out, "");
}

fn parse_headers(bytes, end) {
	web_method = "";
	web_path = "";
	web_host = 0;
	web_origin = 0;
	web_type = 0;
	web_cookie = 0;
	web_accept = "";
	web_if_none_match = 0;
	web_length = 0;
	web_fields = 0;
	web_field_count = 0;
	web_extra = "";
	authorization = 0;
	forwarded_for = 0;
	request_csrf = 0;
	let length_seen = 0;
	let cross_site = 0;
	let p = 0;
	while p < end - 2 {
		let start = p;
		while p < end && load8(bytes + p) != 13 {
			let c = load8(bytes + p);
			if c < 32 && c != 9 || c == 127 { return 400; }
			p = p + 1;
		}
		if p + 1 >= end || load8(bytes + p + 1) != 10 { return 400; }
		if start == 0 {
			let method = 0;
			while method < p && web_token_char(load8(bytes + method)) { method = method + 1; }
			if !method || method + 1 >= p || load8(bytes + method) != 32 || load8(bytes + method + 1) != 47 { return 400; }
			web_method = m_slice(bytes, method);
			let pos = method + 1;
			let q = 0;
			while pos < p && load8(bytes + pos) != 32 {
				let c = load8(bytes + pos);
				if c < 33 || c > 126 || c == 35 { return 400; }
				if c == 63 && !q { q = pos; }
				pos = pos + 1;
			}
			if pos >= p { return 400; }
			let version = m_slice(bytes + pos + 1, p - pos - 1);
			if !m_eq(version, "HTTP/1.1") && !m_eq(version, "HTTP/1.0") { return 400; }
			let to = pos;
			if q {
				to = q;
				if !web_form(bytes + q + 1, pos - q - 1) { return 400; }
			}
			web_path = m_slice(bytes + method + 1, to - method - 1);
		} else {
			let colon = start;
			while colon < p && web_token_char(load8(bytes + colon)) { colon = colon + 1; }
			if colon == start || colon == p || load8(bytes + colon) != 58 { return 400; }
			let name = m_slice(bytes + start, colon - start);
			let value = mono_mp_trim(bytes + colon + 1, p - colon - 1);
			if web_header(name, "host") { if web_host { return 400; } web_host = value; }
			else if web_header(name, "origin") { if web_origin { return 400; } web_origin = value; }
			else if web_header(name, "cookie") { if web_cookie { return 400; } web_cookie = value; }
			else if web_header(name, "x-forwarded-for") { if forwarded_for { return 400; } forwarded_for = value; }
			else if web_header(name, "authorization") { if authorization { return 400; } authorization = value; }
			else if web_header(name, "content-type") { if web_type { return 400; } web_type = value; }
			else if web_header(name, "accept") { web_accept = value; }
			else if web_header(name, "x-pupler-csrf") { if request_csrf { return 400; } request_csrf = value; }
			else if web_header(name, "sec-fetch-site") && web_header(value, "cross-site") { cross_site = 1; }
			else if web_header(name, "if-none-match") { web_if_none_match = mono_resource_condition(web_if_none_match, value); }
			else if web_header(name, "transfer-encoding") { return 400; }
			else if web_header(name, "content-length") {
				if length_seen { return 400; }
				length_seen = 1;
				web_length = m_number(value);
				if web_length < 0 { return 400; }
				if web_length > body_limit { return 413; }
			}
		}
		p = p + 2;
	}
	if !web_host { return 400; }
	let port = m_int(web_port);
	if !m_eq(web_host, m_cat("127.0.0.1:", port)) && !m_eq(web_host, m_cat("localhost:", port)) && !m_eq(web_host, public_authority) { return 403; }
	if !reading() {
		if cross_site || (web_origin && !m_eq(web_origin, local_origin())) { return 403; }
		if !contains_word("POST PUT PATCH DELETE OPTIONS", web_method) { return 405; }
	} else if web_length { return 400; }
	if !web_type { web_type = ""; }
	if !web_cookie { web_cookie = ""; }
	return 200;
}

fn close_request(slot) {
	if load64(slot + 48) == 3 { cancel_lookup(slot); }
	store64(slot + 48, 0);
	let capacity = load64(slot + 40);
	if capacity > 16384 && load64(slot + 8) {
		syscall(11, load64(slot + 8), capacity, 0, 0, 0, 0);
		extra_bytes = extra_bytes - capacity;
		store64(slot + 8, 0);
	}
	return web_close(slot);
}

fn bad_request(slot, code) {
	error_reply(load64(slot), code, reason(code));
	return close_request(slot);
}

fn read_request(slot) {
	let fd = load64(slot);
	let bytes = load64(slot + 8);
	let size = load64(slot + 16);
	let capacity = load64(slot + 40);
	let n = syscall(0, fd, bytes + size, capacity - size, 0, 0, 0);
	if n == -4 || n == -11 { return 0; }
	if n <= 0 { return close_request(slot); }
	size = size + n;
	store64(slot + 16, size);
	let end = load64(slot + 32);
	if !end {
		let i = 0;
		while i + 3 < size && !end {
			if load8(bytes + i) == 13 && load8(bytes + i + 1) == 10 && load8(bytes + i + 2) == 13 && load8(bytes + i + 3) == 10 { end = i + 4; }
			i = i + 1;
		}
		if (!end && size >= 8192) || end > 8192 { return bad_request(slot, 431); }
		if !end { return 0; }
		store64(slot + 32, end);
	} else if size < load64(slot + 56) { return 0; }
	let code = parse_headers(bytes, end);
	if code != 200 { return bad_request(slot, code); }
	let total = end + web_length;
	if size > total { return bad_request(slot, 400); }
	if size < total {
		store64(slot + 56, total);
		if total > capacity {
			if extra_bytes + total > 33554432 { return bad_request(slot, 503); }
			let large = alloc(total);
			if large <= 0 { return bad_request(slot, 503); }
			m_copy(large, bytes, size);
			syscall(11, bytes, capacity, 0, 0, 0, 0);
			store64(slot + 8, large);
			store64(slot + 40, total);
			extra_bytes = extra_bytes + total;
		}
		return 0;
	}
	request_slot = slot;
	request_bytes = bytes + end;
	// Report days follow the browser. The process handles one request at a
	// time, so restore TZ before stepping the background job or another user.
	let zone = 0;
	if reading() && (starts(web_path, "/time/") || starts(web_path, "/time-entries") || starts(web_path, "/spending") || m_eq(web_path, "/api/spending") || m_eq(web_path, "/receipts") || m_eq(web_path, "/inventory/expirations")) {
		let value = cookie_value(web_cookie, "pupler_flex_tz=");
		if zone_exists(value) { zone = set_zone(value); }
	}
	app_request(fd);
	if zone { set_zone(default_zone); }
	flush_job();
	if load64(slot) >= 0 && !load64(slot + 48) { close_request(slot); }
	return 0;
}

fn accept_request(listener) {
	let fd = syscall(288, listener, 0, 0, 0x80800, 0, 0);
	if fd < 0 { return 0; }
	let i = 0;
	while i < 64 {
		let slot = web_slots + i * 64;
		if load64(slot) < 0 {
			let bytes = alloc(16384);
			if bytes > 0 {
				store64(slot, fd);
				store64(slot + 8, bytes);
				store64(slot + 16, 0);
				store64(slot + 24, m_now());
				store64(slot + 32, 0);
				store64(slot + 40, 16384);
				store64(slot + 48, 0);
				store64(slot + 56, 0);
				return 1;
			}
		}
		i = i + 1;
	}
	web_method = "";
	error_reply(fd, 503, "Server busy.");
	syscall(3, fd, 0, 0, 0, 0, 0);
	return 0;
}

fn serve_local(port) {
	web_port = port;
	web_slots = m_take(4096);
	web_poll = m_take(520);
	let i = 0;
	while i < 64 { store64(web_slots + i * 64, -1); i = i + 1; }
	let address = m_take(16);
	store64(address, 2 | ((port >> 8) << 16) | ((port & 255) << 24) | (127 << 32) | (1 << 56));
	store64(address + 8, 0);
	let listener = syscall(41, 2, 0x80801, 0, 0, 0, 0);
	let reuse = m_take(8);
	store64(reuse, 1);
	m_assert(listener >= 0 && !syscall(54, listener, 1, 2, reuse, 4, 0), "Cannot create listener");
	m_assert(!syscall(49, listener, address, 16, 0, 0, 0) && !syscall(50, listener, 64, 0, 0, 0, 0), "Cannot bind loopback port");
	m_print(1, m_cat("Pupler listening on http://localhost:", m_cat(m_int(port), "/\n")));
	let heartbeat = m_now();
	let mark = m_mark();
	while 1 {
		let timeout = 500;
		if app_tick() { timeout = 5; }
		store64(web_poll, listener | (1 << 32));
		i = 0;
		while i < 64 {
			store64(web_poll + (i + 1) * 8, (load64(web_slots + i * 64) & 0xffffffff) | (1 << 32));
			i = i + 1;
		}
		let ready = syscall(7, web_poll, 65, timeout, 0, 0, 0);
		m_assert(ready >= 0 || ready == -4, "Poll failed");
		if (load64(web_poll) >> 48) & 1 { accept_request(listener); }
		let now = m_now();
		i = 0;
		while i < 64 {
			let slot = web_slots + i * 64;
			let flags = (load64(web_poll + (i + 1) * 8) >> 48) & 0xffff;
			if load64(slot) >= 0 {
				if flags & 1 {
					if load64(slot + 48) { close_request(slot); }
					else { read_request(slot); }
				}
				if load64(slot) >= 0 && (flags & 56) { close_request(slot); }
				if load64(slot) >= 0 && !load64(slot + 48) && now - load64(slot + 24) > 10000 { bad_request(slot, 408); }
				let stream = load64(slot + 48);
				if load64(slot) >= 0 && (stream == 1 || stream == 2) && now - heartbeat >= 15000 {
					if !m_send_for(load64(slot), ": keepalive\n\n", 13, 25) { close_request(slot); }
				}
			}
			i = i + 1;
		}
		if now - heartbeat >= 15000 { heartbeat = now; }
		web_method = "";
		web_path = "";
		m_reset(mark);
	}
	return 0;
}
