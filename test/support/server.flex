import "http.flex";

global server = 0;
global db_file = 0;
global sqlite_lib = 0;
global fixture = 0;
global external_client = 0;

fn env_from(vars) {
	let entry = j_first(vars);
	while entry {
		h_setenv(j_key(entry), j_value(entry));
		entry = j_next(entry);
	}
	return 1;
}

// Do not inherit credentials, a user's data path, job schedules or a CLI
// configuration. The subprocess runs in the per-case scratch directory.
fn spawn_test(args, input, vars) {
	let saved = h_env;
	let path = h_getenv("PATH");
	h_env = h_zero(h_take(8), 8);
	h_setenv("PATH", path);
	h_setenv("HOME", work);
	h_setenv("TZ", "UTC");
	h_setenv("PUPLER_DISABLE_JOB_WORKER", "true");
	env_from(vars);
	let child = h_spawn(args, input, work);
	h_env = saved;
	return child;
}
fn run_test(args, input, vars) { return h_wait(spawn_test(args, input, vars)); }
fn success(child) {
	if h_status(child) { check(0, h_err(child)); }
	check(1, "");
	return h_out(child);
}
fn server_exe() { return h_absolute("dist/pupler-server"); }
fn importer_exe() { return h_absolute("dist/pupler-import"); }
fn cli_exe() { return h_absolute("dist/pupler-cli"); }
fn stop_server() {
	if server { h_stop(server); server = 0; }
	return 0;
}
fn wait_server() {
	let end = net_now() + 10000;
	while net_now() < end {
		if server && h_pump(server, 0) { check(0, h_cat("Server exited during startup: ", h_err(server))); }
		if healthy() { return 1; }
		h_sleep(15);
	}
	return check(0, "Server startup timed out");
}
fn launch(path, settings, listen) {
	check(!server, "A server is already running in this case");
	if !listen { listen = free_port(); }
	use_port(listen);
	db_file = path;
	server = spawn_test(h_args(server_exe(), port, path, 0, 0, 0), "", settings);
	return wait_server();
}
fn restart() {
	stop_server();
	return launch(db_file, 0, port);
}
fn credentials() { return json("{\"username\":\"test\",\"name\":\"Test\",\"password\":\"A test password!\"}"); }
fn setup_with(vars) {
	launch(temp("pupler.flexdb"), vars, 0);
	let reply = request("POST", "/api/auth/setup", credentials(), 0);
	expect(require_status(reply, 201), "user.is_admin", j_boolean(1));
	cookie = session_of(reply);
	check(h_starts(cookie, "pupler_session="), "Setup did not set a session");
	return cookie;
}
fn setup() { return setup_with(0); }
fn login(user, password) {
	let reply = request("POST", "/api/auth/login", pair("username", j_text(user), "password", j_text(password)), anonymous());
	require_status(reply, 200);
	let session = session_of(reply);
	check(h_starts(session, "pupler_session="), "Login did not set a session");
	return session;
}
fn other_member() {
	create("/api/users", json("{\"username\":\"other\",\"name\":\"Other\",\"password\":\"A test password!\",\"access_profile\":\"legacy\"}"));
	return login("other", "A test password!");
}

// Build source fixtures from the final SQLite schema and use the actual
// importer before running the HTTP tests. No direct writes into FlexDB.
fn sqlite_fn(name) {
	let sym = ffi_symbol(sqlite_lib, m_cat("sqlite3_", name));
	check(sym, h_cat("Missing SQLite function ", name));
	return sym;
}
fn sql(statement) {
	if ffi_call_i32(sqlite_fn("exec"), fixture, statement, 0, 0, 0, 0) {
		check(0, ffi_call(sqlite_fn("errmsg"), fixture, 0, 0, 0, 0, 0));
	}
	return 1;
}
fn open_sql(path) {
	if !sqlite_lib { sqlite_lib = ffi_open("libsqlite3.so.0"); }
	check(sqlite_lib, "Install libsqlite3 to create source fixtures");
	let slot = h_take(8);
	check(!ffi_call_i32(sqlite_fn("open"), path, slot, 0, 0, 0, 0), "Cannot open SQLite fixture");
	fixture = load64(slot);
	return fixture;
}
fn close_sql() {
	check(!ffi_call_i32(sqlite_fn("close_v2"), fixture, 0, 0, 0, 0, 0), "Cannot close SQLite fixture");
	fixture = 0;
	return 1;
}
fn sqlite_file() { return temp("pupler.db"); }
fn new_sql(path) {
	open_sql(path);
	// This disposable source is closed before the importer reads it. Avoid
	// syncing every DDL statement in the legacy schema to the host disk.
	sql("PRAGMA synchronous=OFF");
	return sql(h_read("test/fixtures/legacy.sql"));
}
fn fixture_hash() {
	// Independent Argon2id fixture for the literal password "test-password".
	return "$argon2id$v=19$m=65536,t=2,p=1$+lS+tbR9ach8sOi7TOD2pA$p6pO8FPHVIkkzx64wiEp6r1+vJb2o0mHCSwHQsfd11M";
}
fn seed_user(editor) {
	new_sql(sqlite_file());
	sql(h_cat3(
		"INSERT INTO users (name,username,password_hash,is_admin,created_at,updated_at) VALUES ('Test Admin','test','",
		fixture_hash(), "',1,'2026-01-01T00:00:00.000Z','2026-01-01T00:00:00.000Z');"
	));
	if editor {
		sql("INSERT INTO shopping_list_members(shopping_list_id,user_id,role,created_at) VALUES (1,1,'editor','2026-01-01T00:00:00.000Z');");
		sql("INSERT INTO todo_list_members(todo_list_id,user_id,role,created_at) VALUES (1,1,2,'2026-01-01T00:00:00.000Z');");
	}
	return 1;
}
fn convert(source, dest, files) {
	return run_test(h_args(importer_exe(), source, dest, files, 0, 0), "", 0);
}
fn launch_fixture(vars) {
	if fixture { close_sql(); }
	let path = temp("pupler.flexdb");
	success(convert(sqlite_file(), path, 0));
	launch(path, vars, 0);
	cookie = login("test", "test-password");
	return cookie;
}
fn seeded(editor) { seed_user(editor); return launch_fixture(0); }
// Exercise the REST contract for explicit nulls as well as partial input.
fn stock_input(values) {
	let defaults = json("{\"ingredient_id\":null,\"product_id\":null,\"receipt_item_id\":null,\"container_id\":null}");
	add(defaults, "purchased_at", j_nothing());
	add(defaults, "expires_at", j_nothing());
	add(defaults, "consumed_at", j_nothing());
	add(defaults, "notes", j_nothing());
	return merge(defaults, values);
}
fn finish_case() {
	if external_client {
		h_trigger(external_client, "\n");
		success(h_wait(external_client));
	}
	stop_server();
	syscall(60, 0, 0, 0, 0, 0, 0);
	return 0;
}
fn new_account(username, password, admin) {
	return account_with_profile(username, password, admin, 0);
}

fn account_with_profile(username, password, admin, profile) {
	let fields = pair("username", j_text(username), "password", j_text(password));
	add(fields, "name", j_text(username));
	add(fields, "is_admin", j_boolean(admin));
	if profile { add(fields, "access_profile", j_text(profile)); }
	let created = create("/api/users", fields);
	return pair("id", j_get(created, "id"), "cookie", j_text(login(username, password)));
}
fn snapshot(session) { return http("GET", "/api/offline/snapshot", 0, cookie_header(session), 200); }
fn sync_session(session) { return j_get(http("GET", "/api/offline/sync", 0, cookie_header(session), 200), "sync_session"); }

fn reject_start(path, env, message) {
	let defaults = pair("PORT", j_text(free_port()), "DATA_PATH", j_text(work));
	let cmd = h_args(server_exe(), 0, 0, 0, 0, 0);
	if path {
		h_add(cmd, text_at(defaults, "PORT"));
		h_add(cmd, path);
	}
	let timeout = h_timeout;
	h_timeout = 5000;
	let result = run_test(cmd, "", merge(defaults, env));
	h_timeout = timeout;
	check(h_status(result) == 1, "Expected startup to fail with exit status 1");
	if message && !h_has(h_err(result), message) { check(0, h_cat("Unexpected startup error: ", h_err(result))); }
	return 1;
}

fn backup(source, target, expected) {
	let result = run_test(h_args(server_exe(), "--backup", source, target, 0, 0), "", 0);
	if h_status(result) != expected { check(0, h_cat("Unexpected backup status: ", h_err(result))); }
	return check(1, "");
}

fn session_check(session, code) { return http("GET", "/api/auth/session", 0, cookie_header(session), code); }
