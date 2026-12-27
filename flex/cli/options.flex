import "../model.flex";
import "monolith/internal/host.flex";

global cli_flags = 0;
global cli_words = 0;
global cli_user = 0;
global cli_password = 0;
global cli_base = 0;
global cli_json = 0;
global cli_help = 0;
global cli_wait = 1;

fn cli_word(index) {
	let part = first(cli_words);
	while part && index { part = next(part); index = index - 1; }
	if !part { return ""; }
	return j_value(part);
}

fn cli_expect(count) {
	if m_len(cli_word(count)) || (count && !m_len(cli_word(count - 1))) { return fail(400, "Unexpected or missing argument. See --help."); }
	return 1;
}

fn cli_field(text, from, to) {
	let out = m_slice(text, m_len(text));
	let i = 0;
	while load8(out + i) {
		if load8(out + i) == from { store8(out + i, to); }
		i = i + 1;
	}
	return out;
}

fn cli_parse(argc, argv) {
	cli_flags = j_object();
	cli_words = j_array();
	let i = 1;
	while i < argc {
		let arg = load64(argv + i * 8);
		i = i + 1;
		if m_eq(arg, "--json") { cli_json = 1; }
		else if m_eq(arg, "--help") || m_eq(arg, "-h") { cli_help = 1; }
		else if m_eq(arg, "--no-wait") { cli_wait = 0; }
		else if starts(arg, "--") {
			let n = 2;
			while load8(arg + n) && load8(arg + n) != 61 { n = n + 1; }
			if n == 2 { return fail(400, "Expected a flag name."); }
			let name = cli_field(m_slice(arg + 2, n - 2), 45, 95);
			let value = 0;
			if load8(arg + n) { value = arg + n + 1; }
			else if i < argc && !starts(load64(argv + i * 8), "--") { value = load64(argv + i * 8); i = i + 1; }
			else { return fail(400, m_cat("Missing value for ", arg)); }
			if m_eq(name, "base_url") { cli_base = value; }
			else if !first(cli_words) && m_eq(name, "username") { cli_user = value; }
			else if !first(cli_words) && m_eq(name, "password") { cli_password = value; }
			else if j_get(cli_flags, name) { return fail(400, m_cat("Duplicate flag: ", name)); }
			else { j_add(cli_flags, name, j_text(value)); }
		} else { j_add(cli_words, 0, j_text(arg)); }
	}
	return 1;
}

fn cli_url(input) {
	let url = trim(input);
	let n = m_len(url);
	let prefix = 0;
	if starts(url, "http://") { prefix = 7; }
	if starts(url, "https://") { prefix = 8; }
	while n && load8(url + n - 1) == 47 { n = n - 1; }
	if !prefix || n <= prefix || n > 520 { return fail(400, "Expected an HTTP or HTTPS base URL."); }
	let i = prefix;
	if starts(url + prefix, "[::1]") { i = i + 5; }
	else {
		let label = 0;
		while i < n && load8(url + i) != 58 {
			let c = load8(url + i);
			if c == 46 {
				if !label || load8(url + i - 1) == 45 { return fail(400, "Invalid hostname."); }
				label = 0;
			} else {
				if !(c >= 65 && c <= 90) && !(c >= 97 && c <= 122) && !(c >= 48 && c <= 57) && !(c == 45 && label) {
					return fail(400, "Expected a server origin without a path, credentials or query.");
				}
				label = label + 1;
				if label > 63 { return fail(400, "Invalid hostname."); }
			}
			i = i + 1;
		}
		if !label || load8(url + i - 1) == 45 || i - prefix > 253 { return fail(400, "Invalid hostname."); }
	}
	if i < n {
		if load8(url + i) != 58 { return fail(400, "Invalid hostname."); }
		let port = m_number(m_slice(url + i + 1, n - i - 1));
		if port < 1 || port > 65535 { return fail(400, "Invalid port."); }
	}
	return m_cat(m_slice(url, n), "/");
}

fn cli_config_path() {
	let path = h_getenv("PUPLER_CONFIG_PATH");
	if m_len(path) { return path; }
	let dir = h_getenv("XDG_CONFIG_HOME");
	if !m_len(dir) { dir = m_cat(h_getenv("HOME"), "/.config"); }
	return m_cat(dir, "/pupler/flex.json");
}

fn cli_saved_url() {
	let path = cli_config_path();
	if !h_exists(path) { return 0; }
	let text = h_read(path);
	if h_file_size > 65536 || m_len(text) != h_file_size || !m_utf8(text) { return fail(400, "Invalid CLI config."); }
	let config = j_parse(text);
	if j_kind(config) != 4 || !first(config) || next(first(config)) || j_kind(j_get(config, "baseUrl")) != 2 {
		return fail(400, m_cat("Invalid CLI config file: ", path));
	}
	return j_string(config, "baseUrl");
}

fn cli_save(path, data, size, replace) {
	let tmp = m_cat(path, m_cat(".pupler-", m_int(syscall(39, 0, 0, 0, 0, 0, 0))));
	let fd = syscall(2, tmp, 0xa00c2, 384, 0, 0, 0);
	if fd < 0 { return fail(400, m_cat("Cannot create file: ", path)); }
	let ok = h_write(fd, data, size) == size && !syscall(74, fd, 0, 0, 0, 0, 0);
	if syscall(3, fd, 0, 0, 0, 0, 0) || !ok || syscall(316, -100, tmp, -100, path, !replace, 0) {
		syscall(87, tmp, 0, 0, 0, 0, 0);
		return fail(400, m_cat("Cannot save file. Check permissions and the destination: ", path));
	}
	return 1;
}

fn cli_config(action) {
	if !cli_expect(2 + m_eq(action, "set-url")) || first(cli_flags) { return fail(400, "Unexpected config arguments."); }
	let path = cli_config_path();
	let result = j_object();
	let base = cli_saved_url();
	if problem { return 0; }
	if m_eq(action, "set-url") {
		base = cli_url(cli_word(2));
		if !base { return 0; }
		let config = j_object();
		j_add(config, "baseUrl", j_text(base));
		let content = m_cat(j_encode(config), "\n");
		h_mkdir(h_dir(path));
		if !cli_save(path, content, m_len(content), 1) { return 0; }
	} else if m_eq(action, "clear-url") {
		if h_exists(path) && syscall(87, path, 0, 0, 0, 0, 0) { return fail(400, "Cannot clear config."); }
		base = 0;
	} else if !contains_word("show path get-url", action) { return fail(400, "Unknown config command."); }
	if !m_eq(action, "get-url") { j_add(result, "config_path", j_text(path)); }
	if !m_eq(action, "path") {
		let value = nothing();
		if m_len(base) { value = j_text(base); }
		j_add(result, "base_url", value);
	}
	return result;
}

fn cli_value(name, col, text) {
	let type = type_for(name, col);
	if contains_word("source_id target_client_id lookback_days", col) { type = "int?"; }
	if contains_word("dry_run archive_source delete_source", col) { type = "bool"; }
	if m_eq(col, "role") && m_eq(name, "todo_lists") { type = "int"; }
	if m_eq(text, "null") && (optional(type) || m_eq(col, "password_hash")) { return nothing(); }
	if contains_word("user_ids project_ids client_ids", col) { return split(text, 44); }
	if m_eq(col, "cadence") {
		if m_eq(text, "manual") { return j_number(1); }
		if m_eq(text, "hourly") { return j_number(2); }
		if m_eq(text, "daily") { return j_number(3); }
		if m_eq(text, "weekly") { return j_number(4); }
	}
	if starts(type, "bool") {
		if contains_word("true 1 yes", text) { return boolean(1); }
		if contains_word("false 0 no", text) { return boolean(0); }
		return fail(400, m_cat("Expected true or false for ", col));
	}
	if starts(type, "int") || starts(type, "decimal") {
		let v = j_parse(text);
		if j_kind(v) == 1 || (j_kind(v) == 6 && starts(type, "decimal")) { return v; }
		return fail(400, m_cat("Invalid number for ", col));
	}
	return j_text(text);
}

fn cli_payload(name) {
	let body = j_object();
	if j_get(cli_flags, "data") {
		body = j_parse(field(cli_flags, "data"));
		if j_kind(body) != 4 { return fail(400, "--data expects a JSON object."); }
	}
	let flag = first(cli_flags);
	while flag {
		let col = key(flag);
		let value = j_value(flag);
		if m_eq(col, "api_key_env") && m_eq(name, "external_integrations") {
			col = "api_key";
			value = h_getenv(value);
			if !m_len(value) { return fail(400, "Clockify key environment variable is empty."); }
		}
		if !m_eq(col, "data") {
			if j_get(body, col) { return fail(400, m_cat("Duplicate field: ", col)); }
			let parsed = cli_value(name, col, value);
			if !parsed { return 0; }
			j_add(body, col, parsed);
		}
		flag = next(flag);
	}
	return body;
}

fn cli_query(path) {
	let out = m_buffer();
	m_text(out, path);
	let flag = first(cli_flags);
	if flag { m_text(out, "?"); }
	while flag {
		m_text(out, enc_url_component(key(flag)));
		m_text(out, "=");
		m_text(out, enc_url_component(j_value(flag)));
		flag = next(flag);
		if flag { m_text(out, "&"); }
	}
	return m_data(out);
}
