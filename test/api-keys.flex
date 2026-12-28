import "support/server.flex";

// Feed the same line protocol used by the desktop widget. Some tests keep
// one helper alive across failures, others exercise a cold config reload.
fn tracker_lines(path, input, count) {
	let command = h_args(cli_exe(), "tracker", 0, 0, 0, 0);
	let proc = run_test(command, input, obj("PUPLER_OMARCHY_CONFIG", j_text(path)));
	let lines = j_split(success(proc), 10);
	count_is(lines, count);
	let replies = j_array();
	let line = j_first(lines);
	while line {
		add(replies, 0, json(j_value(line)));
		line = j_next(line);
	}
	return replies;
}
fn track_at(path, command) {
	return item(tracker_lines(path, m_cat(j_encode(command), "\n"), 1), 0);
}
fn tracker_config() { return temp("config/omarchy.json"); }
fn track(command) { return track_at(tracker_config(), command); }
fn command(action) { return obj("action", j_text(action)); }
fn tracker_status() { return track(command("status")); }
fn tracker_projects() { return track(json("{\"action\":\"status\",\"includeProjects\":true}")); }
fn configure(url, key) {
	let data = command("configure");
	add(data, "baseUrl", j_text(url));
	return add(data, "apiKey", j_text(key));
}
fn track_stop(id) { return track(add(command("stop"), "id", id)); }
fn track_start(project) { return add(command("start"), "projectId", j_get(project, "id")); }
fn track_project(name) { return track(add(command("create-project"), "projectName", j_text(name))); }
fn track_ok(result) { expect(result, "error", j_text("")); return result; }
fn track_error(result, message) { return contains_value(j_get(result, "error"), j_text(message), 1); }
fn issue_key(name) { return create("/api/auth/api-keys", obj("name", j_text(name))); }
fn start_toolbar(name) {
	seeded(0);
	let key = issue_key(name);
	track_ok(track(configure(base, text_at(key, "key"))));
	return key;
}
fn run_api_keys() {
	if begin_case("api-keys / personal API keys authenticate, hide secrets, enforce ownership and revoke immediately") {
		seeded(0);
		let reply = request("POST", "/api/auth/api-keys", obj("name", j_text("Toolbar")), 0);
		let created = require_status(reply, 201);
		str_eq(header_of(reply, "cache-control"), "no-store");
		let key = text_at(created, "key");
		check(h_starts(key, "pupler_") && m_len(key) == 50, "Unexpected API key prefix or length");
		let i = 7;
		while i < 50 {
			check(enc_base64_value(load8(key + i)) >= 0, "Invalid API key character");
			i = i + 1;
		}
		expect(created, "key_hash", 0);
		let auth = bearer(key);
		expect(http("GET", "/api/auth/session", 0, auth, 200), "user.username", j_text("test"));
		let listed = get("/api/auth/api-keys");
		count_is(listed, 1);
		expect(listed, "0.key", 0);
		expect(listed, "0.key_hash", 0);
		kind_is(at(listed, "0.last_used_at"), 2);
		http("GET", "/api/auth/api-keys", 0, auth, 403);
		http("POST", "/api/auth/api-keys", obj("name", j_text("Child")), auth, 403);
		http("GET", "/api/auth/session", 0, bearer("invalid"), 401);
		api("POST", "/api/auth/api-keys", obj("name", j_text(" ")), 400);
		let other = cookie_header(session_of(new_account("other", "other-password", 0)));
		count_is(http("GET", "/api/auth/api-keys", 0, other, 200), 0);
		let path = path_id("/api/auth/api-keys", created);
		http("DELETE", path, 0, other, 404);
		let personal = http("POST", "/api/auth/api-keys", obj("name", j_text("Personal")), other, 201);
		http("GET", "/api/users", 0, bearer(text_at(personal, "key")), 403);
		remove(path);
		http("GET", "/api/auth/session", 0, auth, 401);
		finish_case();
	}
	if begin_case("api-keys / toolbar reads and stops its user's timer, rejects changed timers and missing projects") {
		let key = start_toolbar("Toolbar");
		expect(tracker_status(), "entry", j_nothing());
		let user = at(get("/api/auth/session"), "user.id");
		let project = create("/api/projects", obj("name", j_text("Toolbar test")));
		let data = json("{\"description\":\"Testing toolbar\",\"started_at\":\"2026-01-01T00:00:00.000Z\"}");
		add(data, "user_id", user);
		add(data, "project_id", j_get(project, "id"));
		let started = create("/api/time-entries/start", data);
		expect(tracker_status(), "entry.id", j_get(started, "id"));
		track_error(track_stop(j_number(id_of(started) + 1)), "Timer changed");
		track_ok(track_stop(j_get(started, "id")));
		expect(tracker_status(), "entry", j_nothing());
		kind_is(j_get(get(path_id("/api/time-entries", started)), "ended_at"), 2);
		let unassigned = create("/api/time-entries/start", obj("user_id", user));
		track_error(track_stop(j_get(unassigned, "id")), "Choose a project");
		remove(path_id("/api/auth/api-keys", key));
		track_error(tracker_status(), "API key rejected");
		finish_case();
	}
	if begin_case("api-keys / toolbar setup validates and saves a private key, survives restart and prompts after revocation") {
		seeded(0);
		let path = tracker_config();
		expect(tracker_status(), "needsConfig", j_boolean(1));
		expect(track(configure(base, "bad")), "needsConfig", j_boolean(1));
		check(!h_exists(path), "Invalid key was saved");
		let created = issue_key("Setup");
		let key = text_at(created, "key");
		let configured = track_ok(track(configure(base, key)));
		expect(configured, "needsConfig", j_boolean(0));
		check(!h_has(j_encode(configured), key), "Helper disclosed the API key");
		check(file_mode(path) == 384, "Tracker config must be private");
		expect(tracker_status(), "needsConfig", j_boolean(0));
		let cleared = track(command("clear-key"));
		equal(cleared, add(json("{\"entry\":null,\"error\":\"\",\"needsConfig\":true}"), "baseUrl", j_text(base)));
		equal(json(h_read(path)), obj("baseUrl", j_text(base)));
		check(file_mode(path) == 384, "Tracker config must remain private");
		expect(tracker_status(), "needsConfig", j_boolean(1));
		expect(track(configure(base, key)), "needsConfig", j_boolean(0));
		expect(track(configure(base, m_cat("pupler_", h_repeat("a", 43)))), "needsConfig", j_boolean(1));
		expect(json(h_read(path)), "apiKey", j_text(key));
		remove(path_id("/api/auth/api-keys", created));
		expect(tracker_status(), "needsConfig", j_boolean(1));
		finish_case();
	}
	if begin_case("api-keys / toolbar starts and stops timers with an active project and preserves existing timers") {
		let key = start_toolbar("Start timer");
		let project = create("/api/projects", obj("name", j_text("Active")));
		let archived = create("/api/projects", json("{\"name\":\"Archived\",\"archived_at\":\"2026-01-01T00:00:00.000Z\"}"));
		equal(project_values(j_get(tracker_projects(), "projects"), "id"), one(j_get(project, "id")));
		track_error(track(command("start")), "Choose a project");
		track_error(track(track_start(archived)), "unavailable");
		let started = track_ok(track(add(track_start(project), "description", j_text("  Toolbar task  "))));
		expect(started, "entry.project_id", j_get(project, "id"));
		expect(started, "entry.description", j_text("Toolbar task"));
		expect(started, "entry.user_id", at(get("/api/auth/session"), "user.id"));
		track_error(track(track_start(project)), "already running");
		expect(tracker_status(), "entry.id", at(started, "entry.id"));
		expect(track_ok(track_stop(at(started, "entry.id"))), "entry", j_nothing());
		let blank = track_ok(track(track_start(project)));
		expect(blank, "entry.description", j_nothing());
		let path = temp("unassigned.json");
		let config = pair("baseUrl", j_text(base), "apiKey", j_get(key, "key"));
		private_file(path, j_encode(add(config, "userId", j_nothing())));
		let other = track_ok(track_at(path, add(track_start(project), "description", j_text("Unassigned"))));
		expect(other, "entry.user_id", j_nothing());
		expect(tracker_status(), "entry.id", at(blank, "entry.id"));
		finish_case();
	}
	if begin_case("api-keys / toolbar creates a project and can immediately use it for a timer") {
		let key = start_toolbar("Create project");
		expect(track_project(" \n "), "error", j_text("Enter a project name."));
		expect(tracker_projects(), "projects", j_array());
		let created = j_get(track_ok(track_project("  New toolbar project  ")), "createdProject");
		expect(created, "name", j_text("New toolbar project"));
		expect(created, "archived_at", j_nothing());
		let status = tracker_projects();
		expect(status, "entry", j_nothing());
		includes_row(project_values(j_get(status, "projects"), "id"), j_get(created, "id"));
		let started = track_ok(track(track_start(created)));
		expect(started, "entry.project_id", j_get(created, "id"));
		track_ok(track_stop(at(started, "entry.id")));
		remove(path_id("/api/auth/api-keys", key));
		let revoked = track_project("Rejected");
		expect(revoked, "needsConfig", j_boolean(1));
		expect(revoked, "createdProject", 0);
		count_is(get("/api/projects"), 1);
		finish_case();
	}
	if begin_case("api-keys / a persistent toolbar helper recovers after bad input and never uses an unverified replacement key") {
		seeded(0);
		let key = text_at(issue_key("Desktop"), "key");
		let status = "{\"action\":\"status\",\"includeProjects\":true}\n";
		let input = h_buffer();
		h_text(input, status);
		h_text(input, j_encode(configure(base, key)));
		h_text(input, "\ninvalid\n");
		h_text(input, h_repeat("a", 65537));
		h_text(input, "\n");
		h_text(input, j_encode(configure("http://nonlocal.invalid", key)));
		h_text(input, "\n");
		h_text(input, status);
		h_text(input, "{\"action\":\"clear-key\"}\n");
		h_text(input, status);
		let replies = tracker_lines(tracker_config(), h_data(input), 8);
		expect(replies, "0.needsConfig", j_boolean(1));
		expect(replies, "1.saved", j_boolean(1));
		track_error(item(replies, 2), "Invalid tracker command");
		track_error(item(replies, 3), "too long");
		track_error(item(replies, 4), "HTTPS");
		expect(replies, "5.projects", j_array());
		expect(replies, "5.needsConfig", j_boolean(0));
		expect(replies, "7.needsConfig", j_boolean(1));
		check(!h_has(j_encode(replies), key), "Tracker printed an API key");
		finish_case();
	}
	return 0;
}
