import "support/device.flex";
import "support/mcp.flex";

fn deliver(payload) {
	let data = api("POST", "/api/offline/sync", payload, 200);
	count_is(j_get(data, "results"), 1);
	return at(data, "results.0");
}
fn project_named(name) { return create("/api/projects", obj("name", j_text(name))); }
fn start_running(project, extra) {
	let fields = pair("user_id", j_number(1), "project_id", j_get(project, "id"));
	return create("/api/time-entries/start", merge(fields, extra));
}
fn dispatch(path, mode, method) {
	return js("dispatch", three(j_text(path), j_text(mode), j_text(method)));
}
fn check_shell_files(requests) {
	let seen = j_array();
	let req = j_first(requests);
	while req {
		expect(req, "origin", j_text(peer_url));
		expect(req, "credentials", j_text("omit"));
		expect(req, "redirect", j_text("error"));
		expect(req, "cache", j_text("reload"));
		let path = text_at(req, "pathname");
		check(!h_starts(path, "/api/"), "Attempted to cache a private API response");
		contains_value(seen, j_text(path), 0);
		add(seen, 0, j_text(path));
		http("GET", path, 0, anonymous(), 200);
		req = j_next(req);
	}
	includes_row(seen, j_text("/offline"));
	return 1;
}

fn run_device_model() {
	if begin_case("native / the packaged worker caches only public shell assets and never intercepts data requests") {
		let shell = js("activate", 0);
		check_shell_files(j_get(shell, "requests"));
		expect(shell, "removed", one(j_text("pupler-flex-shell-old")));
		let file = j_first(j_split("sync sync-decisions sync-store", 32));
		while file {
			let path = h_cat3("/flexscript/libs/monolith/", as_text(file), ".js");
			equal(dispatch(path, "cors", "GET"), j_text(path));
			file = j_next(file);
		}
		equal(dispatch("/time/weekly", "navigate", "GET"), j_text("/offline"));
		equal(dispatch("/shoppinglist", "navigate", "GET"), j_text("/offline"));
		equal(dispatch("/offline/timer-picker.js", "cors", "GET"), j_text("/offline/timer-picker.js"));
		equal(dispatch("/offline/device-model.js", "cors", "GET"), j_text("/offline/device-model.js"));
		equal(dispatch("/offline/device-store.js", "cors", "GET"), j_text("/offline/device-store.js"));
		equal(dispatch("/api/time-entries?view=timer-options", "cors", "GET"), 0);
		equal(dispatch("/api/offline/snapshot", "navigate", "GET"), 0);
		equal(dispatch("/api/offline/sync", "cors", "POST"), 0);
		equal(dispatch("/login", "navigate", "GET"), 0);
		equal(dispatch("https://example.invalid/time", "navigate", "GET"), 0);
		equal(dispatch("/offline/device-model.js?private=1", "cors", "GET"), 0);
		finish_device();
	}
	if begin_case("native / offline timer options match the online search and include pending descriptions") {
		setup();
		let client = created_id("clients", obj("name", j_text("Käpy")));
		let project = created_id("projects", pair("name", j_text("Brochure"), "client_id", client));
		let other = project_named("Brochure");
		let old = project_named("Past");
		add_meeting("Design", 1, project, cookie);
		add_meeting("DESIGN", 2, project, cookie);
		add_meeting("Old work", 3, j_get(old, "id"), cookie);
		patch(path_id("/api/projects", old), obj("archived_at", j_text("2026-03-19T10:00:00Z")));
		init_model(snapshot(cookie));
		let path = "/api/time-entries?view=timer-options";
		equal(js("timerOptions", one(j_object())), get(path));
		let query = "KÄP  sig bro";
		equal(js("timerOptions", one(obj("q", j_text(query)))), get(h_cat3(path, "&q=", enc_url_component(query))));
		let only = obj("projects_only", j_number(1));
		let filtered = js("timerOptions", one(add(only, "q", j_text("KÄP  bro"))));
		equal(filtered, get(h_cat3(path, "&projects_only=1&q=", enc_url_component("KÄP  bro"))));
		equal(project_values(j_get(filtered, "projects"), "project_id"), one(project));
		expect(filtered, "descriptions", j_array());
		let page = json("{\"projects_only\":1,\"limit\":1,\"offset\":1}");
		let second = js("timerOptions", one(page));
		equal(second, get(m_cat(path, "&projects_only=1&limit=1&offset=1")));
		expect(second, "projects.0.project_id", j_get(other, "id"));
		expect(second, "more", j_boolean(0));
		let body = pair("project_id", project, "description", j_text("Proofreading"));
		timed("/api/time-entries/start", body, "2026-03-20T11:00:00Z");
		let results = js("timerOptions", one(obj("limit", j_number(1))));
		expect(results, "descriptions.0.description", j_text("Proofreading"));
		expect(results, "more", j_boolean(1));
		let next_page = js("timerOptions", one(json("{\"limit\":1,\"offset\":1}")));
		expect(next_page, "descriptions.0.description", j_text("DESIGN"));
		expect(next_page, "more", j_boolean(0));
		finish_device();
	}
	if begin_case("native / timer options rank exact project and description matches ahead of matches across fields") {
		setup();
		let exact = created_id("projects", obj("name", j_text("Project 149")));
		let other = created_id("projects", obj("name", j_text("Other project")));
		let prefix = project_named("project 149 review");
		let loose = project_named("A project 149");
		add_meeting("Task 149", 1, other, cookie);
		add_meeting("Task 149 review", 2, other, cookie);
		let path = "/api/time-entries?view=timer-options&q=";
		let options = get(m_cat(path, "project%20149"));
		let ranked = js("timerChoices", two(options, j_text("project 149")));
		count_is(ranked, 5);
		expect(ranked, "0.project_id", exact);
		expect(ranked, "0.description", j_nothing());
		init_model(snapshot(cookie));
		let query = json("{\"q\":\"PROJECT 149\",\"projects_only\":1,\"limit\":1}");
		let ids = three(exact, j_get(prefix, "id"), j_get(loose, "id"));
		let offset = 0;
		while offset < 3 {
			let page = get(h_cat3(path, "PROJECT%20149&projects_only=1&limit=1&offset=", m_int(offset)));
			equal(page, js("timerOptions", one(merge(query, obj("offset", j_number(offset))))));
			expect(page, "projects.0.project_id", item(ids, offset));
			expect(page, "more", j_boolean(offset < 2));
			offset = offset + 1;
		}
		ranked = js("timerChoices", two(get(m_cat(path, "task%20149")), j_text("Task 149")));
		expect(ranked, "0.description", j_text("Task 149"));
		expect(ranked, "1.description", j_text("Task 149 review"));
		finish_device();
	}
	if begin_case("native / a retried switch uses its committed stop revision and cannot overwrite a later edit") {
		setup();
		let project = project_named("Trial");
		let a = start_running(project, obj("started_at", j_text("2026-03-20T10:00:00Z")));
		let path = path_id("/api/time-entries", a);
		init_model(snapshot(cookie));
		let b = timed("/api/time-entries/start", obj("project_id", j_get(project, "id")), "2026-03-20T11:00:00Z");
		enqueue(path, "PATCH", obj("description", j_text("Offline")));
		timed(local_path("/api/time-entries/", b, "/stop"), j_object(), "2026-03-20T12:00:00Z");
		let session = sync_session(cookie);
		let sent = attempt(session);
		let first = deliver(sent);
		let closed = get(path);
		expect(closed, "ended_at", j_text("2026-03-20T11:00:00.000Z"));
		different(j_get(closed, "updated_at"), j_get(a, "updated_at"));
		let other = patch(path, obj("description", j_text("Other device")));
		different(j_get(other, "updated_at"), j_get(closed, "updated_at"));
		restart();
		let retry = attempt(uuid());
		equal(retry, sent);
		let replay = deliver(retry);
		equal(replay, first);
		ack(replay, 1);
		let saved = member_of(at(model_state(), "snapshot.entries"), "id", j_get(a, "id"));
		expect(saved, "updated_at", j_get(closed, "updated_at"));
		let edit = attempt(session);
		expect(edit, "operations.0.expected_updated_at", j_get(closed, "updated_at"));
		let conflict = deliver(edit);
		expect(conflict, "status", j_number(409));
		ack(conflict, -1);
		equal(js("next", 0), 0);
		expect(get(path), "description", j_text("Other device"));
		count_is(get("/api/time-entries"), 2);
		finish_device();
	}
	if begin_case("native / an MCP project merge makes an older queued timer edit stale") {
		setup();
		connect_mcp("time:write projects:write");
		let source = project_named("From");
		let target = project_named("To");
		let entry = start_running(source, obj("description", j_text("Original")));
		let path = path_id("/api/time-entries", entry);
		init_model(snapshot(cookie));
		enqueue(path, "PATCH", obj("description", j_text("Old edit")));
		mcp("merge_projects", pair("source_id", j_get(source, "id"), "target_id", j_get(target, "id")));
		let current = get(path);
		expect(current, "project_id", j_get(target, "id"));
		later(j_get(current, "updated_at"), j_get(entry, "updated_at"));
		let reply = deliver(attempt(sync_session(cookie)));
		expect(reply, "status", j_number(409));
		ack(reply, -1);
		expect(get(path), "description", j_text("Original"));
		finish_device();
	}
	if begin_case("access / the offline model enforces list roles, refreshes revoked access and preserves an uncertain request") {
		setup();
		let session = other_member();
		let list = member_list("Household", "contributor");
		let path = item_path(list);
		let initial = snapshot(session);
		init_model(initial);
		let done = obj("done", j_boolean(1));
		let edit = obj("name", j_text("Another name"));
		throws("enqueue", three(j_text(path), j_text("PATCH"), merge(done, edit)));
		throws("enqueue", three(j_text(path), j_text("DELETE"), j_object()));
		throws("enqueue", three(j_text(path_id("/api/shopping-lists", list)), j_text("PATCH"), edit));
		enqueue(path, "PATCH", done);
		expect(view(), "items.0.done", j_boolean(1));
		let frozen = attempt(sync_session(session));
		let current = replace(model_state(), "revision", j_number(12));
		load_state(current);
		set_rules("{\"shopping_lists\":\"view\",\"time\":\"view\"}");
		let reduced = snapshot(session);
		equal(js("accessUpdate", two(snapshot(cookie), j_number(12))), j_boolean(0));
		equal(js("accessUpdate", two(reduced, j_number(11))), j_boolean(0));
		expect(view(), "items.0.done", j_boolean(1));
		equal(js("accessUpdate", two(reduced, j_number(12))), j_boolean(1));
		expect(view(), "items.0.done", j_boolean(0));
		expect(model_state(), "queue.0.title", 0);
		expect(model_state(), "queue.0.attempt", frozen);
		throws("enqueue", three(j_text(path), j_text("PATCH"), done));
		throws("enqueue", three(j_text("/api/time-entries/start"), j_text("POST"), j_object()));
		throws("enqueue", three(j_text("/api/shopping-lists"), j_text("POST"), edit));
		set_rules("{}");
		equal(js("accessUpdate", two(snapshot(session), j_number(12))), j_boolean(1));
		expect(view(), "items", j_array());
		expect(view(), "lists", j_array());
		expect(model_state(), "queue.0.attempt", frozen);
		finish_device();
	}
	if begin_case("native / device queue confirms dependencies, persists exact retries and isolates accounts") {
		setup();
		let other = other_member();
		let project = project_named("Pupler");
		let original = snapshot(cookie);
		expect(original, "user.password_hash", 0);
		count_is(j_get(original, "lists"), 1);
		count_is(j_get(snapshot(other), "lists"), 0);
		init_model(original);
		let list = enqueue("/api/shopping-lists", "POST", obj("name", j_text("Weekend")));
		let fields = pair("name", j_text("Tea"), "shopping_list_id", j_get(list, "local_id"));
		let item = enqueue("/api/shopping-list-items", "POST", fields);
		enqueue(local_path("/api/shopping-list-items/", item, ""), "PATCH", obj("done", j_boolean(1)));
		let row = timed("/api/time-entries/start", obj("project_id", j_get(project, "id")), "2026-03-01T10:00:00Z");
		timed(local_path("/api/time-entries/", row, "/stop"), j_object(), "2026-03-01T11:30:00Z");
		expect(view(), "entries.0.ended_at", j_text("2026-03-01T11:30:00Z"));
		expect(view(), "items.0.done", j_boolean(1));
		count_is(j_get(js("source", 0), "items"), 0);
		let session = sync_session(cookie);
		let payload = attempt(session);
		api("POST", "/api/offline/sync", replace(payload, "account", j_text("wrong")), 401);
		http("POST", "/api/offline/sync", payload, cookie_header(other), 401);
		expect(deliver(payload), "status", j_number(200));
		equal(js("cloneAttempt", one(uuid())), payload);
		let i = 0;
		while i < 5 {
			let answer = deliver(attempt(session));
			expect(answer, "status", j_number(200));
			ack(answer, 1);
			i = i + 1;
		}
		expect(model_state(), "queue", j_array());
		let fresh = snapshot(cookie);
		count_is(j_get(fresh, "lists"), 2);
		matches(fresh, "items.0", json("{\"name\":\"Tea\",\"done\":true,\"shopping_list_id\":2}"));
		count_is(j_get(fresh, "entries"), 1);
		expect(fresh, "entries.0.ended_at", j_text("2026-03-01T11:30:00.000Z"));
		expect(view(), "entries.0.id", at(fresh, "entries.0.id"));
		finish_device();
	}
	if begin_case("native / offline conflict blocks its dependents while independent shopping changes can sync") {
		init_model(json("{\"lists\":[],\"items\":[],\"entries\":[],\"user\":{\"id\":1}}"));
		let start = enqueue("/api/time-entries/start", "POST", j_object());
		let path = local_path("/api/time-entries/", start, "");
		throws("enqueue", three(j_text(m_cat(path, "/stop")), j_text("POST"), j_object()));
		enqueue(path, "PATCH", obj("description", j_text("review")));
		let list = enqueue("/api/shopping-lists", "POST", obj("name", j_text("Local")));
		attempt(uuid());
		ack(add(pair("id", j_get(start, "id"), "status", j_number(409)), "error", j_text("Review")), -1);
		expect(js("next", 0), "id", j_get(list, "id"));
		let fields = js("fromFields", one(j_text("action=x&token=secret&done=false&name=test&quantity=2.5&project_id=")));
		equal(fields, json("{\"name\":\"test\",\"quantity\":2.5,\"done\":false,\"project_id\":null}"));
		finish_device();
	}
	return 0;
}
