// Browser updates are available only in the active, installed user service.
// The deployment helper owns release discovery, download and activation.
import "monolith/launch.flex";

global update_script = 0;
global update_file = 0;
global update_child = 0;
global update_mark = 0;
global update_phase = 0;
global update_started = 0;
global update_polled = 0;
global update_checked = 0;
global update_tag = 0;

fn service_version() {
	let version = h_getenv("PUPLER_VERSION");
	if m_len(version) { return version; }
	return "flexscript-dev";
}

// Stable vMAJOR.MINOR.PATCH tags, with each component below one million.
// Packing three components this way preserves numeric order without overflow.
fn release_number(tag) {
	if !starts(tag, "v") || m_len(tag) > 21 { return -1; }
	let part = tag + 1;
	let number = 0;
	let i = 0;
	while i < 3 {
		let end = part;
		while load8(end) && load8(end) != 46 { end = end + 1; }
		if end == part || end - part > 6 || (end - part > 1 && load8(part) == 48) { return -1; }
		let value = m_number(m_slice(part, end - part));
		if value < 0 || (i < 2 && !load8(end)) || (i == 2 && load8(end)) { return -1; }
		number = number * 1000000 + value;
		part = end + 1;
		i = i + 1;
	}
	return number;
}

fn init_updates() {
	let dir = h_getenv("PUPLER_INSTALL_DIR");
	if !m_eq(h_getenv("PUPLER_UPDATE_SERVICE"), "1") || !m_len(h_getenv("INVOCATION_ID")) ||
		!m_len(dir) || release_number(service_version()) < 0 { return 0; }
	let binary = h_join(dir, "current/pupler-server");
	if !h_exists(binary) || mono_source_entry(binary) { return 0; }
	update_script = h_join(dir, "current/service/update.sh");
	update_file = h_join(dir, "web-update.json");
	update_tag = m_take(24);
	store8(update_tag, 0);
	return 1;
}

// The host subprocess has its own arena. Poll it outside the HTTP transaction
// so a slow release check cannot block other requests or retain database rows.
fn launch_update(install) {
	update_mark = h_mark();
	let args = h_args("/usr/bin/bash", update_script, 0, 0, 0, 0);
	update_phase = "checking";
	if install {
		update_phase = "starting";
		h_add(args, "--web-start");
		h_add(args, update_tag);
	} else { h_add(args, "--web-check"); }
	update_checked = 0;
	update_started = net_now();
	update_child = h_spawn(args, "", 0);
	return 1;
}

fn update_tick() {
	if !update_child { return 0; }
	let now = net_now();
	if now - update_polled < 25 { return 1; }
	update_polled = now;
	if !h_pump(update_child, 0) && now - update_started < 15000 { return 1; }
	h_stop(update_child);
	let ok = !h_status(update_child);
	if m_eq(update_phase, "checking") {
		let latest = trim(h_out(update_child));
		if ok && release_number(latest) >= 0 {
			m_copy(update_tag, latest, m_len(latest) + 1);
			update_checked = now;
			update_phase = 0;
		} else { update_phase = "check_failed"; }
	} else if ok { update_phase = 0; }
	else { update_phase = "failed"; }
	h_reset(update_mark);
	update_child = 0;
	return 0;
}

fn update_step(phase, progress) {
	let step = j_object();
	j_add(step, "phase", j_text(phase));
	j_add(step, "progress", j_number(progress));
	return step;
}

// The service scripts atomically replace this small status file.
// Do not expose log output, the environment or arbitrary file contents.
fn update_progress() {
	if update_phase { return update_step(update_phase, 0); }
	if update_checked { return nothing(); }
	// O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK. A bad link or FIFO must not stall HTTP.
	let fd = syscall(2, update_file, 0xa0800, 0, 0, 0, 0);
	if fd == -2 { return nothing(); }
	if fd < 0 { return update_step("failed", 0); }
	let bytes = m_take(512);
	let n = syscall(0, fd, bytes, 512, 0, 0, 0);
	h_close(fd);
	if n <= 0 || n == 512 { return update_step("failed", 0); }
	let data = j_parse_bytes(bytes, n);
	let phase = j_string(data, "phase");
	let tag = j_string(data, "tag");
	let value = j_integer(data, "progress");
	if !contains_word("starting downloading verifying backing_up restarting complete failed", phase) ||
		release_number(tag) < 0 || j_kind(j_get(data, "progress")) != 1 || value < 0 || value > 100 {
		return update_step("failed", 0);
	}
	let age = wall_ms() / 1000 - j_integer(data, "time");
	if m_eq(phase, "complete") && (!m_eq(tag, service_version()) || age > 300) { return nothing(); }
	if age < 0 || age > 1800 { return update_step("failed", 0); }
	let step = update_step(phase, value);
	j_add(step, "tag", j_text(tag));
	return step;
}

fn start_update(busy, offer, confirmation) {
	let decision = policy_update_start(user_id(), session, api_key, admin(), update_script,
		web_origin && m_eq(web_origin, local_origin()), busy, offer, confirmation && secure_equal(request_csrf, confirmation));
	if decision == 403 { return denied(); }
	if decision != 202 {
		if !update_script { return fail(409, "Use the deployment tools to update this server."); }
		if busy { return fail(409, "An update is already running."); }
		return fail(409, "Check for a newer release first.");
	}
	launch_update(1);
	let result = j_object();
	j_add(result, "started", boolean(1));
	j_add(result, "tag", j_text(update_tag));
	status = 202;
	return result;
}

fn update_status(method, body) {
	if !admin_session() { return denied(); }
	let post = m_eq(method, "POST");
	if !post && !reading() { return method_error(); }
	let params = "check";
	if post { params = ""; }
	if !check_params(params) || !only_fields(body, "") { return 0; }
	let step = nothing();
	if update_script { step = update_progress(); }
	let phase = j_string(step, "phase");
	let busy = contains_word("checking starting downloading verifying backing_up restarting", phase);
	if update_script && !busy && m_eq(method, "GET") && m_eq(web_get("check"), "1") {
		launch_update(0);
		step = update_progress();
	}
	let offer = policy_update_offer(update_checked, net_now(), release_number(service_version()), release_number(update_tag));
	let confirmation = 0;
	if offer == 2 {
		// Bind the confirmation to this session and this specific release check.
		confirmation = digest(m_cat(csrf, m_cat(update_tag, m_cat("/", m_int(update_checked)))));
	}
	if post { return start_update(busy, offer, confirmation); }
	let out = j_object();
	j_add(out, "version", j_text(service_version()));
	j_add(out, "supported", boolean(update_script));
	j_add(out, "latest", nothing());
	if offer { put(out, "latest", j_text(update_tag)); }
	if confirmation { j_add(out, "csrf", j_text(confirmation)); }
	j_add(out, "available", boolean(offer == 2));
	j_add(out, "status", step);
	j_add(out, "check_error", nothing());
	if m_eq(update_phase, "check_failed") { put(out, "check_error", j_text("Could not check for updates. Please try again.")); }
	return out;
}
