import "support/mcp.flex";

global device_cookie = 0;
global envelope = 0;

fn device(user, session) {
	device_cookie = session;
	envelope = pair("user_id", j_number(user), "client_id", uuid());
	return add(envelope, "sync_session", sync_session(session));
}
fn op(method, path, body) {
	let command = pair("id", uuid(), "method", j_text(method));
	add(command, "path", j_text(path));
	return add(command, "body", body);
}
fn local_create(id, path, body) { return add(op("POST", path, body), "local_id", j_number(id)); }
fn named_list(id, name) { return local_create(id, "/api/shopping-lists", obj("name", j_text(name))); }
fn named_item(id, name, list) {
	return local_create(id, "/api/shopping-list-items", pair("name", j_text(name), "shopping_list_id", j_number(list)));
}
fn based_on(command, previous) { return replace(command, "base_operation_id", j_get(previous, "id")); }
fn submit(session, fields, operations, status) {
	let body = replace(fields, "operations", operations);
	return http("POST", "/api/offline/sync", body, cookie_header(session), status);
}
fn batch_with(operations, extra) {
	let reply = submit(device_cookie, merge(envelope, extra), operations, 200);
	let results = j_get(reply, "results");
	equal(project_values(results, "id"), project_values(operations, "id"));
	return results;
}
fn batch(operations) { return batch_with(operations, 0); }
fn send_one(operation) { return item(batch(one(operation)), 0); }
fn statuses(results, expected) { return equal(project_values(results, "status"), json(expected)); }
fn old_entry(i) {
	let start = dt_instant("2025-01-01T10:00:00Z") + i * 120000;
	let range = pair("started_at", j_text(dt_iso(start)), "ended_at", j_text(dt_iso(start + 60000)));
	return add(range, "project_id", j_number(1));
}
fn fill_history(entries) {
	let limit = 251;
	if entries { limit = 502; }
	let i = 0;
	while i < limit {
		let mark = m_mark();
		let host = h_mark();
		if entries {
			create("/api/time-entries", add(old_entry(i), "user_id", j_number(1)));
		} else {
			let data = json("{\"quantity\":1,\"unit\":\"pcs\",\"done\":false,\"removed\":true}");
			create("/api/shopping-list-items", add(data, "name", j_text(m_cat("Archived ", m_int(i)))));
		}
		operation = 0;
		m_reset(mark);
		h_reset(host);
		i = i + 1;
	}
	return 1;
}
fn begin_timer(id, hour, project) {
	let start = j_text(h_cat3("2026-03-20T", hour, ":00:00Z"));
	return local_create(id, "/api/time-entries/start", pair("project_id", project, "started_at", start));
}
fn retry_item(n) { return named_item(0 - n, m_cat("Retry ", m_int(n)), 1); }
fn renamed(command, label) { return replace(command, "body", replace(j_get(command, "body"), "name", j_text(label))); }
fn check_ids(rows, ids) {
	count_is(rows, j_count(ids));
	let id = j_first(ids);
	let seen = j_array();
	while id {
		contains_value(seen, id, 0);
		add(seen, 0, id);
		check(member_of(rows, "id", id), "Missing saved row");
		id = j_next(id);
	}
	return 1;
}
fn share_list(list, role) {
	return create(indexed("/api/shopping-lists", list, "/members"), pair("username", j_text("other"), "role", j_text(role)));
}
fn member_list(name, role) {
	let list = create("/api/shopping-lists", obj("name", j_text(name)));
	let body = json("{\"quantity\":1,\"unit\":\"pcs\",\"done\":false}");
	add(body, "name", j_text(name));
	add(body, "shopping_list_id", j_get(list, "id"));
	let entry = create("/api/shopping-list-items", body);
	if role { share_list(list, role); }
	return add(list, "item_id", j_get(entry, "id"));
}
fn item_path(list) { return m_cat("/api/shopping-list-items/", m_int(int_at(list, "item_id"))); }
fn mark_done(list) { return op("PATCH", item_path(list), obj("done", j_boolean(1))); }
fn record_for(user, project) {
	let data = json("{\"started_at\":\"2026-03-20T09:00:00Z\",\"ended_at\":\"2026-03-20T10:00:00Z\"}");
	add(data, "user_id", j_number(user));
	return op("POST", "/api/time-entries", add(data, "project_id", project));
}

fn run_offline() {
	if begin_case("native / saved history extends the device window only for opened, still-accessible rows") {
		setup();
		let other = other_member();
		create("/api/projects", obj("name", j_text("Study")));
		fill_history(1);
		http("POST", "/api/time-entries", old_entry(503), cookie_header(other), 201);
		create("/api/shopping-lists/1/members", json("{\"username\":\"other\",\"role\":\"viewer\"}"));
		fill_history(0);
		let regular = snapshot(cookie);
		count_is(j_get(regular, "entries"), 500);
		count_is(j_get(regular, "items"), 250);
		expect(regular, "incomplete_before", j_get(old_entry(1), "ended_at"));
		let query = "/api/offline/snapshot?entries=1,1,3,503,600&items=1,1,2";
		let opened = get(query);
		expect(opened, "kept_entries", json("[1]"));
		expect(opened, "kept_items", json("[1]"));
		count_is(j_get(opened, "entries"), 501);
		count_is(j_get(opened, "items"), 251);
		has(last(j_get(opened, "entries")), add(old_entry(0), "id", j_number(1)));
		let shared = http("GET", query, 0, cookie_header(other), 200);
		expect(shared, "kept_items", json("[1]"));
		count_is(j_get(shared, "entries"), 1);
		expect(shared, "entries.0.id", j_number(503));
		remove("/api/shopping-lists/1/members/2");
		expect(http("GET", query, 0, cookie_header(other), 200), "items", j_array());
		remove("/api/time-entries/1");
		expect(get(query), "kept_entries", j_array());
		let many = "entries=1";
		let i = 0;
		while i < 100 { many = m_cat(many, ",1"); i = i + 1; }
		let invalid = four(j_text("entries=1,-2"), j_text("items=0"), j_text("entries=abc"), j_text(many));
		let param = j_first(invalid);
		while param {
			api("GET", m_cat("/api/offline/snapshot?", j_value(param)), 0, 400);
			param = j_next(param);
		}
		finish_case();
	}
	if begin_case("native / offline batches resolve local IDs, reject stale timers and replay safely") {
		setup();
		device(1, cookie);
		let list = named_list(-1, "Picnic");
		let item = named_item(-2, "Apples", -1);
		let discard = op("DELETE", "/api/shopping-list-items/-2", j_object());
		let blocked = op("POST", "/api/users", obj("name", j_text("blocked")));
		let queued = four(list, blocked, item, discard);
		let first = batch(queued);
		statuses(first, "[200,400,200,200]");
		expect(first, "2.result.shopping_list_id", j_number(2));
		check(valid_time(text_at(first, "3.result.removed_at")), "Expected removal time");
		equal(batch(queued), first);
		count_is(get("/api/shopping-list-items?removed=true"), 1);
		count_is(get("/api/shopping-lists"), 2);
		statuses(batch_with(one(list), obj("client_id", uuid())), "[409]");
		expect(send_one(renamed(list, "Other")), "status", j_number(409));
		submit(cookie, replace(envelope, "user_id", j_number(2)), one(item), 401);
		let project = create("/api/projects", obj("name", j_text("New")));
		let start = begin_timer(-3, "09", j_get(project, "id"));
		let stop = based_on(op("POST", "/api/time-entries/-3/stop", obj("ended_at", j_text("2026-03-20T09:45:00Z"))), start);
		expect(send_one(start), "result.ended_at", j_nothing());
		let duplicate = replace(replace(start, "id", uuid()), "local_id", j_number(-4));
		expect(send_one(duplicate), "status", j_number(409));
		let stale = replace(stop, "base_operation_id", j_nothing());
		add(stale, "expected_updated_at", j_text("2001-01-01T10:00:00Z"));
		expect(send_one(stale), "status", j_number(409));
		expect(send_one(stop), "status", j_number(200));
		expect(get("/api/time-entries/1"), "ended_at", j_text("2026-03-20T09:45:00.000Z"));
		restart();
		equal(sync_session(cookie), j_get(envelope, "sync_session"));
		equal(batch(queued), first);
		statuses(batch_with(one(list), obj("sync_session", uuid())), "[409]");
		expect(send_one(renamed(list, "Mismatch")), "status", j_number(409));
		count_is(get("/api/shopping-lists"), 2);
		finish_case();
	}
	if begin_case("native / a switch receipt versions both timers in a batch and rechecks access to the stopped one") {
		setup();
		device(2, other_member());
		let project = j_get(create("/api/projects", obj("name", j_text("Timers"))), "id");
		let a = begin_timer(-1, "10", project);
		let b = based_on(begin_timer(-2, "11", project), a);
		add(b, "expected_running_id", j_get(a, "local_id"));
		let edit = based_on(op("PATCH", "/api/time-entries/-1", obj("description", j_text("Updated"))), b);
		let finish = based_on(op("POST", "/api/time-entries/-2/stop", obj("ended_at", j_text("2026-03-20T12:00:00Z"))), b);
		let changes = four(a, b, edit, finish);
		let results = batch(changes);
		statuses(results, "[200,200,200,200]");
		let stopped = at(results, "1.result.stopped");
		let expected = pair("id", at(results, "0.result.id"), "previous_updated_at", at(results, "0.result.updated_at"));
		equal(stopped, add(expected, "updated_at", j_get(stopped, "updated_at")));
		later(j_get(stopped, "updated_at"), j_get(stopped, "previous_updated_at"));
		later(at(results, "2.result.updated_at"), j_get(stopped, "updated_at"));
		expect(results, "2.result.description", j_text("Updated"));
		expect(results, "3.result.ended_at", j_text("2026-03-20T12:00:00.000Z"));
		equal(batch(changes), results);
		let c = begin_timer(-3, "13", project);
		let stale = replace(edit, "id", uuid());
		let unrelated = replace(replace(edit, "id", uuid()), "path", j_text("/api/time-entries/-3"));
		statuses(batch(three(c, stale, unrelated)), "[200,409,409]");
		patch(path_id("/api/time-entries", stopped), obj("user_id", j_number(1)));
		let replay = send_one(b);
		expect(replay, "status", j_number(200));
		expect(replay, "result.id", at(results, "1.result.id"));
		expect(replay, "result.stopped", j_nothing());
		expect(send_one(replace(edit, "id", uuid())), "status", j_number(404));
		finish_case();
	}
	if begin_case("native / offline delivery retries publish once across parallel requests, mixed batches and restart") {
		setup();
		device(1, cookie);
		let first = retry_item(1);
		let payload = replace(envelope, "operations", one(first));
		let replies = race("POST", "/api/offline/sync", payload, 0, 8);
		let reference = response_body(item(replies, 0));
		expect(reference, "results.0.status", j_number(200));
		let reply = j_first(replies);
		while reply {
			equal(require_status(reply, 200), reference);
			reply = j_next(reply);
		}
		let final = retry_item(49);
		let between = j_array();
		let i = 2;
		while i < 49 { add(between, 0, retry_item(i)); i = i + 1; }
		let operations = extend_array(one(first), between);
		add(operations, 0, renamed(final, ""));
		add(operations, 0, first);
		let results = batch(operations);
		count_is(results, 50);
		equal(item(results, 0), item(results, 49));
		i = 0;
		while i < 50 {
			let expected = 200;
			if i == 48 { expected = 400; }
			expect(item(results, i), "status", j_number(expected));
			i = i + 1;
		}
		let corrected = batch(three(final, first, final));
		expect(corrected, "0.status", j_number(200));
		equal(item(corrected, 0), item(corrected, 2));
		equal(item(corrected, 1), item(results, 0));
		statuses(batch(two(retry_item(1), renamed(first, "Changed"))), "[409,409]");
		let middle = subarray(results, 1, 48);
		equal(batch(reversed(between)), reversed(middle));
		let ids = project_values(subarray(results, 0, 48), "result.id");
		add(ids, 0, at(corrected, "0.result.id"));
		count_is(ids, 49);
		check_ids(get("/api/shopping-list-items"), ids);
		restart();
		equal(batch(two(first, final)), two(item(results, 0), item(corrected, 0)));
		equal(batch(between), middle);
		statuses(batch(two(retry_item(1), renamed(first, "Changed"))), "[409,409]");
		check_ids(get("/api/shopping-list-items"), ids);
		finish_case();
	}
	if begin_case("native / sync receipts, type-safe dependencies and versions survive a cold backup") {
		setup();
		device(1, cookie);
		add(envelope, "account", j_get(snapshot(cookie), "account"));
		let command = named_list(-1, "Travel");
		let list = send_one(command);
		expect(list, "status", j_number(200));
		let saved = temp("sync-backup.flexdb");
		stop_server();
		backup(db_file, saved, 0);
		launch(saved, 0, port);
		equal(sync_session(cookie), j_get(envelope, "sync_session"));
		equal(send_one(command), list);
		let item = named_item(-2, "Tea", -1);
		let added = send_one(item);
		expect(added, "result.shopping_list_id", at(list, "result.id"));
		let change = op("PATCH", "/api/shopping-list-items/-2", obj("done", j_boolean(1)));
		let wrong_type = replace(change, "path", j_text("/api/shopping-list-items/-1"));
		let wrong_base = based_on(change, command);
		let wrong_field = named_item(-3, "Missing", -2);
		let alias = replace(change, "local_id", j_number(-4));
		statuses(batch(four(wrong_type, wrong_base, wrong_field, alias)), "[409,409,409,400]");
		statuses(batch_with(one(change), obj("client_id", uuid())), "[409]");
		statuses(batch_with(one(change), obj("sync_session", uuid())), "[409]");
		expect(send_one(based_on(change, item)), "result.done", j_boolean(1));
		let path = path_id("/api/shopping-list-items", j_get(added, "result"));
		let edited = patch(path, obj("name", j_text("Coffee")));
		let stale = op("PATCH", text_at(change, "path"), obj("done", j_boolean(0)));
		add(stale, "expected_updated_at", j_text("2001-01-01T10:00:00Z"));
		expect(send_one(stale), "status", j_number(409));
		expect(send_one(replace(stale, "expected_updated_at", j_get(edited, "updated_at"))), "status", j_number(200));
		equal(send_one(item), added);
		let expected = pair("id", at(added, "result.id"), "name", j_text("Coffee"));
		has(get("/api/shopping-list-items"), one(add(expected, "done", j_boolean(0))));
		finish_case();
	}
	if begin_case("native / two writes based on one offline version cannot both win in the same millisecond") {
		setup();
		device(1, cookie);
		let operations = j_array();
		let i = 0;
		while i < 10 {
			let list = named_list(0 - i - 1, m_cat("Original ", m_int(i)));
			let path = m_cat("/api/shopping-lists/", as_text(j_get(list, "local_id")));
			let first = op("PATCH", path, obj("name", j_text(m_cat("First ", m_int(i)))));
			let stale = op("PATCH", path, obj("name", j_text(m_cat("Stale ", m_int(i)))));
			extend_array(operations, three(list, based_on(first, list), based_on(stale, list)));
			i = i + 1;
		}
		let results = batch(operations);
		count_is(results, 30);
		i = 0;
		while i < 30 {
			let group = subarray(results, i, i + 3);
			statuses(group, "[200,200,409]");
			later(at(group, "1.result.updated_at"), at(group, "0.result.updated_at"));
			i = i + 3;
		}
		let saved = j_first(get("/api/shopping-lists"));
		while saved {
			check(!h_starts(text_at(saved, "name"), "Stale"), "A stale rename succeeded");
			saved = j_next(saved);
		}
		finish_case();
	}
	if begin_case("native / a restart preserves replay permissions and never accepts a different account or client") {
		setup();
		let other = other_member();
		device(2, other);
		let original = merge(envelope, 0);
		add(envelope, "account", j_get(snapshot(other), "account"));
		let list = create("/api/shopping-lists", obj("name", j_text("Together")));
		share_list(list, "editor");
		let command = op("POST", "/api/shopping-list-items", pair("name", j_text("Tea"), "shopping_list_id", j_get(list, "id")));
		let queued = one(command);
		let created = submit(other, envelope, queued, 200);
		expect(created, "results.0.status", j_number(200));
		remove(indexed("/api/shopping-lists", list, "/members/2"));
		restart();
		let denied = send_one(command);
		expect(denied, "status", j_number(404));
		expect(denied, "result", 0);
		submit(cookie, envelope, queued, 401);
		submit(other, replace(envelope, "account", j_text("")), queued, 401);
		statuses(batch_with(queued, obj("client_id", uuid())), "[409]");
		expect(submit(cookie, replace(original, "user_id", j_number(1)), queued, 200), "results.0.status", j_number(409));
		share_list(list, "viewer");
		equal(submit(other, envelope, queued, 200), created);
		count_is(get("/api/shopping-list-items"), 1);
		finish_case();
	}
	if begin_case("native / offline retries recheck both time entry owners and preserve deletion acknowledgements") {
		setup();
		let other = other_member();
		device(2, other);
		let project = j_get(create("/api/projects", obj("name", j_text("Shared project"))), "id");
		let own = record_for(2, project);
		let first = send_one(own);
		expect(first, "status", j_number(200));
		equal(send_one(own), first);
		patch(path_id("/api/time-entries", j_get(first, "result")), obj("user_id", j_number(1)));
		expect(send_one(own), "status", j_number(404));
		patch("/api/users/2", obj("is_admin", j_boolean(1)));
		let team = record_for(1, project);
		let second = send_one(team);
		expect(second, "status", j_number(200));
		let reassigned = path_id("/api/time-entries", j_get(second, "result"));
		patch(reassigned, obj("user_id", j_number(2)));
		patch("/api/users/2", pair("is_admin", j_boolean(0), "access_profile", j_text("member")));
		http("GET", reassigned, 0, cookie_header(other), 200);
		expect(send_one(team), "status", j_number(404));
		let deletion = op("DELETE", reassigned, j_object());
		let receipt = send_one(deletion);
		expect(receipt, "result", pair("deleted", j_boolean(1), "id", at(second, "result.id")));
		equal(send_one(deletion), receipt);
		api("GET", reassigned, 0, 404);
		finish_case();
	}
	if begin_case("native / list permissions follow the exact list and member across REST, MCP and offline changes") {
		setup();
		let other = other_member();
		let token = access(authorize("shopping_lists:read shopping_lists:write", other));
		let editable = member_list("Editable", "editor");
		let shared = member_list("Shared", "viewer");
		let hidden = member_list("Private", 0);
		device(2, other);
		check_ids(j_get(snapshot(other), "items"), two(j_get(editable, "item_id"), j_get(shared, "item_id")));
		http("GET", item_path(hidden), 0, cookie_header(other), 404);
		let ref = obj("item_id", j_get(shared, "item_id"));
		expect(mcp_with("get_shopping_list_item", ref, token), "name", j_text("Shared"));
		rejected_with("update_shopping_list_item", replace(ref, "changes", obj("done", j_boolean(1))), token);
		let edit = mark_done(editable);
		statuses(batch(three(edit, mark_done(shared), mark_done(hidden))), "[200,403,404]");
		expect(send_one(edit), "result.id", j_get(editable, "item_id"));
		expect(get(item_path(editable)), "done", j_boolean(1));
		expect(get(item_path(shared)), "done", j_boolean(0));
		expect(get(item_path(hidden)), "done", j_boolean(0));
		remove(indexed("/api/shopping-lists", editable, "/members/2"));
		check_ids(j_get(snapshot(other), "items"), one(j_get(shared, "item_id")));
		http("GET", item_path(editable), 0, cookie_header(other), 404);
		rejected_with("get_shopping_list_item", obj("item_id", j_get(editable, "item_id")), token);
		expect(send_one(mark_done(editable)), "status", j_number(404));
		let replay = send_one(edit);
		expect(replay, "status", j_number(404));
		expect(replay, "result", 0);
		finish_case();
	}
	return 0;
}
