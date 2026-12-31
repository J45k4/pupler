import "loopback.flex";
import "server.flex";

// Run only the packaged JavaScript modules in a dedicated worker. A fresh
// Chromium profile per case provides real isolated IndexedDB transactions,
// Web Locks and messaging, without ever opening the application UI.
global browser = 0;
global control = 0;
global other_session = 0;
global rotating_sessions = 0;
global slot = 0;

fn chromium_exe() {
	let custom = h_getenv("CHROME_BIN");
	if m_len(custom) {
		let path = h_absolute(custom);
		check(!syscall(21, path, 1, 0, 0, 0, 0), h_cat("Cannot execute CHROME_BIN at ", path));
		return path;
	}
	let name = j_first(j_split("chromium chromium-browser google-chrome google-chrome-stable chrome-headless-shell", 32));
	while name {
		let exe = h_executable(j_value(name));
		if h_exists(exe) { return exe; }
		name = j_next(name);
	}
	return check(0, "Install Chromium or set CHROME_BIN for the JavaScript module cases");
}
fn start_browser() {
	operation = "Start module worker";
	let chrome = chromium_exe();
	if !server { launch(temp("device.flexdb"), 0, 0); }
	open_peer();
	control = m_cat("/", h_hex(random_bytes(24), 24));
	let cmd = h_args(
		chrome, "--headless", "--no-first-run", "--disable-background-networking",
		"--disable-gpu", "--disable-dev-shm-usage"
	);
	h_add(cmd, "--disable-breakpad");
	h_add(cmd, "--disable-component-update");
	h_add(cmd, "--no-default-browser-check");
	h_add(cmd, "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1");
	h_add(cmd, h_cat("--user-data-dir=", temp("profile")));
	if !syscall(102, 0, 0, 0, 0, 0, 0) { h_add(cmd, "--no-sandbox"); }
	h_add(cmd, h_cat(peer_url, control));
	browser = spawn_test(cmd, "", 0);
	return 1;
}
fn stop_browser() {
	if !browser { return 0; }
	respond(204, "text/plain", "");
	syscall(62, load64(browser), 15, 0, 0, 0, 0);
	let end = net_now() + 2000;
	while net_now() < end && !h_pump(browser, 10) {}
	h_stop(browser);
	http_server_stop(peer);
	browser = 0;
	return 1;
}
fn worker_asset(path) {
	let js = "text/javascript; charset=utf-8";
	if m_eq(path, "/device.js") || m_eq(path, "/store.js") || m_eq(path, "/cache.js") {
		return respond(200, js, h_read(h_cat("test/fixtures", path)));
	}
	if m_eq(path, "/shell.js") {
		let source = as_text(http("GET", "/service-worker.js", 0, anonymous(), 200));
		return respond(200, js, h_cat3("export default function install(self, Request) {\n", source, "\n}"));
	}
	if m_eq(path, "/calendar.js") || m_eq(path, "/device-model.js") || m_eq(path, "/timer-picker.js")
		|| m_eq(path, "/flexscript/libs/monolith/sync.js")
		|| m_eq(path, "/flexscript/libs/monolith/sync-store.js")
		|| m_eq(path, "/flexscript/libs/monolith/sync-decisions.js") {
		return respond(200, js, as_text(http("GET", path, 0, anonymous(), 200)));
	}
	if m_eq(path, control) {
		let page = h_cat3(
			"<!doctype html><meta charset=utf-8><script>const worker = new Worker('/device.js?' + ",
			"location.pathname.slice(1), {type:'module'});worker.onerror = event => fetch(location.pathname, ",
			"{method:'POST', body:JSON.stringify({error:event.message || 'Module load failure'})})</script>"
		);
		return respond(200, "text/html", page);
	}
	return respond(404, "text/plain", "");
}
// Model a server with a single free operation per session. A new
// independent session must be discovered after every successful send.
fn one_slot(path, body) {
	if m_eq(path, "/snapshot") {
		return respond_json(json("{\"account\":\"one\",\"user\":{\"id\":1},\"lists\":[],\"items\":[],\"entries\":[]}"));
	}
	str_eq(path, "/sync");
	let current = item(rotating_sessions, slot);
	if !body { return respond_json(obj("sync_session", current)); }
	let code = 409;
	if same(j_get(body, "sync_session"), current) { code = 200; }
	let command = at(body, "operations.0");
	slot = slot + 1;
	let fields = pair("id", j_number(slot), "role", j_text("editor"));
	let row = pair("id", j_get(command, "id"), "status", j_number(code));
	add(row, "result", merge(j_get(command, "body"), fields));
	return respond_json(obj("results", one(row)));
}
fn device_transport(req, path) {
	let session = cookie;
	if h_starts(path, "/other/") { session = other_session; path = path + 6; }
	else if h_starts(path, "/own/") { path = path + 4; }
	else { return respond(404, "text/plain", ""); }
	let method = http_request_method(req);
	let body = 0;
	if m_eq(method, "POST") { body = json(peer_data(req)); }
	else { str_eq(method, "GET"); }
	check(m_eq(path, "/sync") || m_eq(path, "/snapshot"), "Unexpected sync endpoint");
	if rotating_sessions { return one_slot(path, body); }
	check(m_len(session), "No session for this account");
	let reply = request(method, m_cat("/api/offline", path), body, cookie_header(session));
	return respond(code_of(reply), "application/json", j_encode(response_body(reply)));
}
fn next_result() {
	let end = net_now() + 15000;
	while net_now() < end {
		if h_pump(browser, 0) { check(0, h_cat("Chromium exited: ", h_err(browser))); }
		let req = peer_next(10);
		if req {
			let path = http_request_path(req);
			if m_eq(path, control) && m_eq(http_request_method(req), "POST") {
				return json(peer_data(req));
			}
			if h_starts(path, control) && !m_eq(path, control) {
				device_transport(req, path + m_len(control));
			} else { worker_asset(path); }
		}
	}
	check(0, h_cat("Timed out waiting for the module worker\n", h_err(browser)));
	return 0;
}
fn js_result(name, args) {
	if !browser {
		start_browser();
		let ready = next_result();
		if j_get(ready, "error") { check(0, show(ready)); }
		expect(ready, "value", j_text("ready"));
	}
	operation = m_cat("Worker ", name);
	if !args { args = j_array(); }
	respond_json(pair("name", j_text(name), "args", args));
	return next_result();
}
fn js(name, args) {
	let result = js_result(name, args);
	if j_get(result, "error") { check(0, show(result)); }
	return j_get(result, "value");
}
fn throws(name, args) {
	let result = js_result(name, args);
	return check(m_len(j_string(result, "error")) > 0, "Expected the module to reject this call");
}
fn finish_device() { stop_browser(); return finish_case(); }

fn init_model(snapshot) { return js("init", one(snapshot)); }
fn model_state() { return js("state", 0); }
fn load_state(state) { return js("load", one(state)); }
fn view() { return js("view", 0); }
fn enqueue(path, method, data) { return js("enqueue", three(j_text(path), j_text(method), data)); }
fn timed(path, data, time) { return js("enqueue", four(j_text(path), j_text("POST"), data, j_text(time))); }
fn attempt(session) { return js("attempt", one(session)); }
fn ack(reply, code) { return equal(js("ack", one(reply)), j_number(code)); }
fn local_path(prefix, row, action) { return h_cat3(prefix, as_text(j_get(row, "local_id")), action); }
