import "credentials.flex";

// setenv may replace TZ in the original environment passed to main.
// Capture the starting value before the first local report or schedule.
global default_zone = 0;

fn integration_config(row) {
	let stored = j_parse(field(row, "config_json"));
	return project_fields(stored, "workspace_id api_base_url reports_base_url");
}

fn integration_info(row) {
	let out = project_fields(row, "id name provider status created_at updated_at");
	j_add(out, "config", integration_config(row));
	j_add(out, "credentials_configured", boolean(m_len(field(row, "credentials_encrypted_json"))));
	return out;
}

fn provider_url(text) {
	let url = trim(text);
	let n = m_len(url);
	if !n || n > 1024 || !valid_callback(url) { return 0; }
	let i = 0;
	while i < n {
		if load8(url + i) == 63 { return 0; }
		i = i + 1;
	}
	while n && load8(url + n - 1) == 47 { n = n - 1; }
	return m_slice(url, n);
}

fn integration_url(body, prior, name, fallback) {
	let url = field(prior, name);
	if !m_len(url) { url = fallback; }
	if j_get(body, name) {
		url = j_string(body, name);
		if !m_len(url) { url = fallback; }
	}
	let value = provider_url(url);
	if !value { return field_error(name); }
	if m_len(field(prior, name)) && !m_eq(field(prior, name), value) && !j_get(body, "api_key") {
		return fail(400, "Provide the API key again when changing the provider address.");
	}
	return value;
}

fn configure_integration(id, body) {
	if !admin() || !session { return denied(); }
	let table = "external_integrations";
	let raw = raw_by_id(table, id);
	if id && !raw { return missing(); }
	if id && j_get(body, "status") {
		if !only_fields(body, "status") || !contains_word("1 2", field(body, "status")) || j_kind(j_get(body, "status")) != 1 { return field_error("status"); }
		let row = record(table, raw);
		put(row, "status", j_number(j_integer(body, "status")));
		if !save(table, raw, row) { return 0; }
		return integration_info(row);
	}
	if !only_fields(body, "name workspace_id api_key api_base_url reports_base_url") { return 0; }
	let name = "default";
	if raw { name = word(raw, 2); }
	if j_get(body, "name") { name = trim(j_string(body, "name")); }
	if !m_len(name) || m_len(name) > 200 { return field_error("name"); }
	let existing = by_value(table, "name", name, 1);
	if id && existing && existing != raw { return fail(409, "That integration name is taken."); }
	if !id { raw = existing; }
	let row = record(table, raw);
	if !row { row = j_object(); }
	let prior = integration_config(row);
	let workspace = trim(j_string(body, "workspace_id"));
	if !m_len(workspace) || m_len(workspace) > 300 || m_eq(workspace, ".") || m_eq(workspace, "..") { return field_error("workspace_id"); }
	let config = j_object();
	j_add(config, "workspace_id", j_text(workspace));
	j_add(config, "api_base_url", j_text(integration_url(body, prior, "api_base_url", "https://api.clockify.me/api/v1")));
	j_add(config, "reports_base_url", j_text(integration_url(body, prior, "reports_base_url", "https://reports.api.clockify.me/v1")));
	if problem { return 0; }
	if !id || j_get(body, "api_key") {
		let secret = trim(j_string(body, "api_key"));
		if !valid_api_secret(secret) { return field_error("api_key"); }
		let envelope = seal_credentials(secret);
		if !envelope { return 0; }
		put(row, "credentials_encrypted_json", j_text(envelope));
	}
	if !id { put(row, "status", j_number(1)); }
	put(row, "provider", j_number(1));
	put(row, "name", j_text(name));
	put(row, "config_json", j_text(j_encode(config)));
	if !save(table, raw, row) { return 0; }
	return integration_info(row);
}

fn zone_exists(name) {
	if !m_len(name) || m_len(name) > 120 || load8(name) == 47 { return 0; }
	let i = 0;
	while load8(name + i) {
		let c = load8(name + i);
		if base64_digit(c) < 0 && c != 43 && c != 47 { return 0; }
		i = i + 1;
	}
	let fd = syscall(2, m_cat("/usr/share/zoneinfo/", name), 0x80000, 0, 0, 0, 0);
	if fd < 0 { return 0; }
	let header = m_take(8);
	let size = syscall(0, fd, header, 4, 0, 0, 0);
	syscall(3, fd, 0, 0, 0, 0, 0);
	return size == 4 && m_eq(m_slice(header, 4), "TZif");
}

fn set_zone(name) {
	let error = 0;
	if name { error = ffi_call_i32(ffi_symbol(libc, "setenv"), "TZ", name, 1, 0, 0, 0); }
	else { error = ffi_call_i32(ffi_symbol(libc, "unsetenv"), "TZ", 0, 0, 0, 0, 0); }
	ffi_call(ffi_symbol(libc, "tzset"), 0, 0, 0, 0, 0, 0);
	if error { return fail(500, "Could not set the schedule time zone."); }
	return 1;
}

fn zone_offset(ms) {
	let seconds = m_take(8);
	store64(seconds, ms / 1000);
	let parts = m_take(64);
	if !ffi_call(ffi_symbol(libc, "localtime_r"), seconds, parts, 0, 0, 0, 0) { return fail(400, "Invalid local time."); }
	return load64(parts + 40) * 1000;
}

// Hourly schedules advance in elapsed time. Daily and weekly schedules
// repeat at the same local time, preserving the previous offset on a fold
// and moving forward across a gap. Never yield with the process zone set.
fn next_run(ms, cadence, timezone) { return advance_run(ms, cadence, timezone, 1); }

fn advance_run(ms, cadence, timezone, intervals) {
	if cadence == 1 { return ms; }
	if cadence == 2 { return ms + 3600000 * intervals; }
	if !zone_exists(timezone) { return field_error("timezone"); }
	if !set_zone(timezone) { return 0; }
	let preferred = zone_offset(ms);
	let target = ms + preferred + 86400000 * intervals;
	if cadence == 4 { target = target + 518400000 * intervals; }
	let offset = preferred;
	let nearest = 0;
	let distance = 9223372036854775807;
	let i = 0;
	while i < 4 {
		if i { offset = zone_offset(target + (i - 2) * 129600000); }
		let candidate = target - offset;
		let delta = zone_offset(candidate) - offset;
		if delta >= 0 && (delta < distance || (delta == distance && candidate < nearest)) {
			nearest = candidate;
			distance = delta;
		}
		if !delta && !i { i = 4; }
		i = i + 1;
	}
	set_zone(default_zone);
	if !nearest { return field_error("next_run_at"); }
	return nearest;
}

fn schedule_filters(input, params) {
	let keys = first(split("user_ids project_ids client_ids", 32));
	while keys {
		let name = j_value(keys);
		let source = j_get(input, name);
		if source {
			if j_kind(source) != 3 { return field_error(name); }
			let values = j_array();
			let item = first(source);
			while item {
				if j_kind(item) != 2 || m_len(j_value(item)) > 300 { return field_error(name); }
				let value = trim(j_value(item));
				if m_len(value) { j_add(values, 0, j_text(value)); }
				item = next(item);
			}
			put(params, name, values);
		}
		set_default(params, name, j_array());
		keys = next(keys);
	}
	let days = j_get(input, "lookback_days");
	if days {
		if j_kind(days) != 0 && (j_kind(days) != 1 || j_value(days) < 1 || j_value(days) > 100000) { return field_error("lookback_days"); }
		put(params, "lookback_days", j_new(j_kind(days), j_value(days)));
	}
	set_default(params, "lookback_days", j_number(14));
	let target = j_get(input, "target_client_id");
	if target {
		if j_kind(target) != 0 && (j_kind(target) != 1 || !raw_by_id("clients", j_value(target))) { return field_error("target_client_id"); }
		put(params, "target_client_id", j_new(j_kind(target), j_value(target)));
	}
	set_default(params, "target_client_id", nothing());
	if j_get(input, "dry_run") {
		if j_kind(j_get(input, "dry_run")) != 5 { return field_error("dry_run"); }
		put(params, "dry_run", boolean(truth(input, "dry_run")));
	}
	set_default(params, "dry_run", boolean(0));
	return !problem;
}

fn configure_schedule(id, body) {
	if !admin() || !session { return denied(); }
	if !only_fields(body, "integration_id name cadence timezone lookback_days dry_run target_client_id user_ids client_ids project_ids next_run_at status") { return 0; }
	if !first(body) { return fail(400, "Provide schedule settings."); }
	let table = "import_schedules";
	let raw = raw_by_id(table, id);
	if id && !raw { return missing(); }
	let row = record(table, raw);
	if !raw {
		row = j_object();
		j_add(row, "type", j_number(1));
		j_add(row, "status", j_number(1));
		j_add(row, "timezone", j_text("UTC"));
	}
	let col = first(body);
	while col {
		let name = key(col);
		if contains_word("integration_id name cadence timezone next_run_at status", name) {
			let value = checked(table, name, col);
			if !value { return 0; }
			put(row, name, value);
		}
		col = next(col);
	}
	let integration = get("external_integrations", j_integer(row, "integration_id"));
	if !integration || j_integer(integration, "provider") != 1 { return field_error("integration_id"); }
	if !m_len(field(row, "name")) || m_len(field(row, "name")) > 200 { return field_error("name"); }
	if !contains_word("1 2", field(row, "status")) { return field_error("status"); }
	let cadence = j_integer(row, "cadence");
	let zone = field(row, "timezone");
	if cadence < 1 || cadence > 4 { return field_error("cadence"); }
	if !zone_exists(zone) { return field_error("timezone"); }
	if cadence != 1 && !m_len(field(row, "next_run_at")) {
		let next = next_run(wall_ms(), cadence, zone);
		if problem { return 0; }
		put(row, "next_run_at", j_text(iso(next)));
	}
	let params = j_object();
	if raw {
		params = j_parse(field(row, "params_json"));
		if j_kind(params) != 4 { return fail(400, "Invalid stored schedule settings."); }
	}
	if !schedule_filters(body, params) { return 0; }
	put(row, "params_json", j_text(j_encode(params)));
	if !save(table, raw, row) { return 0; }
	if !raw { status = 201; }
	last_scan = 0;
	return get(table, ident(row));
}
