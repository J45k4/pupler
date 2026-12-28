import "support/server.flex";

global service_env = 0;
fn release_archive() { return temp("pupler-linux-x64.tar.gz"); }
fn service_fixture() {
	let bin = temp("bin");
	h_mkdir(bin);
	h_mkdir(temp("data"));
	h_mkdir(temp("payload"));
	let script = h_read("test/fixtures/service-manager.sh");
	let name = j_first(j_split("id loginctl curl systemctl", 32));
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

fn run_release_service() {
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
