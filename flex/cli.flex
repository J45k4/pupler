import "cli/tracker.flex";

fn cli_usage() {
	m_print(1, "pupler-cli [--base-url URL] RESOURCE COMMAND [ID] [--field VALUE] [--json]\n");
	m_print(1, "Commands    list, get, create, update, replace, delete\n");
	m_print(1, "Puplerbar   pupler-cli tracker (JSON lines on stdin and stdout)\n");
	m_print(1, "Credentials PUPLER_API_KEY or PUPLER_USERNAME and PUPLER_PASSWORD\n");
	m_print(1, "Default     http://127.0.0.1:5995/\n\n");
	let name = j_string(routes, cli_word(0));
	if m_len(name) {
		let col = first(split(resource_info(name, "writable"), 32));
		while col {
			let type = type_for(name, j_value(col));
			if starts(type, "int") {
				if optional(type) { type = "integer|null"; } else { type = "integer"; }
			}
			let flag = cli_field(j_value(col), 95, 45);
			m_print(1, m_cat("  --", m_cat(flag, m_cat(" <", m_cat(type, ">\n")))));
			col = next(col);
		}
		if m_eq(name, "inventory_items") {
			m_print(1, "\npupler-cli inventory-items update 7 --product-id 42\npupler-cli inventory-items update 7 --receipt-item-id null\npupler-cli inventory-items update 7 --expires-at 2026-05-01T00:00:00.000Z\n");
		}
	} else {
		m_print(1, "Resources\n");
		let entry = first(resources);
		while entry {
			m_print(1, m_cat("  ", m_cat(field(entry, "path"), "\n")));
			entry = next(entry);
		}
	}
	m_print(1, "\nFurther commands\n");
	m_print(1, "  config show | path | get-url | set-url URL | clear-url\n  time-entries start [--project-id ID] [--description TEXT]\n  time-entries stop ID [--ended-at ISO]\n");
	m_print(1, "  projects merge <keeper-id> --source-id <integer> [--archive-source true]\n  products picture upload ID --file FILE\n  receipts picture get ID --output NEW_FILE\n");
	m_print(1, "  shopping-lists share ID --username NAME --role editor\n  spending list [--range all]\n  time-report list [--from ISO --to ISO]\n");
	m_print(1, "  integrations clockify configure --workspace-id ID --api-key-env VAR\n  imports clockify schedule --name NAME --integration-id ID [--cadence daily]\n  imports clockify run --schedule-id ID [--no-wait]\n\n");
	m_print(1, "Use --data with a JSON object for nested input. Use RESOURCE --help for field flags.\n");
	return 0;
}

fn cli_id(text) {
	let value = m_number(text);
	if value <= 0 || value > 9007199254740991 { return fail(400, "Expected a positive record ID."); }
	return m_int(value);
}

fn cli_clockify(command) {
	let action = cli_word(2);
	if !cli_expect(3) || !m_eq(cli_word(1), "clockify") { return fail(400, "Expected a Clockify command."); }
	if m_eq(command, "integrations") && m_eq(action, "configure") {
		let body = cli_payload("external_integrations");
		if !body { return 0; }
		if !j_get(body, "name") { j_add(body, "name", j_text("default")); }
		return cli_call("POST", "external-integrations/clockify", body);
	}
	if !m_eq(command, "imports") { return fail(400, "Expected clockify configure."); }
	if m_eq(action, "schedule") {
		let body = cli_payload("import_schedules");
		if !body { return 0; }
		if !j_get(body, "cadence") { j_add(body, "cadence", j_number(1)); }
		if !j_get(body, "timezone") { j_add(body, "timezone", j_text("UTC")); }
		return cli_call("POST", "import-schedules", body);
	}
	if !m_eq(action, "run") { return fail(400, "Expected clockify schedule or run."); }
	let id = cli_id(field(cli_flags, "schedule_id"));
	if !id { return 0; }
	let job = cli_call("POST", m_cat("import-schedules/", m_cat(id, "/run")), j_object());
	if !job || !cli_wait { return job; }
	let path = m_cat("jobs/", field(job, "id"));
	let mark = m_mark();
	while job && j_integer(job, "status") < 3 {
		m_reset(mark);
		h_sleep(1000);
		job = cli_call("GET", path, 0);
	}
	if j_integer(job, "status") == 4 { return fail(500, field(job, "error_message")); }
	return job;
}

fn cli_picture(name, path) {
	let many = contains_word("inventory_items recipes", name);
	if !many && !contains_word("products receipts", name) { return fail(400, "This resource has no pictures."); }
	let action = cli_word(2);
	let id = cli_id(cli_word(3));
	if !id { return 0; }
	let suffix = "/picture";
	if many { suffix = "/pictures"; }
	path = m_cat(path, m_cat("/", m_cat(id, suffix)));
	if many && m_eq(action, "list") && cli_expect(4) { return cli_call("GET", path, 0); }
	if m_eq(action, "upload") && cli_expect(4) { return cli_upload(path, field(cli_flags, "file")); }
	if !cli_expect(4 + many) { return 0; }
	if many { path = m_cat(path, m_cat("/", cli_id(cli_word(4)))); }
	if m_eq(action, "get") { return cli_download(path, field(cli_flags, "output")); }
	if m_eq(action, "delete") { return cli_call("DELETE", path, 0); }
	return fail(400, "Unknown picture command.");
}

fn cli_resource(path, action) {
	if contains_word("integrations imports", path) { return cli_clockify(path); }
	let name = j_string(routes, path);
	if !m_len(name) && !contains_word("time-report spending product-stats time-quick-actions", path) { return fail(400, "Unknown resource."); }
	if m_eq(action, "picture") { return cli_picture(name, path); }
	if m_eq(action, "list") && cli_expect(2) { return cli_call("GET", cli_query(path), 0); }
	if m_eq(action, "create") && cli_expect(2) { return cli_call("POST", path, cli_payload(name)); }
	if m_eq(name, "time_entries") && m_eq(action, "start") && cli_expect(2) {
		return cli_call("POST", "time-entries/start", cli_payload(name));
	}
	if !cli_expect(3) { return 0; }
	let id = cli_id(cli_word(2));
	if !id { return 0; }
	path = m_cat(path, m_cat("/", id));
	if m_eq(action, "get") { return cli_call("GET", cli_query(path), 0); }
	if m_eq(action, "delete") {
		if first(cli_flags) { return fail(400, "Unexpected flags for delete."); }
		cli_call("DELETE", path, 0);
		let result = j_object();
		j_add(result, "id", j_number(m_number(id)));
		j_add(result, "ok", boolean(!problem));
		return result;
	}
	if m_eq(action, "update") { return cli_call("PATCH", path, cli_payload(name)); }
	if m_eq(action, "replace") { return cli_call("PUT", path, cli_payload(name)); }
	if m_eq(name, "time_entries") && m_eq(action, "stop") { return cli_call("POST", m_cat(path, "/stop"), cli_payload(name)); }
	if m_eq(name, "projects") && m_eq(action, "merge") { return cli_call("POST", m_cat(path, "/merge"), cli_payload(name)); }
	if is_list(name) && m_eq(action, "share") { return cli_call("POST", m_cat(path, "/members"), cli_payload(name)); }
	return fail(400, "Unknown resource command.");
}

fn cli_safe(text) {
	let i = 0;
	while load8(text + i) {
		let c = load8(text + i);
		if c < 32 || c == 127 { return j_encode(j_text(text)); }
		i = i + 1;
	}
	return text;
}

fn cli_display(node) {
	if j_kind(node) == 2 {
		let text = j_value(node);
		if key(node) && m_len(key(node)) > 3 && m_eq(key(node) + m_len(key(node)) - 3, "_at") {
			let ms = instant(text);
			if valid_instant(ms) { return date_part(ms, "%-d.%-m.%04Y %H:%M:%S", 1); }
		}
		return cli_safe(text);
	}
	return j_encode(node);
}

fn cli_print(result) {
	if cli_json {
		let text = m_cat(j_encode(result), "\n");
		return h_write(1, text, m_len(text));
	}
	if j_kind(result) == 3 {
		let row = first(result);
		if !row { return m_print(1, "No rows.\n"); }
		while row {
			cli_print(row);
			if next(row) { m_print(1, "\n"); }
			row = next(row);
		}
	} else if j_kind(result) == 4 {
		let col = first(result);
		while col {
			m_print(1, m_cat(cli_safe(key(col)), m_cat(": ", m_cat(cli_display(col), "\n"))));
			col = next(col);
		}
	} else if j_kind(result) { m_print(1, m_cat(cli_display(result), "\n")); }
	return 0;
}

fn main(argc, argv) {
	h_environment(argc, argv);
	libc = ffi_open("libc.so.6");
	if argc == 2 && m_eq(load64(argv + 8), "tracker") { return tracker_main(); }
	init_manifest();
	init_resources();
	let result = 0;
	if cli_parse(argc, argv) {
		let name = cli_word(0);
		let action = cli_word(1);
		if cli_help || !m_len(name) || !m_len(action) || m_eq(name, "help") || m_eq(action, "help") { return cli_usage(); }
		if m_eq(name, "config") { result = cli_config(action); }
		else if cli_connect() { result = cli_resource(name, action); cli_disconnect(); }
	}
	if problem { m_print(2, m_cat(cli_safe(problem), "\n")); return 1; }
	if !result { return 1; }
	cli_print(result);
	return 0;
}
