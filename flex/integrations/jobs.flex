import "import.flex";

global auto_jobs = 0;
global prior_job = 0;
global worker_disabled = 0;
global last_scan = 0;
global queued_event = 0;
global report_job = 0;
global report_request = 0;
global clock_window_start = 0;
global clock_window_end = 0;
global clock_window_limit = 0;
global clock_report_page = 0;
global report_version = 0;

fn init_jobs() {
	worker_disabled = m_eq(h_getenv("PUPLER_DISABLE_JOB_WORKER"), "true");
	auto_jobs = !worker_disabled && encryption_key && m_eq(h_getenv("PUPLER_FLEX_JOBS"), "1");
	if !db_start(0) { return 0; }
	prior_job = sequences_last_id(by_value("sequences", "name", "jobs", 1));
	if !db_end() { return 0; }
	report_version = m_take(65);
	return 1;
}

fn job_stream(fd) {
	if !session || !admin() { return error_reply(fd, 403, "Administrator access required."); }
	let headers = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\nConnection: close\r\nX-Accel-Buffering: no\r\n\r\nevent: ready\ndata: {\"connected\":true}\n\n";
	let slot = request_slot;
	let streams = 0;
	let i = 0;
	while i < 64 {
		if load64(web_slots + i * 64 + 48) == 2 { streams = streams + 1; }
		i = i + 1;
	}
	if streams >= 8 { return error_reply(fd, 503, "Too many job subscriptions."); }
	if !m_send(fd, headers, m_len(headers)) { return 0; }
	syscall(11, load64(slot + 8), 16384, 0, 0, 0, 0);
	store64(slot + 8, 0);
	store64(slot + 48, 2);
	store64(slot + 56, ident(session));
	return 1;
}

fn publish_job(id) {
	if !id || !db_start(0) { return 0; }
	let job = get("jobs", id);
	if !job { return db_end(); }
	let event = m_cat("event: job\ndata: ", m_cat(j_encode(exposed("jobs", job)), "\n\n"));
	let i = 0;
	while i < 64 {
		let slot = web_slots + i * 64;
		if load64(slot) >= 0 && load64(slot + 48) == 2 {
			let login = get("user_sessions", load64(slot + 56));
			let owner = get("users", j_integer(login, "user_id"));
			if !oauth_valid(login) || !truth(owner, "is_admin") || !m_send_for(load64(slot), event, m_len(event), 50) { close_request(slot); }
		}
		i = i + 1;
	}
	db_end();
	web_publish();
	return 1;
}

fn active_job(schedule) {
	let rows = scan("jobs");
	let i = count(rows);
	while i {
		i = i - 1;
		let raw = at(rows, i);
		if word(raw, 1) == schedule && word(raw, 4) <= 2 { return raw; }
	}
	return 0;
}

// One catch-up import covers a missed interval. Advance to the next future
// occurrence without replaying every missed job after opening an old backup.
fn following_run(row, now) {
	let cadence = j_integer(row, "cadence");
	let zone = field(row, "timezone");
	let due = timestamp(field(row, "next_run_at"));
	if due < 0 { return field_error("next_run_at"); }
	let step = 3600000;
	if cadence == 3 { step = 86400000; }
	if cadence == 4 { step = 604800000; }
	let intervals = (now - due) / step;
	if intervals < 1 { intervals = 1; }
	let next = advance_run(due, cadence, zone, intervals);
	if !problem && next <= now { next = next_run(next, cadence, zone); }
	return next;
}

fn queue_schedule(id, automatic) {
	let raw = raw_by_id("import_schedules", id);
	if !raw { return missing(); }
	let row = record("import_schedules", raw);
	if j_integer(row, "status") != 1 { return fail(400, "Import schedule is paused."); }
	let integration = get("external_integrations", j_integer(row, "integration_id"));
	if j_integer(integration, "status") != 1 { return fail(400, "Integration is disabled."); }
	if !encryption_key || worker_disabled { return fail(503, "Enable the job worker and configure PUPLER_ENCRYPTION_KEY first."); }
	let existing = active_job(id);
	if !automatic && existing { return fail(409, "This schedule already has a pending import."); }
	let job = 0;
	if !existing {
		job = project_fields(row, "integration_id params_json cursor_json");
		j_add(job, "schedule_id", j_number(id));
		j_add(job, "type", j_number(1));
		j_add(job, "status", j_number(1));
		j_add(job, "total_rows", j_number(0));
		j_add(job, "processed_rows", j_number(0));
		if !save("jobs", 0, job) { return 0; }
		put(row, "last_job_id", j_number(ident(job)));
		put(row, "last_run_at", j_text(now_iso()));
	} else { job = record("jobs", existing); }
	if automatic {
		let next = following_run(row, wall_ms());
		if problem { return 0; }
		put(row, "next_run_at", j_text(iso(next)));
	}
	if !save("import_schedules", raw, row) { return 0; }
	queued_event = ident(job);
	status = 202;
	return exposed("jobs", job);
}

fn due_schedule() {
	let rows = scan("import_schedules");
	let i = 0;
	let selected = 0;
	let now = now_iso();
	while i < count(rows) {
		let raw = at(rows, i);
		if word(raw, 3) == 1 && word(raw, 5) != 1 && word(raw, 9) && compare(word(raw, 9), now) <= 0 &&
			word(raw_by_id("external_integrations", word(raw, 1)), 3) == 1 {
			if !selected || compare(word(raw, 9), word(selected, 9)) < 0 { selected = raw; }
		}
		i = i + 1;
	}
	return word(selected, 0);
}

fn next_job() {
	let rows = scan("jobs");
	let i = 0;
	while i < count(rows) {
		let raw = at(rows, i);
		if (auto_jobs || word(raw, 0) > prior_job) && (word(raw, 4) == 1 || word(raw, 4) == 2) { return word(raw, 0); }
		i = i + 1;
	}
	return 0;
}

fn initial_date(workspace) {
	let override = h_getenv("PUPLER_CLOCKIFY_FULL_HISTORY_START");
	if override { return timestamp(override); }
	if m_len(workspace) != 24 { return 0; }
	let seconds = 0;
	let i = 0;
	while i < 24 {
		let digit = web_hex(load8(workspace + i));
		if digit < 0 { return 0; }
		if i < 8 { seconds = seconds * 16 + digit; }
		i = i + 1;
	}
	return seconds * 1000;
}

fn import_summary(from, to, dry) {
	let out = j_object();
	j_add(out, "created", j_parse("{\"clients\":0,\"users\":0,\"projects\":0,\"time_entries\":0,\"project_links\":0,\"time_entry_links\":0}"));
	j_add(out, "updated", j_parse("{\"projects\":0,\"time_entries\":0,\"project_links\":0,\"time_entry_links\":0}"));
	j_add(out, "skipped", j_parse("{\"running_entries\":0,\"filtered_entries\":0,\"invalid_entries\":0}"));
	j_add(out, "errors", j_array());
	j_add(out, "from", j_text(iso(from)));
	j_add(out, "to", j_text(iso(to)));
	j_add(out, "dry_run", boolean(dry));
	return out;
}

fn job_integration(job) {
	let integration = get("external_integrations", j_integer(job, "integration_id"));
	let schedule = get("import_schedules", j_integer(job, "schedule_id"));
	if !schedule || !integration || j_integer(job, "type") != 1 || j_integer(integration, "provider") != 1 { return fail(400, "Missing Clockify schedule or integration."); }
	if j_integer(integration, "status") != 1 || j_integer(schedule, "status") != 1 { return fail(400, "Clockify import disabled."); }
	if j_integer(schedule, "integration_id") != ident(integration) { return fail(409, "The schedule changed integrations."); }
	return integration;
}

fn begin_report(id) {
	let raw = raw_by_id("jobs", id);
	let job = record("jobs", raw);
	if !job || j_integer(job, "status") > 2 { return missing(); }
	let integration = job_integration(job);
	if !integration { return 0; }
	let params = j_parse(field(job, "params_json"));
	let workspace = field(integration_config(integration), "workspace_id");
	m_copy(report_version, digest(field(integration, "updated_at")), 65);
	clock_window_limit = wall_ms();
	if j_get(params, "to") { clock_window_limit = timestamp(field(params, "to")); }
	let days = 14;
	if j_get(params, "lookback_days") { days = j_integer(params, "lookback_days"); }
	if days < 0 || days > 100000 { return field_error("lookback_days"); }
	clock_window_start = clock_window_limit - days * 86400000;
	if !days { clock_window_start = initial_date(workspace); }
	if j_get(params, "from") { clock_window_start = timestamp(field(params, "from")); }
	if clock_window_start < 0 || clock_window_limit <= clock_window_start { return fail(400, "Invalid import date range."); }
	clock_report_page = 1;
	put(job, "status", j_number(2));
	put(job, "started_at", j_text(now_iso()));
	put(job, "finished_at", nothing());
	put(job, "total_rows", j_number(0));
	put(job, "processed_rows", j_number(0));
	put(job, "error_message", nothing());
	put(job, "error_json", nothing());
	put(job, "result_json", j_text(j_encode(import_summary(clock_window_start, clock_window_limit, truth(params, "dry_run")))));
	return save("jobs", raw, job);
}

fn report_source(job) {
	let integration = job_integration(job);
	if !integration { return 0; }
	if !m_eq(report_version, digest(field(integration, "updated_at"))) { return fail(409, "Clockify settings changed during import."); }
	return integration;
}

fn start_page() {
	let job = get("jobs", report_job);
	let integration = report_source(job);
	if !integration { return 0; }
	if clock_report_page >= 1000 { return fail(502, "Clockify pagination limit reached."); }
	clock_window_end = clock_window_start + 2592000000;
	if clock_window_end > clock_window_limit { clock_window_end = clock_window_limit; }
	return clockify_request(integration, clock_report_page, iso(clock_window_start), iso(clock_window_end));
}

fn finish_page(rc) {
	let body = provider_response(report_request, rc);
	if !body { return 0; }
	let raw = raw_by_id("jobs", report_job);
	let job = record("jobs", raw);
	let integration = report_source(job);
	if !integration { return 0; }
	let workspace = field(integration_config(integration), "workspace_id");
	let n = clock_page(body, job, workspace);
	if problem { return 0; }
	if n < 1000 { clock_window_start = clock_window_end; clock_report_page = 1; }
	else { clock_report_page = clock_report_page + 1; }
	if clock_window_start >= clock_window_limit {
		put(job, "status", j_number(3));
		put(job, "finished_at", j_text(now_iso()));
		if !truth(j_parse(field(job, "params_json")), "dry_run") {
			let cursor = j_object();
			j_add(cursor, "last_successful_to", j_text(iso(clock_window_limit)));
			let schedule = raw_by_id("import_schedules", j_integer(job, "schedule_id"));
			let row = record("import_schedules", schedule);
			if !row { return missing(); }
			put(row, "cursor_json", j_text(j_encode(cursor)));
			put(job, "cursor_json", j_text(j_encode(cursor)));
			if !save("import_schedules", schedule, row) { return 0; }
		}
	}
	return save("jobs", raw, job);
}

fn end_report() {
	http_client_free(report_request);
	report_request = 0;
	report_job = 0;
	last_scan = 0;
	return reset_resolution();
}

fn worker_failure() {
	let detail = problem;
	if !detail { detail = "Clockify import failed."; }
	if db_start(1) {
		let raw = raw_by_id("jobs", report_job);
		let row = record("jobs", raw);
		if row {
			put(row, "status", j_number(4));
			put(row, "finished_at", j_text(now_iso()));
			put(row, "error_message", j_text(detail));
			save("jobs", raw, row);
		}
		if db_end() { publish_job(report_job); }
	}
	return end_report();
}

fn flush_job() {
	let event = queued_event;
	queued_event = 0;
	if event && !problem { last_scan = 0; publish_job(event); }
	return 0;
}

// A report request owns its HTTP buffers while waiting. The server continues
// to accept browser traffic. Each page and its counters commit together.
fn worker_tick() {
	if worker_disabled || !encryption_key { return 0; }
	if report_request {
		let rc = http_client_step(report_request);
		if !rc { return 1; }
		if !db_start(1) { return worker_failure(); }
		finish_page(rc);
		if !db_end() { return worker_failure(); }
		http_client_free(report_request);
		report_request = 0;
		publish_job(report_job);
		if clock_window_start >= clock_window_limit { return end_report(); }
	}
	if !report_job {
		let now = m_now();
		if last_scan && now - last_scan < 15000 { return 0; }
		last_scan = now;
		if !db_start(0) { return 0; }
		let due = 0;
		if auto_jobs { due = due_schedule(); }
		let pending = next_job();
		if !db_end() { return 0; }
		if due && db_start(1) {
			queue_schedule(due, 1);
			db_end();
			if queued_event && !problem && !pending { pending = queued_event; }
			flush_job();
		}
		if !pending { return 0; }
		report_job = pending;
		if !db_start(1) { return worker_failure(); }
		begin_report(report_job);
		if !db_end() { return worker_failure(); }
		publish_job(report_job);
	}
	if !db_start(0) { return worker_failure(); }
	report_request = start_page();
	if !db_end() || !report_request { return worker_failure(); }
	return 1;
}
