import "monolith/requests.flex";

global authorization = 0;
global request_csrf = 0;
global public_origin = 0;
global public_authority = 0;
global public_host = 0;

// A reverse proxy may preserve the public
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
	if !oauth_valid_callback(url) { return fail(400, message); }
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

fn reading() { return web_reading(); }

fn reply_headers(fd, code, type, size, headers) {
	let out = m_buffer();
	m_text(out, "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n");
	if code == 302 || code == 303 { m_text(out, "Referrer-Policy: no-referrer\r\n"); }
	else { m_text(out, "Referrer-Policy: same-origin\r\n"); }
	if !starts(headers, "Content-Disposition: ") {
		m_text(out, "Content-Security-Policy: default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data: https://tile.openstreetmap.org; connect-src 'self'; worker-src 'self'; form-action 'self'");
		if m_eq(web_path, "/oauth/authorize") { m_text(out, " https: http://localhost:* http://127.0.0.1:*"); }
		m_text(out, "; base-uri 'none'; frame-ancestors 'none'\r\n");
	}
	m_text(out, headers);
	return http_send_headers(fd, code, type, size, m_data(out));
}

fn reply_bytes(fd, code, type, data, size, headers) {
	if !reply_headers(fd, code, type, size, headers) { return 0; }
	if !http_sends_body(m_eq(web_method, "HEAD"), code) || !size { return 1; }
	return m_send(fd, data, size);
}

fn reply(fd, code, type, body, headers) { return reply_bytes(fd, code, type, body, m_len(body), headers); }
fn json_reply(fd, code, body, headers) { return reply(fd, code, "application/json; charset=utf-8", j_encode(body), headers); }
fn error_reply(fd, code, text) {
	let out = j_object();
	j_add(out, "error", j_text(text));
	return json_reply(fd, code, out, "");
}

fn serve_request(fd) {
	if web_repeated("x-pupler-csrf") { return error_reply(fd, 400, "Duplicate CSRF header."); }
	authorization = web_request_header("authorization");
	request_csrf = web_request_header("x-pupler-csrf");
	// Report days follow the browser. The process handles one request at a
	// time, so restore TZ before stepping the background job or another user.
	let zone = 0;
	if reading() && (starts(web_path, "/time/") || starts(web_path, "/time-entries") || starts(web_path, "/spending") || m_eq(web_path, "/api/spending") || m_eq(web_path, "/receipts") || m_eq(web_path, "/inventory/expirations")) {
		let value = auth_cookie(web_cookie, "pupler_flex_tz");
		if zone_exists(value) { zone = set_zone(value); }
	}
	app_request(fd);
	if zone { set_zone(default_zone); }
	flush_job();
	return 0;
}

// The pinned HTTP library opens loopback listeners. For a container or a
// specific interface, replace only the listener before the first poll.
// The first word is the listener fd in libs/http/server.flex. Monolith
// retains ownership of the socket and all request and connection limits.
fn bind_interface(port, ip) {
	let address = m_take(16);
	store64(address, 2 | ((port >> 8) << 16) | ((port & 255) << 24));
	store64(address + 8, 0);
	let parse = ffi_symbol(libc, "inet_pton");
	if !parse || ffi_call_i32(parse, 2, ip, address + 4, 0, 0, 0) != 1 { return 0; }
	let fd = syscall(41, 2, 0x80801, 0, 0, 0, 0);
	if fd < 0 { return 0; }
	let reuse = m_take(8);
	store64(reuse, 1);
	syscall(3, load64(web_server), 0, 0, 0, 0, 0);
	store64(web_server, fd);
	if syscall(54, fd, 1, 2, reuse, 4, 0) || syscall(49, fd, address, 16, 0, 0, 0) || syscall(50, fd, 64, 0, 0, 0, 0) {
		http_server_stop(web_server);
		return 0;
	}
	return 1;
}

fn serve(port, path) {
	let address = h_getenv("BIND_ADDRESS");
	if !address || m_eq(address, "localhost") { address = "127.0.0.1"; }
	// Cap each upload and the total memory retained for concurrent large bodies.
	m_assert(web_listen(port, 31477760, 33554432, 10000), "Cannot bind loopback port");
	if !m_eq(address, "127.0.0.1") {
		m_assert(bind_interface(port, address), "Cannot bind BIND_ADDRESS. Use an available IPv4 address.");
	}
	// A failed bind must leave the data directory untouched.
	if app_init(path) { return 1; }
	m_print(1, m_cat("Pupler listening on http://", m_cat(address, m_cat(":", m_cat(m_int(port), "/\n")))));
	let mark = m_mark();
	while 1 {
		let timeout = 500;
		if app_tick() { timeout = 5; }
		m_assert(web_poll_begin(timeout), "Poll failed");
		let code = web_next(public_authority, public_origin, 1);
		while code {
			if code == -1 { close_lookup(web_current()); }
			else if code == 200 { serve_request(web_fd()); }
			else { error_reply(web_fd(), code, web_status(code)); }
			web_finish();
			code = web_next(public_authority, public_origin, 1);
		}
		m_reset(mark);
	}
	return 0;
}
