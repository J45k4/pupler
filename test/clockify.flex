import "support/server.flex";
import "support/openssl.flex";
import "support/loopback.flex";

fn integration_path() { return "/api/external-integrations/clockify"; }
fn options_path() { return "/api/external-integrations/1/clockify-options"; }
fn schedule_path() { return "/api/import-schedules/1"; }
fn api_secret() { return "synthetic-clockify-secret"; }
fn integration() {
	let data = pair("name", j_text("Fixture"), "workspace_id", j_text("fixture"));
	return add(data, "api_key", j_text(api_secret()));
}
fn clockify_config() {
	let config = pair("api_base_url", j_text(m_cat(peer_url, "/api")), "reports_base_url", j_text(m_cat(peer_url, "/reports")));
	return add(config, "workspace_id", j_text("fixture"));
}
fn encrypted_settings() { return obj("PUPLER_ENCRYPTION_KEY", j_text(standard_base64(binary(random_bytes(32), 32)))); }
fn configure_clockify(recurring) {
	open_peer();
	let settings = add(encrypted_settings(), "PUPLER_DISABLE_JOB_WORKER", j_text("false"));
	if recurring { add(settings, "PUPLER_FLEX_JOBS", j_text("1")); }
	setup_with(settings);
	let response = api("POST", integration_path(), merge(integration(), clockify_config()), 200);
	expect(response, "id", j_number(1));
	return response;
}
fn provider_request(pending, method, key) {
	let req = await_peer(pending);
	str_eq(http_request_method(req), method);
	check(m_eq(http_request_header(req, "X-Api-Key"), key), "Bad outbound Clockify API key");
	return req;
}
fn provider_users(pending, key, page) {
	let req = provider_request(pending, "GET", key);
	str_eq(http_request_path(req), "/api/workspaces/fixture/users");
	let query = m_cat("?", http_request_query(req));
	str_eq(param(query, "page"), m_int(page));
	str_eq(param(query, "page-size"), "200");
	return req;
}
fn lookup(path, key) {
	let pending = start_request("GET", path, 0, 0);
	provider_users(pending, key, 1);
	respond_json(json("[{\"id\":\"c2\",\"email\":\"fixture@example.test\"},{\"id\":\"c1\",\"name\":\"Alice\"}]"));
	return require_status(finish_request(pending), 200);
}

// Fixed v1 test vector produced by the former JavaScript implementation,
// using bytes 0..31 as the test key and the 12-byte IV "fixture-0001".
fn legacy_clockify() {
	let envelope = h_cat(
		"{\"version\":1,\"algorithm\":\"aes-256-gcm\",\"iv\":\"Zml4dHVyZS0wMDAx\",",
		"\"tag\":\"Jwl3ZuvEhiUQyZOSdX254g==\",\"ciphertext\":\"EIBLeFDLRZCxQ6Bk/PL/RxKVF+EuQ7J+aw==\"}"
	);
	let insert = h_cat(
		"INSERT INTO external_integrations(name, provider, status, config_json, credentials_encrypted_json, ",
		"created_at, updated_at) VALUES ('Legacy',1,1,'"
	);
	let values = h_cat3(j_encode(clockify_config()), "','", envelope);
	new_sql(sqlite_file());
	sql(h_cat3(insert, values, "','2026-03-01T10:00:00Z','2026-03-01T10:00:00Z');"));
	close_sql();
	let path = temp("compat.flexdb");
	success(convert(sqlite_file(), path, 0));
	launch(path, obj("PUPLER_ENCRYPTION_KEY", j_text("AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=")), 0);
	let reply = request("POST", "/api/auth/setup", credentials(), 0);
	require_status(reply, 201);
	cookie = session_of(reply);
	return 1;
}
fn no_plaintext(path, secret) {
	let data = h_read(path);
	let memmem = ffi_symbol(ffi_open("libc.so.6"), "memmem");
	check(memmem, "Cannot scan binary data");
	return check(!ffi_call(memmem, data, h_file_size, secret, m_len(secret), 0, 0), "Found plaintext credentials on disk");
}
fn stream_event(stream, name) {
	let deadline = net_now() + 6000;
	while net_now() < deadline {
		if http_client_step(stream) < 0 { check(0, http_client_error(stream)); }
		if http_client_size(stream) && h_has(http_client_data(stream), name) {
			return check(http_client_status(stream) == 200, "Expected HTTP 200 on the event stream");
		}
		h_sleep(1);
	}
	return check(0, m_cat("Missing stream notification ", name));
}
fn report_request(page) {
	let req = provider_request(0, "POST", api_secret());
	str_eq(http_request_path(req), "/reports/workspaces/fixture/reports/detailed");
	let report = json(peer_data(req));
	expect(report, "detailedFilter.page", j_number(page));
	expect(report, "detailedFilter.pageSize", j_number(1000));
	return report;
}
fn run_schedule(code) { return api("POST", m_cat(schedule_path(), "/run"), j_object(), code); }
fn job_path(job) { return path_id("/api/jobs", job); }
fn completed_job(job, expected) {
	let deadline = net_now() + 5000;
	while net_now() < deadline {
		let row = get(job_path(job));
		let status = int_at(row, "status");
		if status == 3 || status == 4 {
			expect(row, "status", j_number(expected));
			return row;
		}
		h_sleep(20);
	}
	return check(0, "Import did not complete");
}
fn report_entry(revised) {
	let entry = json(h_cat(
		"{\"id\":\"time-1\",\"description\":\"Planning\",\"timeInterval\":{\"start\":\"2026-03-03T09:00:00+02:00\",",
		"\"end\":\"2026-03-03T11:35:00+02:00\"}}"
	));
	let project = json("{\"id\":\"p1\",\"name\":\"Launch\",\"clientId\":\"c1\",\"clientName\":\"Studio\"}");
	if revised {
		project = replace(project, "name", j_text("Launch 2"));
		entry = replace(entry, "description", j_text("Revised"));
	}
	add(entry, "project", project);
	return add(entry, "user", json("{\"id\":\"u1\",\"name\":\"Alex\",\"email\":\"alex@example.test\"}"));
}
fn finish_report(job, revised) {
	let entry = report_entry(revised);
	let start = at(entry, "timeInterval.start");
	let running = pair("id", j_text("still-running"), "timeInterval", obj("start", start));
	let wrong = pair("start", at(entry, "timeInterval.end"), "end", start);
	let invalid = pair("id", j_text("invalid"), "timeInterval", wrong);
	let rows = one(entry);
	add(rows, 0, merge(entry, running));
	add(rows, 0, merge(entry, invalid));
	let i = 0;
	while i < 997 {
		let ignored = pair("id", j_text(m_cat("skip", m_int(i))), "userId", j_text("other"));
		add(rows, 0, add(ignored, "start", start));
		i = i + 1;
	}
	respond_json(obj("timeentries", rows));
	report_request(2);
	respond_json(obj("timeentries", one(replace(entry, "id", j_text("time-2")))));
	return completed_job(job, 3);
}
fn rerun_report(revised) {
	let job = run_schedule(202);
	report_request(1);
	return finish_report(job, revised);
}

fn run_clockify() {
	if begin_case("native / Clockify integration credentials are protected, settings and schedules are admin-only, recurring times are normalized") {
		setup_with(encrypted_settings());
		let other = other_member();
		http("POST", integration_path(), integration(), cookie_header(other), 403);
		let response = api("POST", integration_path(), integration(), 200);
		has(response, json("{\"provider\":1,\"status\":1,\"config\":{\"workspace_id\":\"fixture\"},\"credentials_configured\":true}"));
		check(!h_has(j_encode(response), api_secret()), "Exposed credentials in integration response");
		let details = path_id("/api/external-integrations", response);
		api("PATCH", details, json("{\"workspace_id\":\"fixture\",\"api_base_url\":\"https://different.invalid\"}"), 400);
		expect(patch(details, json("{\"name\":\"Other\",\"workspace_id\":\"fixture\"}")), "name", j_text("Other"));
		http("GET", details, 0, cookie_header(other), 404);
		expect(get("/api/external-integrations"), "0.credentials_encrypted_json", 0);
		api("GET", "/api/external-integrations?credentials_encrypted_json=x", 0, 400);
		expect(patch(details, obj("status", j_number(2))), "status", j_number(2));
		expect(patch(details, obj("status", j_number(1))), "status", j_number(1));
		let config = json("{\"name\":\"Daily\",\"cadence\":3,\"timezone\":\"Europe/Helsinki\",\"dry_run\":true,\"client_ids\":[\" c1 \"]}");
		add(config, "integration_id", j_get(response, "id"));
		http("POST", "/api/import-schedules", config, cookie_header(other), 403);
		let invalid = j_first(json(
			"[{\"timezone\":\"Not/AZone\"},{\"lookback_days\":0},{\"cadence\":0},{\"integration_id\":67},{\"user_ids\":[1]},{\"target_client_id\":77}]"
		));
		while invalid {
			api("POST", "/api/import-schedules", merge(config, invalid), 400);
			invalid = j_next(invalid);
		}
		let schedule = create("/api/import-schedules", config);
		has(json(text_at(schedule, "params_json")), json("{\"lookback_days\":14,\"dry_run\":true,\"client_ids\":[\"c1\"]}"));
		check(dt_instant(text_at(schedule, "next_run_at")) - dt_wall_ms() > 22 * 3600000, "Expected next daily run");
		let update = patch(
			path_id("/api/import-schedules", schedule),
			json("{\"lookback_days\":null,\"next_run_at\":\"2026-03-29T04:30:00+03:00\",\"status\":2}")
		);
		expect(json(text_at(update, "params_json")), "lookback_days", j_nothing());
		expect(update, "next_run_at", j_text("2026-03-29T01:30:00.000Z"));
		expect(update, "status", j_number(2));
		stop_server();
		no_plaintext(db_file, api_secret());
		finish_case();
	}
	if begin_case("native / Clockify workspace user lookup opens both legacy and native AES-GCM envelopes and fails closed on a wrong key") {
		open_peer();
		legacy_clockify();
		let users = lookup(options_path(), "from-sqlite");
		equal(project_values(j_get(users, "users"), "id"), json("[\"c1\",\"c2\"]"));
		api("POST", integration_path(), merge(integration(), clockify_config()), 200);
		let path = "/api/external-integrations/2/clockify-options";
		lookup(path, api_secret());
		stop_server();
		launch(db_file, encrypted_settings(), port);
		api("GET", path, 0, 500);
		check(!peer_next(20), "Sent a provider request after decryption failed");
		finish_case();
	}
	if begin_case("native / Clockify jobs keep serving requests, paginate, filter, dry-run, publish progress, rerun and recover from failures") {
		configure_clockify(0);
		let schedule = json("{\"integration_id\":1,\"name\":\"Manual\",\"cadence\":1,\"user_ids\":[\"u1\"],\"dry_run\":true}");
		expect(create("/api/import-schedules", schedule), "id", j_number(1));
		let events = start_request("GET", "/api/jobs/events", 0, 0);
		stream_event(events, "event: ready");
		let first = run_schedule(202);
		expect(first, "status", j_number(1));
		stream_event(events, "event: job");
		http_client_free(events);
		report_request(1);
		expect(get(job_path(first)), "status", j_number(2));
		run_schedule(409);
		let dry = finish_report(first, 0);
		has(dry, json("{\"status\":3,\"total_rows\":1001,\"processed_rows\":1001}"));
		let result = json(text_at(dry, "result_json"));
		expect(result, "dry_run", j_boolean(1));
		matches(result, "created", json("{\"projects\":1,\"clients\":1,\"users\":1,\"time_entries\":2}"));
		matches(result, "skipped", json("{\"invalid_entries\":1,\"filtered_entries\":997,\"running_entries\":1}"));
		equal(get("/api/projects"), j_array());
		expect(get(schedule_path()), "cursor_json", j_nothing());
		patch(schedule_path(), obj("dry_run", j_boolean(0)));
		let saved = rerun_report(0);
		expect(json(text_at(saved, "result_json")), "created.time_entries", j_number(2));
		expect(get("/api/clients"), "0.name", j_text("Studio"));
		expect(get("/api/projects"), "0.name", j_text("Launch"));
		count_is(get("/api/users"), 2);
		expect(get("/api/users/2"), "access_profile", j_text("guest"));
		count_is(get("/api/time-entries"), 2);
		let cursor = json(text_at(get(schedule_path()), "cursor_json"));
		check(valid_time(text_at(cursor, "last_successful_to")), "Missing successful import cursor");
		let rerun = rerun_report(1);
		matches(json(text_at(rerun, "result_json")), "updated", json("{\"projects\":1,\"time_entries\":2}"));
		count_is(get("/api/projects"), 1);
		expect(get("/api/time-entries"), "0.description", j_text("Revised"));
		let pending = start_request("GET", options_path(), 0, 0);
		provider_users(pending, api_secret(), 1);
		respond_json(j_array());
		let options = require_status(finish_request(pending), 200);
		has(
			options,
			json("{\"users\":[{\"id\":\"u1\"}],\"clients\":[{\"id\":\"c1\"}],\"projects\":[{\"id\":\"p1\",\"name\":\"Launch 2\"}]}")
		);
		let job = run_schedule(202);
		report_request(1);
		respond(500, "text/plain", "sensitive provider output");
		let failed = completed_job(job, 4);
		contains_value(j_get(failed, "error_message"), j_text("HTTP 500"), 1);
		check(!h_has(j_encode(failed), "sensitive provider output"), "Exposed provider details");
		rerun_report(1);
		patch(schedule_path(), obj("status", j_number(2)));
		run_schedule(400);
		finish_case();
	}
	if begin_case("native / opt-in recurring Clockify imports coalesce missed runs, split large ranges and honor a target client") {
		configure_clockify(1);
		let client = create("/api/clients", obj("name", j_text("Assigned")));
		let schedule = json(h_cat(
			"{\"integration_id\":1,\"name\":\"Daily\",\"cadence\":3,\"timezone\":\"Europe/Helsinki\",",
			"\"next_run_at\":\"2026-01-03T08:30:00+02:00\",\"lookback_days\":61}"
		));
		add(schedule, "target_client_id", j_get(client, "id"));
		expect(create("/api/import-schedules", schedule), "id", j_number(1));
		let entry = json(h_cat(
			"{\"timeEntryId\":\"entry\",\"project_id\":\"p\",\"project_name\":\"Project\",\"clientName\":\"Ignored\",",
			"\"start\":\"2026-03-01T10:00:00Z\",\"end\":\"2026-03-01T11:00:00Z\"}"
		));
		let previous = 0;
		let i = 0;
		while i < 3 {
			let range = report_request(1);
			let start = dt_instant(text_at(range, "dateRangeStart"));
			if i { check(start == previous, "Noncontiguous Clockify ranges"); }
			previous = dt_instant(text_at(range, "dateRangeEnd"));
			let items = j_array();
			if !i {
				check(previous - start == 30 * 86400000, "Expected a 30-day window");
				add(items, 0, entry);
			}
			respond_json(obj("items", items));
			i = i + 1;
		}
		completed_job(obj("id", j_number(1)), 3);
		count_is(get("/api/jobs"), 1);
		let next = dt_instant(text_at(get(schedule_path()), "next_run_at"));
		check(next > dt_wall_ms(), "Expected the next recurring job in the future");
		check(dt_set_zone("Europe/Helsinki"), "Could not select Helsinki timezone");
		str_eq(dt_date_part(next, "%H:%M", 1), "08:30");
		expect(get("/api/projects"), "0.client_id", j_get(client, "id"));
		count_is(get("/api/clients"), 1);
		finish_case();
	}
	if begin_case("native / Clockify lookup paginates without blocking, reports provider errors, and rechecks the signed-in user") {
		configure_clockify(0);
		let pending = start_request("GET", options_path(), 0, 0);
		provider_users(pending, api_secret(), 1);
		let users = j_array();
		let i = 0;
		while i < 200 {
			add(users, 0, pair("id", j_text(m_cat("x", m_int(i))), "name", j_text(m_cat("X ", m_int(i)))));
			i = i + 1;
		}
		respond_json(users);
		provider_users(pending, api_secret(), 2);
		respond_json(json("[{\"id\":\"a1\",\"name\":\"Alpha\"}]"));
		let options = require_status(finish_request(pending), 200);
		count_is(j_get(options, "users"), 201);
		expect(options, "users.0.name", j_text("Alpha"));
		pending = start_request("GET", options_path(), 0, 0);
		provider_users(pending, api_secret(), 1);
		respond(503, "text/plain", "private response");
		let bad = require_status(finish_request(pending), 502);
		contains_value(j_get(bad, "error"), j_text("503"), 1);
		contains_value(j_get(bad, "error"), j_text("private"), 0);
		pending = start_request("GET", options_path(), 0, 0);
		provider_users(pending, api_secret(), 1);
		let start = net_now();
		check(healthy() && net_now() - start < 2000, "Provider lookup blocked the server");
		api("POST", "/api/auth/logout", j_object(), 204);
		respond_json(j_array());
		require_status(finish_request(pending), 403);
		finish_case();
	}
	return 0;
}
