import "options.flex";
import "http/client.flex";

global cli_auth = 0;
global cli_session = 0;
global cli_timeout = 30000;

fn cli_request(method, path, type, body, size) {
	if problem { return 0; }
	let url = m_cat(cli_base, m_cat("api/", path));
	let headers = "Accept: application/json";
	if type { headers = m_cat(headers, m_cat("\r\nContent-Type: ", type)); }
	if cli_auth { headers = m_cat(headers, m_cat("\r\n", cli_auth)); }
	let options = http_client_options();
	if !options { return fail(500, "HTTP client unavailable."); }
	store64(options, cli_timeout);
	store64(options + 8, 67108863);
	store64(options + 16, 0);
	let r = http_client_start(method, url, headers, body, size, options);
	http_client_options_free(options);
	if !r { return fail(400, "Invalid request or base URL."); }
	if http_client_wait(r) < 0 {
		fail(500, m_cat("Request failed: ", http_client_error(r)));
		http_client_free(r);
		return 0;
	}
	let code = http_client_status(r);
	if code < 200 || code >= 300 {
		let message = "";
		if http_client_size(r) < 65536 && m_utf8(http_client_data(r)) { message = j_string(j_parse(http_client_data(r)), "error"); }
		if !m_len(message) { message = m_cat("HTTP ", m_int(code)); }
		http_client_free(r);
		return fail(code, message);
	}
	return r;
}

fn cli_response(r) {
	if !r { return 0; }
	let result = nothing();
	if http_client_status(r) != 204 {
		let text = http_client_data(r);
		if http_client_size(r) >= 8388608 || m_len(text) != http_client_size(r) || !m_utf8(text) { result = 0; }
		else { result = j_parse(text); }
		if !result { fail(500, "Expected a JSON response."); }
	}
	http_client_free(r);
	return result;
}

fn cli_call(method, path, body) {
	let value = 0;
	if body { value = bounded_json(body); }
	return cli_response(cli_request(method, path, "application/json", value, m_len(value)));
}

fn cli_origin(base) {
	cli_base = cli_url(base);
	if problem { return 0; }
	if !starts(cli_base, "https://") && !starts(cli_base, "http://127.0.0.1:") && !starts(cli_base, "http://localhost:") &&
		!m_eq(cli_base, "http://localhost/") && !m_eq(cli_base, "http://127.0.0.1/") && !starts(cli_base, "http://[::1]:") && !m_eq(cli_base, "http://[::1]/") {
		return fail(400, "Use HTTPS outside localhost.");
	}
	return 1;
}

fn cli_connect() {
	if !cli_base { cli_base = h_getenv("PUPLER_BASE_URL"); }
	if !m_len(cli_base) { cli_base = cli_saved_url(); }
	if !m_len(cli_base) { cli_base = "http://127.0.0.1:5995"; }
	if !cli_origin(cli_base) { return 0; }
	let key = h_getenv("PUPLER_API_KEY");
	if !cli_user && !cli_password && m_len(key) {
		let i = 0;
		while load8(key + i) {
			if !enc_unreserved(load8(key + i)) { return fail(400, "Invalid PUPLER_API_KEY."); }
			i = i + 1;
		}
		cli_auth = m_cat("Authorization: Bearer ", key);
		return 1;
	}
	if !cli_user { cli_user = h_getenv("PUPLER_USERNAME"); }
	if !cli_password { cli_password = h_getenv("PUPLER_PASSWORD"); }
	if !m_len(cli_user) || !m_len(cli_password) { return fail(401, "Set PUPLER_API_KEY or PUPLER_USERNAME and PUPLER_PASSWORD."); }
	let auth = j_object();
	j_add(auth, "username", j_text(cli_user));
	j_add(auth, "password", j_text(cli_password));
	let body = bounded_json(auth);
	let r = cli_request("POST", "auth/login", "application/json", body, m_len(body));
	if !r { return 0; }
	let cookie = j_value(first(split(http_client_header(r, "Set-Cookie"), 59)));
	http_client_free(r);
	if !starts(cookie, "pupler_flex_session=") && !starts(cookie, "pupler_session=") { return fail(401, "Missing session cookie."); }
	cli_auth = m_cat("Cookie: ", cookie);
	cli_session = 1;
	return 1;
}

fn cli_disconnect() {
	if cli_session {
		let error = problem;
		problem = 0;
		cli_call("POST", "auth/logout", j_object());
		if problem { m_print(2, "Could not end the temporary CLI session.\n"); }
		problem = error;
	}
	return 0;
}

fn cli_media_type(filename) {
	let n = m_len(filename);
	while n && load8(filename + n - 1) != 46 { n = n - 1; }
	if !n { return fail(400, "An image extension is required."); }
	let ext = filename + n;
	if hc_equal(ext, "jpg") || hc_equal(ext, "jpeg") { return "image/jpeg"; }
	if hc_equal(ext, "png") { return "image/png"; }
	if hc_equal(ext, "gif") { return "image/gif"; }
	if hc_equal(ext, "webp") { return "image/webp"; }
	if hc_equal(ext, "avif") { return "image/avif"; }
	return fail(400, "Unsupported image extension.");
}

fn cli_upload(path, file) {
	if !m_len(file) || !h_exists(file) { return fail(400, "Use --file with an existing image."); }
	let name = file;
	let i = 0;
	while load8(file + i) {
		let c = load8(file + i);
		if c == 47 { name = file + i + 1; }
		if c < 32 || c == 34 || c == 92 || c == 127 { return fail(400, "Invalid image filename."); }
		i = i + 1;
	}
	let type = cli_media_type(name);
	if !type { return 0; }
	let bytes = h_read(file);
	if !h_file_size || h_file_size > 10485760 { return fail(400, "Expected a non-empty image up to 10 MiB."); }
	let random = m_take(16);
	if syscall(318, random, 16, 0, 0, 0, 0) != 16 { return fail(500, "Could not create an upload boundary."); }
	let boundary = m_cat("pupler-", m_cat(m_int(load64(random) & 0x7fffffffffffffff), m_int(load64(random + 8) & 0x7fffffffffffffff)));
	let b = h_buffer();
	h_text(b, m_cat("--", boundary));
	h_text(b, "\r\nContent-Disposition: form-data; name=\"file\"; filename=\"");
	h_text(b, name);
	h_text(b, "\"\r\nContent-Type: ");
	h_text(b, type);
	h_text(b, "\r\n\r\n");
	h_append(b, bytes, h_file_size);
	h_text(b, m_cat("\r\n--", m_cat(boundary, "--\r\n")));
	return cli_response(cli_request("POST", path, m_cat("multipart/form-data; boundary=", boundary), h_data(b), h_size(b)));
}

fn cli_download(path, file) {
	if !m_len(file) { return fail(400, "Use --output with a new filename."); }
	let r = cli_request("GET", path, 0, 0, 0);
	if !r { return 0; }
	let result = j_object();
	if cli_save(file, http_client_data(r), http_client_size(r), 0) {
		j_add(result, "output_path", j_text(file));
		j_add(result, "content_type", j_text(m_cat("", http_client_header(r, "Content-Type"))));
		j_add(result, "size", j_number(http_client_size(r)));
		if !cli_json { m_print(1, m_cat("Saved picture to ", m_cat(file, "\n"))); }
	}
	http_client_free(r);
	return result;
}
