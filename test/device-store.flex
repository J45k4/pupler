import "support/device.flex";

fn open_tab(key, db, actor) { return js("open", three(j_text(key), j_text(db), j_text(actor))); }
fn start_tab(key, account) {
	let args = one(j_text(key));
	if account { add(args, 0, account); }
	return js("start", args);
}
fn tab(key, method) { return js("call", two(j_text(key), j_text(method))); }
fn close_tab(key) { return tab(key, "close"); }
fn state_of(key) { return tab(key, "readState"); }
fn store_view(key) { return js("storeView", one(j_text(key))); }
fn history() { return js("history", 0); }
fn sent() { return j_get(history(), "sent"); }
fn online(enabled) { return js("online", one(j_boolean(enabled))); }
fn pause_on(phase) { return js("pause", one(j_text(phase))); }
fn save_args(key, path, method, body) {
	return add(four(j_text(key), j_text("save"), j_text(path), j_text(method)), 0, body);
}
fn store_save(key, path, method, body) { return js("call", save_args(key, path, method, body)); }
fn save_list(key, name) { return store_save(key, "/api/shopping-lists", "POST", obj("name", j_text(name))); }
fn save_item(key, list, name) {
	let body = pair("name", j_text(name), "shopping_list_id", j_get(list, "local_id"));
	return store_save(key, "/api/shopping-list-items", "POST", body);
}
fn open_device(account) {
	open_tab("a", "test-sync", "own");
	return start_tab("a", account);
}
fn two_tabs() {
	setup();
	let account = j_get(snapshot(cookie), "account");
	open_device(account);
	open_tab("b", "test-sync", "own");
	start_tab("b", account);
	return account;
}
fn sync_store() { online(1); return tab("a", "sync"); }
fn list_names() { return project_values(get("/api/shopping-lists"), "name"); }
fn failed_write(key, name) {
	return throws("call", save_args(key, "/api/shopping-lists", "POST", obj("name", j_text(name))));
}
fn check_timers(state, count, switch_time, end) {
	let stored = j_get(snapshot(cookie), "entries");
	let closed = 0;
	let stopped = 0;
	let row = j_first(stored);
	while row {
		check(valid_time(text_at(row, "ended_at")), "Running timer after outbox drained");
		if m_eq(text_at(row, "description"), "Edited A") && same(j_get(row, "ended_at"), switch_time) { closed = closed + 1; }
		if m_eq(text_at(row, "description"), "B") && same(j_get(row, "ended_at"), end) { stopped = stopped + 1; }
		has(member_of(at(state, "snapshot.entries"), "id", j_get(row, "id")), row);
		row = j_next(row);
	}
	count_is(stored, count * 2);
	return check(closed == count && stopped == count, "Missing timer edits");
}
fn save_switch(project, account, running) {
	let first = json("{\"description\":\"A\",\"started_at\":\"2026-03-20T10:00:00.000Z\"}");
	let second = json("{\"description\":\"B\",\"started_at\":\"2026-03-20T11:00:00.000Z\"}");
	let end = j_text("2026-03-20T12:00:00.000Z");
	add(first, "project_id", project);
	add(second, "project_id", project);
	let a = 0;
	let path = "/api/time-entries/start";
	if running { a = j_get(create(path, replace(first, "user_id", j_number(1))), "id"); }
	js("clearHistory", 0);
	open_tab("a", h_cat("timers-", m_int(running)), "own");
	start_tab("a", account);
	online(0);
	if !running { a = j_get(store_save("a", path, "POST", first), "local_id"); }
	let b = store_save("a", path, "POST", second);
	let previous = member_of(j_get(store_view("a"), "entries"), "id", a);
	expect(previous, "ended_at", j_get(second, "started_at"));
	let edit = replace(first, "description", j_text("Edited A"));
	add(edit, "ended_at", j_get(previous, "ended_at"));
	store_save("a", m_cat("/api/time-entries/", as_text(a)), "PATCH", edit);
	store_save("a", local_path("/api/time-entries/", b, "/stop"), "POST", obj("ended_at", end));
	sync_store();
	let result = state_of("a");
	close_tab("a");
	if running { expect(history(), "statuses", json("[200,200,200]")); }
	else { expect(history(), "statuses", json("[200,200,200,200]")); }
	expect(result, "queue", j_array());
	return check_timers(result, 2 - running, j_get(second, "started_at"), end);
}
fn future_revision() {
	seed_user(0);
	let start = dt_iso(-3000);
	let times = h_cat3(start, "','", start);
	sql(h_cat3("INSERT INTO projects(id,name,color,created_at,updated_at) VALUES (1,'Trial','#abcdef','", times, "');"));
	sql(h_cat3(
		"INSERT INTO time_entries(id,user_id,project_id,started_at,created_at,updated_at) VALUES (1,1,1,'",
		times, "','2099-01-01T00:00:00.000Z');"
	));
	return launch_fixture(0);
}
// Old clients persisted the frozen attempt but had no revision or epoch.
fn previous_state(original) {
	let command = json(h_cat(
		"{\"path\":\"/api/shopping-lists\",\"method\":\"POST\",\"body\":{\"name\":\"Uncertain\"},\"local_id\":-1,",
		"\"expected_running_id\":null,\"expected_updated_at\":null,\"base_operation_id\":null}"
	));
	add(command, "id", uuid());
	let client = uuid();
	let frozen = pair("account", j_get(original, "account"), "user_id", at(original, "user.id"));
	add(frozen, "client_id", client);
	add(frozen, "sync_session", uuid());
	add(frozen, "operations", one(command));
	let time = j_text("2026-03-01T10:00:00Z");
	let uncertain = replace(command, "attempt", frozen);
	add(uncertain, "time", time);
	add(uncertain, "title", j_text("Uncertain"));
	let changes = json("{\"path\":\"/api/time-entries/start\",\"title\":\"Start\",\"local_id\":-2}");
	add(changes, "time", time);
	add(changes, "id", uuid());
	add(changes, "body", obj("started_at", time));
	let legacy = pair("client", client, "snapshot", original);
	add(legacy, "next", j_number(-3));
	add(legacy, "queue", two(uncertain, merge(command, changes)));
	return add(legacy, "error", j_text(""));
}

fn run_device_store() {
	if begin_case("native / offline switching, editing the closed timer and stopping its successor drain on one device") {
		setup();
		let project = j_get(create("/api/projects", obj("name", j_text("Trial"))), "id");
		let account = j_get(snapshot(cookie), "account");
		save_switch(project, account, 1);
		save_switch(project, account, 0);
		finish_device();
	}
	if begin_case("native / a lost switch response restores the stopped row's own version when the clock moves backwards") {
		future_revision();
		let start = j_text(dt_iso(-1));
		let after = j_text("2099-01-01T00:00:00.001Z");
		open_device(j_get(snapshot(cookie), "account"));
		online(0);
		let fields = pair("project_id", j_number(1), "started_at", start);
		let b = store_save("a", "/api/time-entries/start", "POST", fields);
		store_save("a", "/api/time-entries/1", "PATCH", obj("description", j_text("First edit")));
		store_save("a", "/api/time-entries/1", "PATCH", obj("description", j_text("Second edit")));
		store_save("a", local_path("/api/time-entries/", b, "/stop"), "POST", obj("ended_at", j_text(dt_iso(0))));
		js("dropReply", 0);
		sync_store();
		count_is(j_get(state_of("a"), "queue"), 4);
		close_tab("a");
		restart();
		has(get("/api/time-entries/1"), pair("ended_at", start, "updated_at", after));
		let running = get("/api/time-entries/2");
		different(j_get(running, "updated_at"), after);
		online(1);
		open_device(0);
		expect(state_of("a"), "queue", j_array());
		close_tab("a");
		let payloads = sent();
		count_is(payloads, 5);
		equal(item(payloads, 1), item(payloads, 0));
		expect(payloads, "2.operations.0.expected_updated_at", after);
		expect(payloads, "3.operations.0.expected_updated_at", j_text("2099-01-01T00:00:00.002Z"));
		expect(payloads, "4.operations.0.expected_updated_at", j_get(running, "updated_at"));
		has(get("/api/time-entries/1"), json("{\"description\":\"Second edit\",\"updated_at\":\"2099-01-01T00:00:00.003Z\"}"));
		expect(get("/api/time-entries/2"), "ended_at", j_text(dt_iso(0)));
		expect(get("/api/time-report?range=all"), "total_seconds", j_number(3));
		finish_device();
	}
	if begin_case("native / an IndexedDB outbox recovers the exact request after a lost reply and a killed server") {
		setup();
		open_device(j_get(snapshot(cookie), "account"));
		online(0);
		let list = save_list("a", "Picnic");
		save_item("a", list, "Buns");
		count_is(at(state_of("a"), "snapshot.lists"), 1);
		expect(store_view("a"), "items.0.shopping_list_id", j_get(list, "local_id"));
		js("dropReply", 0);
		sync_store();
		let log = history();
		let wire = text_at(log, "wire.0");
		check(m_len(wire), "No send attempt");
		expect(log, "persisted.0", j_text(wire));
		count_is(j_get(state_of("a"), "queue"), 2);
		close_tab("a");
		restart();
		count_is(get("/api/shopping-lists"), 2);
		online(1);
		js("clearHistory", 0);
		open_device(0);
		let delivered = j_get(history(), "wire");
		count_is(delivered, 2);
		expect(delivered, "0", j_text(wire));
		expect(json(text_at(delivered, "1")), "operations.0.body.shopping_list_id", j_number(2));
		let saved = state_of("a");
		expect(saved, "queue", j_array());
		matches(saved, "snapshot.items", json("[{\"id\":1,\"name\":\"Buns\",\"shopping_list_id\":2}]"));
		count_is(get("/api/shopping-lists"), 2);
		count_is(get("/api/shopping-list-items"), 1);
		close_tab("a");
		finish_device();
	}
	if begin_case("native / a version 1 outbox keeps an uncertain old attempt and still sends an independent first attempt") {
		setup();
		let original = snapshot(cookie);
		let legacy = previous_state(original);
		let frozen = at(legacy, "queue.0.attempt");
		online(0);
		js("seed", two(j_text("test-sync"), legacy));
		open_device(0);
		equal(state_of("a"), legacy);
		count_is(j_get(store_view("a"), "lists"), 2);
		sync_store();
		let state = state_of("a");
		expect(state, "client", j_get(legacy, "client"));
		expect(state, "next", j_number(-3));
		count_is(j_get(state, "queue"), 1);
		check(m_len(text_at(state, "queue.0.error")), "Missing error after uncertain attempt");
		expect(state, "queue.0.attempt", frozen);
		expect(sent(), "0", frozen);
		expect(sent(), "1.operations.0.id", at(legacy, "queue.1.id"));
		expect(store_view("a"), "lists", j_get(original, "lists"));
		matches(store_view("a"), "entries", json("[{\"id\":1}]"));
		tab("a", "retry");
		count_is(sent(), 3);
		expect(sent(), "2", frozen);
		has(get("/api/shopping-lists"), j_get(original, "lists"));
		count_is(get("/api/time-entries"), 1);
		tab("a", "discard");
		let fresh = state_of("a");
		expect(fresh, "queue", j_array());
		let saved_at = at(fresh, "snapshot.saved_at");
		check(valid_time(as_text(saved_at)), "Missing snapshot save time");
		expect(fresh, "snapshot", replace(snapshot(cookie), "saved_at", saved_at));
		close_tab("a");
		finish_device();
	}
	if begin_case("native / discard after a stale edit reloads the winning version and never sends its dependent") {
		setup();
		let original = snapshot(cookie);
		open_device(j_get(original, "account"));
		online(0);
		let path = path_id("/api/shopping-lists", at(original, "lists.0"));
		store_save("a", path, "PATCH", obj("name", j_text("First")));
		store_save("a", path, "PATCH", obj("name", j_text("Second")));
		expect(store_view("a"), "lists.0.name", j_text("Second"));
		patch(path, obj("name", j_text("Winner")));
		sync_store();
		count_is(sent(), 1);
		let failed = state_of("a");
		count_is(j_get(failed, "queue"), 2);
		check(m_len(text_at(failed, "queue.0.error")), "Missing conflict reason");
		expect(failed, "queue.1.attempt", 0);
		expect(store_view("a"), "lists", j_get(original, "lists"));
		tab("a", "retry");
		let retries = sent();
		count_is(retries, 2);
		equal(item(retries, 1), item(retries, 0));
		tab("a", "discard");
		let fresh = state_of("a");
		expect(fresh, "queue", j_array());
		expect(fresh, "snapshot.lists.0.name", j_text("Winner"));
		expect(fresh, "snapshot.lists", j_get(snapshot(cookie), "lists"));
		close_tab("a");
		finish_device();
	}
	if begin_case("native / an account change invalidates the old tab and a login-page logout notifies other tabs") {
		setup();
		other_session = other_member();
		let account = j_get(snapshot(cookie), "account");
		let next = j_get(snapshot(other_session), "account");
		js("broadcast", 0);
		open_device(account);
		open_tab("b", "test-sync", "other");
		open_tab("login", "test-sync", "own");
		start_tab("b", next);
		equal(js("waitForLogout", one(j_text("a"))), j_boolean(1));
		tab("a", "deactivate");
		equal(tab("b", "activeAccount"), next);
		tab("login", "deactivate");
		equal(js("waitForLogout", one(j_text("b"))), j_boolean(1));
		equal(tab("b", "activeAccount"), 0);
		equal(state_of("b"), 0);
		close_tab("a");
		close_tab("b");
		close_tab("login");
		finish_device();
	}
	if begin_case("native / Web Locks serialize account sends and an aborted device write sends nothing") {
		setup();
		let account = j_get(snapshot(cookie), "account");
		js("locks", 0);
		open_device(account);
		open_tab("b", "test-sync", "own");
		start_tab("b", account);
		js("abortNextPut", 0);
		failed_write("a", "Aborted");
		expect(state_of("b"), "queue", j_array());
		count_is(sent(), 0);
		online(0);
		save_list("a", "Sent");
		js("clearHistory", 0);
		online(1);
		js("drain", two(j_text("a"), j_text("b")));
		count_is(sent(), 1);
		let lock = j_text(m_cat("test-sync-", as_text(account)));
		expect(history(), "locks", two(lock, lock));
		let names = list_names();
		count_is(names, 2);
		includes_row(names, j_text("Sent"));
		includes_row(names, j_text("Shopping"));
		close_tab("a");
		close_tab("b");
		finish_device();
	}
	if begin_case("native / a full session can rotate between the first attempts of two dependent writes") {
		rotating_sessions = two(uuid(), uuid());
		open_device(j_text("one"));
		online(0);
		let list = save_list("a", "Travel");
		save_item("a", list, "Coffee");
		sync_store();
		let deliveries = sent();
		equal(project_values(deliveries, "sync_session"), rotating_sessions);
		expect(deliveries, "1.operations.0.body.shopping_list_id", j_number(1));
		expect(state_of("a"), "queue", j_array());
		close_tab("a");
		finish_device();
	}
	if begin_case("native / two tabs without Web Locks send the same frozen operation and ignore a stale refresh") {
		two_tabs();
		pause_on("refresh");
		js("refreshLater", one(j_text("a")));
		online(0);
		save_list("b", "Train");
		online(1);
		js("pairSends", 0);
		js("drain", two(j_text("a"), j_text("b")));
		js("release", 0);
		let copies = j_get(history(), "wire");
		count_is(copies, 2);
		equal(item(copies, 1), item(copies, 0));
		let keys = j_first(j_split("a b", 32));
		while keys {
			let state = state_of(as_text(keys));
			expect(state, "queue", j_array());
			count_is(at(state, "snapshot.lists"), 2);
			close_tab(as_text(keys));
			keys = j_next(keys);
		}
		count_is(get("/api/shopping-lists"), 2);
		finish_device();
	}
	if begin_case("native / an old tab cannot acknowledge into a later activation of the same account") {
		setup();
		other_session = other_member();
		let account = j_get(snapshot(cookie), "account");
		let second = j_get(snapshot(other_session), "account");
		open_device(account);
		pause_on("reply");
		save_list("a", "Private");
		js("held", 0);
		open_tab("b", "test-sync", "other");
		start_tab("b", second);
		expect(state_of("b"), "snapshot.lists", j_array());
		tab("b", "deactivate");
		close_tab("b");
		online(0);
		open_tab("fresh", "test-sync", "own");
		start_tab("fresh", account);
		js("release", 0);
		tab("a", "sync");
		equal(state_of("a"), 0);
		failed_write("a", "Stale");
		count_is(j_get(state_of("fresh"), "queue"), 1);
		online(1);
		tab("fresh", "sync");
		expect(state_of("fresh"), "queue", j_array());
		count_is(get("/api/shopping-lists"), 2);
		tab("fresh", "deactivate");
		equal(tab("fresh", "activeAccount"), 0);
		close_tab("a");
		close_tab("fresh");
		finish_device();
	}
	return 0;
}
