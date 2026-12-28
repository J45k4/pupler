// Exercise the actual archive or container from a clean data directory.
// The test binary runs on the build host and is never part of a release.
import "../test/support/authenticator.flex";

global image = 0;
global launcher = 0;
global instance = 0;
global docker_env = 0;
global settings = 0;

fn docker(args, input) {
	// Preserve the caller's Docker context, including rootless configurations.
	// Only explicitly supplied -e options reach the container.
	let saved = h_env;
	h_env = docker_env;
	let child = h_spawn(args, input, 0);
	h_env = saved;
	return h_wait(child);
}
fn mounted(detached) {
	let args = h_args("docker", "run", "-v", h_cat(instance, ":/data"), "-e", h_cat("PORT=", port));
	h_add(args, "-e");
	h_add(args, "PUPLER_DISABLE_JOB_WORKER=true");
	if detached {
		h_add(args, "--name");
		h_add(args, instance);
		h_add(args, "-p");
		h_add(args, h_cat3("127.0.0.1:", port, h_cat(":", port)));
		h_add(args, "-d");
	} else { h_add(args, "--rm"); }
	return args;
}
fn container_shell(script, input) {
	let args = mounted(0);
	h_add(args, "-i");
	h_add(args, "--entrypoint");
	h_add(args, "/bin/sh");
	h_add(args, image);
	h_add(args, "-ec");
	h_add(args, script);
	return success(docker(args, input));
}
fn package_command(action, first, second, failure) {
	let args = h_args(launcher, 0, 0, 0, 0, 0);
	if image { args = mounted(0); h_add(args, image); }
	if action { h_add(args, action); }
	if first { h_add(args, first); }
	if second { h_add(args, second); }
	let child = 0;
	if image { child = docker(args, ""); }
	else { child = run_test(args, "", settings); }
	if !failure { return success(child); }
	check(h_status(child) > 0, "Invalid command succeeded or crashed");
	if !h_has(h_err(child), failure) { check(0, h_cat("Unexpected package error: ", h_err(child))); }
	return h_err(child);
}
fn start_package() {
	if image {
		let args = mounted(1);
		h_add(args, image);
		success(docker(args, ""));
	} else {
		server = spawn_test(h_args(launcher, 0, 0, 0, 0, 0), "", settings);
	}
	return wait_server();
}
fn stop_package() {
	let status = 0;
	if image {
		success(docker(h_args("docker", "stop", "-t", "4", instance, 0), ""));
		let inspect = h_args("docker", "inspect", "-f", "{{.State.ExitCode}}", instance, 0);
		let code = h_trim(success(docker(inspect, "")));
		success(docker(h_args("docker", "rm", instance, 0, 0, 0), ""));
		return check(m_eq(code, "0") || m_eq(code, "143"), h_cat("Unexpected container exit ", code));
	}
	syscall(62, load64(server), 15, 0, 0, 0, 0);
	h_wait(server);
	status = h_status(server);
	server = 0;
	return check(status == 0 || status == -15, "Server shutdown failed");
}
// The high-level client generates its own Host header. Use a single raw
// request for the invalid-host case so it reaches the packaged listener.
fn check_host() {
	let fd = tcp_connect("127.0.0.1", port, 5000);
	check(fd >= 0, "Cannot connect to package");
	let request = "GET /health HTTP/1.1\r\nHost: other.invalid\r\nConnection: close\r\n\r\n";
	let deadline = net_now() + 5000;
	check(tcp_write(fd, request, m_len(request), deadline), "Cannot send host check");
	let header = h_take(16);
	let size = 0;
	while size < 13 {
		let n = tcp_read(fd, header + size, 13 - size, deadline);
		check(n > 0, "Missing status line");
		size = size + n;
	}
	tcp_close(fd);
	str_eq(h_slice(header, 13), "HTTP/1.1 403 ");
	return 1;
}
fn package_session(endpoint, account, code) {
	let headers = add(anonymous(), "Origin", j_text(base));
	let response = request("POST", endpoint, account, headers);
	require_status(response, code);
	cookie = session_of(response);
	return check(m_len(cookie), "Missing packaged session");
}
fn smoke(version) {
	use_port(free_port());
	let data = work;
	new_sql(sqlite_file());
	close_sql();
	if image {
		data = "/data";
		let fixture = standard_base64(file_bytes(sqlite_file()));
		container_shell("test $(id -u) != 0 && ! command -v node && base64 -d > /data/pupler.db", fixture);
	}
	settings = pair("PORT", j_text(port), "DATA_PATH", j_text(data));
	let source = h_join(data, "pupler.flexdb");
	let backup = h_join(data, "saved.flexdb");
	check(h_has(package_command("cli", "--help", 0, 0), "pupler-cli"), "Missing packaged CLI help");
	package_command(0, 0, 0, "SQLite data detected");
	package_command("migrate", 0, 0, 0);
	package_command("migrate", 0, 0, "overwrite");
	start_package();
	check_host();
	let account = replace(credentials(), "password", j_text(h_hex(random_bytes(16), 16)));
	package_session("/api/auth/setup", account, 201);
	let origin = obj("Origin", j_text(base));
	expect(http("GET", "/version", 0, origin, 200), "version", j_text(version));
	// A distribution may ship libfido2.so.1 without the attestation API
	// required by the server. Exercise the packaged library before release.
	let device = passkey();
	enroll(device, key_options(), 201);
	let wrong = obj("Origin", j_text("https://other.invalid"));
	http("POST", "/api/groups", obj("name", j_text("invalid")), wrong, 403);
	http("POST", "/api/groups", obj("name", j_text("Saved")), origin, 201);
	package_command("backup", source, backup, "Stop the native Pupler server");
	stop_package();
	package_command("backup", source, backup, 0);
	package_command("backup", source, backup, "new destination path");
	if image {
		container_shell("cmp /data/pupler.flexdb /data/saved.flexdb && mv /data/saved.flexdb /data/pupler.flexdb", "");
	} else {
		same_bytes(file_bytes(source), file_bytes(backup));
		check(!syscall(82, backup, source, 0, 0, 0, 0), "Could not restore packaged backup");
	}
	start_package();
	package_session("/api/auth/login", account, 200);
	let signed = key_login(device, 1, 200);
	session_check(session_of(signed), 200);
	equal(project_values(http("GET", "/api/groups", 0, origin, 200), "name"), one(j_text("Saved")));
	return stop_package();
}
fn main(argc, argv) {
	init_runner(argc, argv);
	// Package arguments must never select a test filter or enable fail-fast
	// before the parent has released the Docker volume.
	ft_init(1, argv);
	let usage = "Usage: ./flex/build.sh smoke [--release DIRECTORY | --image IMAGE] VERSION";
	h_assert(argc == 4, usage);
	let mode = load64(argv + 8);
	let target = load64(argv + 16);
	let version = load64(argv + 24);
	h_assert(m_len(target) && m_len(version), usage);
	if m_eq(mode, "--image") {
		h_assert(load8(target) != 45, usage);
		image = target;
		docker_env = h_env;
		instance = h_cat("pupler-smoke-", h_hex(random_bytes(16), 16));
		success(docker(h_args("docker", "volume", "create", instance, 0, 0), ""));
	} else {
		h_assert(m_eq(mode, "--release"), usage);
		launcher = h_absolute(h_join(target, "run.sh"));
		h_assert(h_exists(launcher) && h_exists(h_join(target, "pupler-server")), "Expected an extracted native release");
	}
	if begin_case(h_cat("release / ", target)) {
		smoke(version);
		finish_case();
	}
	// The parent also handles cleanup on a test failure or timeout.
	if image {
		if ft_failed() {
			let logs = docker(h_args("docker", "logs", instance, 0, 0, 0), "");
			h_print(2, h_err(logs));
			docker(h_args("docker", "rm", "-f", instance, 0, 0), "");
		}
		success(docker(h_args("docker", "volume", "rm", instance, 0, 0), ""));
	}
	let status = summarize();
	if !status {
		h_print(1, h_cat3("Passed migration, host, origin, setup, version, writes, backup, restore, password and passkey login for ", target, "\n"));
	}
	return status;
}
