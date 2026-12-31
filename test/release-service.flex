import "support/server.flex";

global service_env = 0;
fn release_archive() { return temp("pupler-linux-x64.tar.gz"); }
fn service_fixture() {
	let bin = temp("bin");
	h_mkdir(bin);
	h_mkdir(temp("data"));
	h_mkdir(temp("payload"));
	let script = h_read("test/fixtures/service-manager.sh");
	let name = j_first(j_split("id loginctl curl systemctl systemd-run", 32));
	while name {
		h_save_bytes(h_join(bin, j_value(name)), script, h_len(script), 493);
		name = j_next(name);
	}
	service_env = pair("PATH", j_text(h_cat(bin, ":/usr/bin:/bin")), "USER", j_text("fixture"));
	add(service_env, "XDG_CONFIG_HOME", j_text(temp("config")));
	add(service_env, "PUPLER_INSTALL_DIR", j_text(temp("installed")));
	add(service_env, "PUPLER_SERVICE_NAME", j_text("pupler-fixture"));
	add(service_env, "PUPLER_DATA_DIR", j_text(temp("data")));
	add(service_env, "PUPLER_RELEASE_ARCHIVE", j_text(release_archive()));
	add(service_env, "PUPLER_PORT", j_text("54321"));
	add(service_env, "FIXTURE_CALLS", j_text(temp("calls")));
	add(service_env, "FIXTURE_ACTIVE", j_text(temp("active")));
	add(service_env, "FIXTURE_LATEST", j_text(temp("latest")));
	add(service_env, "FIXTURE_ASSETS", j_text(work));
	let cp = h_args("cp", "-R", server_exe(), cli_exe(), importer_exe(), h_absolute("run.sh"));
	h_add(cp, h_absolute("service"));
	h_add(cp, temp("payload"));
	success(run_test(cp, "", service_env));
	return 1;
}
fn service_command(path, arg, failure) {
	operation = path;
	let result = run_test(h_args("bash", path, arg, 0, 0, 0), "", service_env);
	if !failure { success(result); return 1; }
	let output = m_cat(h_out(result), h_err(result));
	if h_status(result) <= 0 || !h_has(output, failure) { check(0, h_cat("Unexpected installer output: ", output)); }
	return 1;
}
fn pack_release(version) {
	h_save(temp("payload/VERSION"), h_cat(version, "\n"));
	let args = h_args("tar", "-czf", release_archive(), "-C", temp("payload"), ".");
	success(run_test(args, "", service_env));
	h_save(h_cat(release_archive(), ".sha256"), h_cat(h_sha(release_archive()), "  pupler-linux-x64.tar.gz\n"));
	return 1;
}
fn restore_before_update(expected, setting) {
	let dir = temp("data/backups");
	let files = h_entries(dir);
	let count = 0;
	let before = 0;
	let i = 0;
	while i < h_count(files) {
		let filename = h_at(files, i);
		if h_has(filename, ".tar.gz") {
			count = count + 1;
			if h_has(filename, "before-v1.1.0") { before = h_join(dir, filename); }
		}
		i = i + 1;
	}
	check(count == 3 && before, "Expected three archives including the pre-update backup");
	check(!(file_mode(before) & 63), "Backup visible to another user");
	h_mkdir(temp("restored"));
	success(run_test(h_args("tar", "-xzf", before, "-C", temp("restored"), 0), "", service_env));
	same_bytes(file_bytes(temp("restored/data/pupler.flexdb")), expected);
	str_eq(h_read(temp("restored/VERSION")), "v1.0.0\n");
	str_eq(h_read(temp("restored/settings/server.env")), setting);
	return check(h_has(h_read(temp("restored/settings/pupler.service")), "current/run.sh serve"), "Broken unit in backup");
}

fn start_installed(env) {
	let args = h_args(temp("installed/current/run.sh"), "serve", 0, 0, 0, 0);
	server = spawn_test(args, "", env);
	h_save(temp("main-pid"), m_int(load64(server)));
	h_save(temp("active"), "");
	return wait_server();
}

fn wait_update(phase) {
	let end = net_now() + 5000;
	while net_now() < end {
		let info = get("/api/update");
		if !m_eq(j_string(j_get(info, "status"), "phase"), phase) { return info; }
		h_sleep(20);
	}
	return check(0, m_cat("Update timed out in ", phase));
}

fn check_release(tag) {
	h_save(temp("latest"), tag);
	expect(get("/api/update?check=1"), "status.phase", j_text("checking"));
	return wait_update("checking");
}

fn update_headers(info) {
	return pair("Origin", j_text(base), "X-Pupler-CSRF", j_text(text_at(info, "csrf")));
}

fn wait_web_unit(tag) {
	let end = net_now() + 5000;
	while !h_exists(temp("started")) && net_now() < end { h_sleep(20); }
	check(h_exists(temp("started")), "Update unit did not start");
	return str_eq(h_read(temp("started")), m_cat(tag, "\n"));
}

fn web_update_case() {
	service_fixture();
	use_port(free_port());
	service_env = replace(service_env, "PUPLER_PORT", j_text(port));
	pack_release("v0.2.1");
	service_command(h_absolute("service/install.sh"), "--no-start", 0);
	let env = pair("INVOCATION_ID", j_text("fixture"), "DATA_PATH", j_text(temp("data")));
	add(env, "PORT", j_text(port));
	// The v0.2.0 user unit passes DATA_PATH and PORT, but no install path.
	env = replace(merge(service_env, env), "PUPLER_INSTALL_DIR", j_text(""));
	start_installed(env);
	let setup = request("POST", "/api/auth/setup", credentials(), 0);
	require_status(setup, 201);
	cookie = session_of(setup);
	let url = "/api/update";
	has(get(url), json("{\"supported\":true,\"version\":\"v0.2.1\",\"latest\":null,\"available\":false,\"status\":null}"));
	let user = cookie_header(other_member());
	let key = bearer(text_at(create("/api/auth/api-keys", obj("name", j_text("test"))), "key"));
	http("GET", "/api/update?check=1", 0, anonymous(), 401);
	http("GET", "/api/update?check=1", 0, user, 403);
	http("GET", url, 0, key, 403);
	http("POST", url, 0, key, 403);
	http("POST", url, 0, user, 403);
	http("POST", url, 0, obj("Origin", j_text(base)), 409);

	let state = temp("installed/web-update.json");
	private_file(state, "{\"phase\":\"downloading\",\"tag\":\"v0.2.2\",\"progress\":20,\"time\":1}");
	expect(get(url), "status.phase", j_text("failed"));
	private_file(state, "{\"phase\":\"arbitrary data\",\"message\":\"private\"}");
	expect(get(url), "status", json("{\"phase\":\"failed\",\"progress\":0}"));
	unlink(state);
	h_save(temp("main-pid"), "0");
	expect(check_release("v0.2.2"), "status.phase", j_text("check_failed"));
	h_save(temp("main-pid"), m_int(load64(server)));
	expect(check_release(""), "status.phase", j_text("check_failed"));
	expect(check_release("v2.0.0-rc1"), "status.phase", j_text("check_failed"));
	expect(check_release("other/v0.10.0"), "status.phase", j_text("check_failed"));
	expect(check_release("v0.02.2"), "status.phase", j_text("check_failed"));
	expect(check_release("v0.2.0"), "available", j_boolean(0));
	expect(check_release("v0.2.1"), "available", j_boolean(0));
	let old = update_headers(check_release("v0.2.2"));
	let info = check_release("v0.10.0");
	has(info, json("{\"latest\":\"v0.10.0\",\"available\":true}"));
	let headers = update_headers(info);
	http("POST", url, 0, old, 403);
	http("POST", url, 0, obj("Origin", j_text(base)), 403);
	http("POST", url, 0, obj("X-Pupler-CSRF", j_get(info, "csrf")), 403);
	http("POST", url, 0, replace(headers, "Origin", j_text("https://other.invalid")), 403);
	http("POST", url, 0, add(headers, "Cookie", j_text(login("test", "A test password!"))), 403);
	headers = update_headers(info);
	http("POST", url, obj("tag", j_text("v9.9.9")), headers, 400);
	http("POST", "/api/update?url=ignored", 0, headers, 400);
	old = headers;
	headers = update_headers(check_release("v0.10.0"));
	http("POST", url, 0, old, 403);
	check(!h_exists(temp("started")), "Unauthorized update started");
	h_save(temp("deny-start"), "");
	http("POST", url, 0, headers, 202);
	expect(wait_update("starting"), "status.phase", j_text("failed"));
	unlink(temp("deny-start"));
	headers = update_headers(check_release("v0.10.0"));
	has(http("POST", url, 0, headers, 202), json("{\"started\":true,\"tag\":\"v0.10.0\"}"));
	http("POST", url, 0, headers, 409);
	wait_web_unit("v0.10.0");
	expect(get("/api/update?check=1"), "status.phase", j_text("starting"));

	// Execute the captured unit command separately, as the user manager does.
	// Stop the test HTTP process before the cold backup takes the database lock.
	let worker = h_args("bash", temp("installed/current/service/update.sh"), "--web-apply", "v0.10.0", 0, 0);
	h_save(temp("latest"), "v0.11.0");
	check(h_status(run_test(worker, "", service_env)), "Updated to a release that changed after confirmation");
	expect(wait_update("starting"), "status.phase", j_text("failed"));
	str_eq(h_read(temp("installed/current/VERSION")), "v0.2.1\n");
	h_save(temp("latest"), "v0.10.0");
	pack_release("v0.10.0");
	headers = update_headers(check_release("v0.10.0"));
	unlink(temp("started"));
	http("POST", url, 0, headers, 202);
	wait_web_unit("v0.10.0");
	stop_server();
	let applied = run_test(worker, "", service_env);
	if h_status(applied) { check(0, h_read(temp("installed/update.log"))); }
	check(!(file_mode(state) & 63) && !(file_mode(temp("installed/update.log")) & 63), "Update files are public");
	start_installed(env);
	has(get(url), json("{\"version\":\"v0.10.0\",\"status\":{\"phase\":\"complete\",\"progress\":100,\"tag\":\"v0.10.0\"}}"));
	expect(check_release("v0.10.0"), "available", j_boolean(0));
	stop_server();
	start_installed(replace(env, "PUPLER_WEB_UPDATES", j_text("0")));
	expect(get(url), "supported", j_boolean(0));
	api("POST", url, 0, 409);
	return 1;
}

fn run_release_service() {
	if begin_case("release-service / browser updates require an admin session and the checked stable release") {
		web_update_case();
		finish_case();
	}
	if begin_case("release-service / service install, backup and update protect existing data, secrets and the active version") {
		service_fixture();
		let current = temp("installed/current");
		let active = temp("active");
		let sqlite = temp("data/pupler.db");
		let db = temp("data/pupler.flexdb");
		let install = h_absolute("service/install.sh");
		let update = temp("installed/update.sh");
		pack_release("v1.0.0");
		new_sql(sqlite);
		close_sql();
		service_command(install, 0, "./run.sh migrate");
		check(!h_exists(current), "Installed over a legacy database");
		success(convert(sqlite, db, 0));
		let expected = file_bytes(db);
		service_command(install, "--no-start", 0);
		let calls = j_split(h_read(temp("calls")), 10);
		check(!h_exists(active) && !j_includes(calls, "start") && !j_includes(calls, "enable"), "Started a disabled service");
		let old = h_real(current);
		let settings = "PUPLER_DISABLE_JOB_WORKER=true\n";
		private_file(temp("installed/server.env"), settings);
		h_save(active, "");
		pack_release("v1.1.0");
		let archive = file_bytes(release_archive());
		h_save_bytes(release_archive(), j_value(archive), j_first(archive) - 1, 384);
		service_command(update, 0, "checksum mismatch");
		h_save(temp("payload/unexpected-file"), "wrong release");
		pack_release("v1.1.0");
		service_command(update, 0, "Incompatible release");
		unlink(temp("payload/unexpected-file"));
		str_eq(h_real(current), old);
		check(!j_includes(j_split(h_read(temp("calls")), 10), "stop"), "Stopped before validating release");
		pack_release("v1.1.0");
		h_save(db, "invalid database");
		service_command(update, 0, "Backup failed");
		check(h_exists(active), "Did not restart after a failed backup");
		str_eq(h_real(current), old);
		h_save_bytes(db, j_value(expected), j_first(expected), 384);
		service_command(update, 0, 0);
		check(!m_eq(h_real(current), old) && h_exists(old), "Missing active or previous release");
		check(h_exists(active), "Did not restart after upgrade");
		same_bytes(file_bytes(db), expected);
		service_command(temp("installed/backup.sh"), 0, 0);
		check(h_exists(active), "Did not restart after backup");
		restore_before_update(expected, settings);
		finish_case();
	}
	return 0;
}
