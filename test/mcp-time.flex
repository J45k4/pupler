import "support/policy.flex";

fn time_start() { return "2026-03-16T08:00:00.000Z"; }
fn time_end() { return "2026-03-16T09:00:00.000Z"; }
fn time_after() { return "2026-03-16T10:00:00.000Z"; }
fn time_personal() { return "time:read time:write projects:read projects:write clients:read clients:write"; }
fn time_admin_scopes() { return "time:read_all time:write_all"; }
fn time_server(seed) {
	seed_user(0);
	if seed { sql(h_read(h_cat3("test/fixtures/time-", seed, ".sql"))); }
	launch_fixture(0);
	return connect_mcp(time_personal());
}
fn mcp_project(name) { return j_get(mcp("create_project", obj("name", j_text(name))), "id"); }
fn manual_entry(id, input, token) {
	let defaults = pair("started_at", j_text(time_start()), "ended_at", j_text(time_end()));
	add(defaults, "project_id", id);
	return mcp_with("create_time_entry", merge(defaults, input), token);
}
fn write_only(result) {
	kind_is(j_get(result, "id"), 1);
	return equal(result, pair("id", j_get(result, "id"), "success", j_boolean(1)));
}
fn time_race(name, fields) { return one_tool_winner(race_tool(mcp_token, name, fields)); }

fn time_catalog() {
	let tools = list_tools(mcp_token);
	let unrelated = access(authorize("products:read", cookie));
	let groups = expected_groups();
	let gates = expected_gates(groups);
	let scopes = j_split(time_personal(), 32);
	let group = j_first(scopes);
	let count = 0;
	while group {
		let scope = j_value(group);
		let name = j_first(j_get(groups, scope));
		while name {
			let tool_name = j_value(name);
			let entry = member_of(tools, "name", name);
			check(entry, h_cat("Tool not advertised: ", tool_name));
			let destructive = h_starts(tool_name, "delete_") || h_starts(tool_name, "merge_") || h_starts(tool_name, "split_") || h_starts(tool_name, "bulk_");
			expect(entry, "annotations.destructiveHint", j_boolean(destructive));
			expect(entry, "annotations.readOnlyHint", j_boolean(h_has(scope, ":read")));
			expect(entry, "annotations.openWorldHint", j_boolean(0));
			expect(entry, "inputSchema.additionalProperties", j_boolean(0));
			let required = j_get(gates, tool_name);
			let scheme = pair("type", j_text("oauth2"), "scopes", required);
			let schemes = one(scheme);
			let extra = j_first(required);
			let elevated = j_array();
			while extra {
				if h_starts(j_value(extra), "time:") { add(elevated, 0, j_text(m_cat(j_value(extra), "_all"))); }
				else { add(elevated, 0, extra); }
				extra = j_next(extra);
			}
			if !same(elevated, required) { add(schemes, 0, replace(scheme, "scopes", elevated)); }
			expect(entry, "_meta.securitySchemes", schemes);
			forbidden(unrelated, tool_name, j_object(), scope);
			count = count + 1;
			name = j_next(name);
		}
		group = j_next(group);
	}
	check(count == 39, "Time, project or client operations missing");
	let meta = http("GET", "/.well-known/oauth-protected-resource/mcp", 0, anonymous(), 200);
	let permission = j_first(j_split(h_cat3(time_personal(), " ", time_admin_scopes()), 32));
	while permission {
		includes_row(j_get(meta, "scopes_supported"), permission);
		permission = j_next(permission);
	}
	return 1;
}

fn time_presets() {
	let day = 86400000;
	let names = j_split("today this_week last_14_days last_30_days this_month this_year", 32);
	let range = j_first(names);
	while range {
		let period = j_get(mcp("get_time_report", obj("range", range)), "period");
		let anchor = dt_instant(text_at(period, "to"));
		let today = anchor / day * day;
		let start = today;
		if m_eq(j_value(range), "this_week") { start = today - ((today / day + 3) % 7) * day; }
		if m_eq(j_value(range), "last_14_days") { start = today - 13 * day; }
		if m_eq(j_value(range), "last_30_days") { start = today - 29 * day; }
		if m_eq(j_value(range), "this_month") { start = dt_instant(dt_date_part(anchor, "%Y-%m-01T00:00:00Z", 0)); }
		if m_eq(j_value(range), "this_year") { start = dt_instant(dt_date_part(anchor, "%Y-01-01T00:00:00Z", 0)); }
		check(dt_instant(text_at(period, "from")) == start, j_value(range));
		range = j_next(range);
	}
	let pairs = json("{\"yesterday\":\"today\",\"last_week\":\"this_week\",\"last_month\":\"this_month\",\"last_year\":\"this_year\"}");
	let current = j_first(pairs);
	while current {
		let input = pair("current", obj("range", current), "previous", obj("range", j_text(j_key(current))));
		let result = mcp("compare_time_periods", input);
		let previous = j_get(result, "previous");
		expect(previous, "period.to", at(result, "current.period.from"));
		let length = dt_instant(text_at(previous, "period.to")) - dt_instant(text_at(previous, "period.from"));
		check(int_at(previous, "full_days") * day == length, "Incorrect full days");
		current = j_next(current);
	}
	let now = dt_instant(text_at(mcp("get_running_timer", 0), "as_of"));
	mcp("start_timer", obj("started_at", j_text(dt_iso(now + day))));
	let window = pair("from", j_text(dt_iso(now - day)), "to", j_text(dt_iso(now + 2 * day)));
	expect(mcp("find_time_gaps", window), "gaps", one(replace(window, "duration_seconds", j_number(259200))));
	expect(mcp("get_time_report", window), "total_seconds", j_number(0));
	return 1;
}

fn history_cursors() {
	let project = mcp_project("Pupler");
	let ids = j_array();
	let selected = j_array();
	let i = 0;
	while i < 57 {
		let ms = -1;
		if i == 0 { ms = 0; }
		if i == 1 { ms = 1; }
		if i == 2 { ms = -86400001; }
		let description = "keep";
		if i % 3 == 0 { description = "other"; }
		let data = pair("started_at", j_text(dt_iso(ms)), "ended_at", j_text(dt_iso(ms + 1000)));
		let entry = manual_entry(project, add(data, "description", j_text(description)), mcp_token);
		let id = j_get(entry, "id");
		if i % 13 == 7 { mcp("delete_time_entry", obj("entry_id", id)); }
		else {
			add(ids, 0, id);
			if i % 3 { add(selected, 0, id); }
		}
		i = i + 1;
	}
	let history = get("/api/time-entries?view=history");
	count_is(j_get(history, "entries"), 50);
	let cursor = enc_url_component(text_at(history, "next_cursor"));
	let tail = get(m_cat("/api/time-entries?view=history&cursor=", cursor));
	expect(tail, "next_cursor", j_nothing());
	// Instants 1 and 0, then tied -1 entries in descending id order, then -86400001.
	let ordered = two(item(ids, 1), item(ids, 0));
	extend_array(ordered, reversed(subarray(ids, 3, j_count(ids))));
	add(ordered, 0, item(ids, 2));
	let combined = project_values(j_get(history, "entries"), "id");
	extend_array(combined, project_values(j_get(tail, "entries"), "id"));
	equal(combined, ordered);
	let expected = reversed(selected);
	let offsets = json("[0,7,14,21,28,35,1000000]");
	add(offsets, 0, j_number(j_count(expected)));
	let offset = j_first(offsets);
	while offset {
		let page = get(h_cat3("/api/time-entries?q=keep&sort=id&order=desc&offset=", as_text(offset), "&limit=7"));
		equal(project_values(page, "id"), subarray(expected, as_int(offset), as_int(offset) + 7));
		offset = j_next(offset);
	}
	let limit = j_first(add(json("[1,7,100]"), 0, j_number(j_count(expected))));
	while limit {
		let input = pair("limit", limit, "query", j_text("keep"));
		let seen = j_array();
		let more = 1;
		while more {
			let result = mcp("list_time_entries", input);
			let entries = j_get(result, "entries");
			check(j_count(entries) <= as_int(limit), "Oversized MCP page");
			extend_array(seen, project_values(entries, "id"));
			let next = j_get(result, "next_before_id");
			if j_count(seen) < j_count(expected) {
				check(j_count(entries) > 0, "Cursor did not advance");
				equal(next, last(seen));
				input = replace(input, "before_id", next);
			} else {
				equal(next, j_nothing());
				more = 0;
			}
			check(j_count(seen) <= j_count(expected), "Duplicate entries in MCP page");
		}
		equal(seen, expected);
		limit = j_next(limit);
	}
	return 1;
}

fn run_mcp_time() {
	if begin_case("mcp-time / MCP discovers all 39 tools, read and destructive hints, required scopes and administrator alternatives") {
		time_server(0);
		time_catalog();
		finish_case();
	}
	if begin_case("mcp-time / timers start, stop, switch and restart without silent replacement or partial writes") {
		time_server(0);
		let project_id = mcp_project("Pupler");
		expect(mcp("get_running_timer", j_object()), "running", j_nothing());
		let running = mcp("start_timer", json("{\"started_at\":\"2026-03-16T10:00:00+02:00\",\"description\":\"  Planning  \"}"));
		has(
			running,
			add(
				json("{\"running\":true,\"description\":\"Planning\",\"project_id\":null,\"user_id\":1}"),
				"started_at", j_text(time_start())
			)
		);
		expect(mcp("get_running_timer", j_object()), "running.id", j_get(running, "id"));
		rejected("start_timer", obj("project_id", project_id));
		rejected("stop_timer", pair("entry_id", j_get(running, "id"), "ended_at", j_text(time_end())));
		rejected(
			"stop_timer",
			add(pair("entry_id", j_number(int_at(running, "id") + 1), "ended_at", j_text(time_end())), "project_id", project_id)
		);
		rejected("stop_timer", add(pair("entry_id", j_get(running, "id"), "ended_at", j_text(time_start())), "project_id", project_id));
		rejected(
			"switch_timer",
			add(pair("project_id", j_number(9999), "previous_project_id", project_id), "started_at", j_text(time_end()))
		);
		matches(
			rest_get("time-entries?running=true", cookie), "0",
			add(json("{\"project_id\":null,\"ended_at\":null}"), "id", j_get(running, "id"))
		);
		let switched_fields = pair("description", j_text("Coding"), "entry_id", j_get(running, "id"));
		add(switched_fields, "previous_project_id", project_id);
		add(switched_fields, "project_id", project_id);
		let switched = mcp("switch_timer", add(switched_fields, "started_at", j_text(time_end())));
		matches(
			switched, "stopped",
			add(
				add(pair("duration_seconds", j_number(3600), "id", j_get(running, "id")), "ended_at", j_text(time_end())),
				"project_id", project_id
			)
		);
		matches(switched, "running", add(pair("running", j_boolean(1), "project_id", project_id), "started_at", j_text(time_end())));
		rejected("stop_timer", pair("entry_id", j_get(running, "id"), "ended_at", j_text(time_after())));
		let stopped = mcp("stop_timer", pair("entry_id", at(switched, "running.id"), "ended_at", j_text(time_after())));
		has(stopped, add(json("{\"running\":false,\"duration_seconds\":3600}"), "project_id", project_id));
		let restarted = mcp("restart_timer", pair("entry_id", j_get(stopped, "id"), "started_at", j_text(time_after())));
		different(j_get(restarted, "id"), j_get(stopped, "id"));
		has(restarted, add(json("{\"description\":\"Coding\",\"running\":true}"), "project_id", project_id));
		equal(
			project_values(j_get(mcp("list_time_entries", obj("running", j_boolean(1))), "entries"), "id"),
			one(j_get(restarted, "id"))
		);
		expect(rest_get(path_id("time-entries", stopped), cookie), "ended_at", j_text(time_after()));
		mcp("delete_time_entry", obj("entry_id", j_get(restarted, "id")));
		count_is(rest_get("time-entries?running=true", cookie), 0);
		rejected("stop_timer", j_object());
		rejected("switch_timer", obj("project_id", project_id));
		finish_case();
	}
	if begin_case("mcp-time / client and project lifecycle, filters, usage, safe deletion, and both catalog merges agree with REST") {
		time_server(0);
		let first = mcp("create_client", json("{\"name\":\"  Bakery \",\"color\":\"#cc6677\"}"));
		let second = mcp("create_client", obj("name", j_text("Bakery North")));
		let client_id = j_get(first, "id");
		has(first, json("{\"name\":\"Bakery\",\"color\":\"#cc6677\",\"archived_at\":null}"));
		let page = mcp("list_clients", json("{\"query\":\"Bakery\",\"limit\":1}"));
		equal(project_values(j_get(page, "clients"), "id"), one(j_get(second, "id")));
		expect(mcp("list_clients", obj("before_id", j_get(page, "next_before_id"))), "clients.0.id", client_id);
		expect(
			mcp("update_client", pair("client_id", client_id, "changes", json("{\"name\":\"North\",\"color\":\"#115599\"}"))),
			"name", j_text("North")
		);
		mcp("archive_client", obj("client_id", client_id));
		count_is(j_get(mcp("list_clients", j_object()), "clients"), 1);
		expect(mcp("list_clients", obj("status", j_text("archived"))), "clients.0.id", client_id);
		expect(mcp("restore_client", obj("client_id", client_id)), "archived_at", j_nothing());
		let source = mcp("create_project", pair("name", j_text("Web"), "client_id", client_id));
		let target = mcp("create_project", pair("name", j_text("Web App"), "client_id", client_id));
		let detached = mcp_project("Personal");
		let project_id = j_get(source, "id");
		matches(source, "client", pair("id", client_id, "name", j_text("North")));
		let web = mcp("list_projects", add(json("{\"query\":\"Web\",\"limit\":1}"), "client_id", client_id));
		expect(web, "projects.0.id", j_get(target, "id"));
		expect(
			mcp("list_projects", pair("client_id", client_id, "before_id", j_get(web, "next_before_id"))),
			"projects.0.id", project_id
		);
		expect(mcp("list_projects", obj("client_id", j_nothing())), "projects.0.id", detached);
		let projects = mcp("get_client", pair("client_id", client_id, "limit", j_number(1)));
		expect(projects, "projects.0.id", j_get(target, "id"));
		expect(
			mcp("get_client", pair("client_id", client_id, "before_id", j_get(projects, "next_before_id"))),
			"projects.0.id", project_id
		);
		rejected("delete_client", obj("client_id", client_id));
		let changed = mcp(
			"update_project",
			pair("project_id", project_id, "changes", json("{\"name\":\"Mobile\",\"client_id\":null,\"color\":\"#abcdef\"}"))
		);
		has(changed, json("{\"client_id\":null,\"client\":null,\"color\":\"#abcdef\",\"name\":\"Mobile\"}"));
		mcp("update_project", pair("project_id", project_id, "changes", obj("client_id", client_id)));
		mcp("archive_project", obj("project_id", project_id));
		rejected("start_timer", obj("project_id", project_id));
		expect(mcp("list_projects", obj("status", j_text("archived"))), "projects.0.id", project_id);
		expect(mcp("restore_project", obj("project_id", project_id)), "archived_at", j_nothing());
		mcp("delete_project", obj("project_id", detached));
		api("GET", m_cat("/api/projects/", as_text(detached)), 0, 404);
		let entry = manual_entry(project_id, 0, mcp_token);
		matches(mcp("get_project", obj("project_id", project_id)), "usage", json("{\"entry_count\":1,\"total_seconds\":3600}"));
		rejected("delete_project", obj("project_id", project_id));
		let keys = pair("source_id", j_get(first, "id"), "target_id", j_get(second, "id"));
		let moved = mcp("merge_clients", keys);
		has(moved, json("{\"moved_project_count\":2,\"source_archived\":true,\"source_deleted\":false}"));
		kind_is(j_get(rest_get(m_cat("clients/", as_text(client_id)), cookie), "archived_at"), 2);
		expect(rest_get(m_cat("projects/", as_text(project_id)), cookie), "client_id", j_get(second, "id"));
		mcp("delete_client", obj("client_id", client_id));
		let ids = pair("source_id", j_get(source, "id"), "target_id", j_get(target, "id"));
		let preview = mcp("preview_project_merge", ids);
		has(preview, json("{\"time_entry_count\":1,\"running_count\":0,\"includes_all_users\":false}"));
		expect(rest_get(path_id("time-entries", entry), cookie), "project_id", j_get(source, "id"));
		mcp("star_time_quick_action", pair("project_id", project_id, "description", j_text("Keep me")));
		rejected("merge_projects", replace(ids, "delete_source", j_boolean(1)));
		expect(rest_get(path_id("time-entries", entry), cookie), "project_id", j_get(source, "id"));
		expect(rest_get(m_cat("projects/", as_text(project_id)), cookie), "archived_at", j_nothing());
		mcp("unstar_time_quick_action", pair("project_id", project_id, "description", j_text("Keep me")));
		has(mcp("merge_projects", ids), json("{\"moved_time_entry_count\":1,\"source_archived\":true}"));
		expect(rest_get(path_id("time-entries", entry), cookie), "project_id", j_get(target, "id"));
		kind_is(j_get(rest_get(m_cat("projects/", as_text(project_id)), cookie), "archived_at"), 2);
		expect(mcp("get_project", obj("project_id", j_get(target, "id"))), "usage.entry_count", j_number(1));
		finish_case();
	}
	if begin_case("mcp-time / manual entries, UTC offsets, description and client filters, pagination, optimistic editing and durations") {
		time_server(0);
		let client = mcp("create_client", obj("name", j_text("Agency")));
		let project_id = j_get(mcp("create_project", pair("name", j_text("Logo"), "client_id", j_get(client, "id"))), "id");
		let other = mcp_project("Other");
		let first = mcp(
			"create_time_entry",
			add(
				json("{\"started_at\":\"2026-03-16T10:00:00+02:00\",\"duration_seconds\":75,\"description\":\"  Sketch  \"}"),
				"project_id", project_id
			)
		);
		let expected = json("{\"description\":\"Sketch\",\"duration_seconds\":75,\"ended_at\":\"2026-03-16T08:01:15.000Z\"}");
		add(expected, "project_id", project_id);
		add(expected, "started_at", j_text(time_start()));
		has(first, expected);
		expect(mcp("get_time_entry", obj("entry_id", j_get(first, "id"))), "project.client.name", j_text("Agency"));
		let second = manual_entry(
			project_id,
			add(pair("description", j_text("Sketch more"), "started_at", j_text(time_end())), "ended_at", j_text(time_after())),
			mcp_token
		);
		manual_entry(other, 0, mcp_token);
		let found = mcp(
			"list_time_entries",
			add(json("{\"query\":\"SKETCH\",\"running\":false,\"limit\":1}"), "client_id", j_get(client, "id"))
		);
		expect(found, "entries.0.id", j_get(second, "id"));
		let next = mcp(
			"list_time_entries",
			add(pair("limit", j_number(1), "project_id", project_id), "before_id", j_get(found, "next_before_id"))
		);
		expect(next, "entries.0.id", j_get(first, "id"));
		expect(next, "next_before_id", j_nothing());
		let window = mcp(
			"list_time_entries",
			add(pair("from", j_text("2026-03-16T10:01:00+02:00"), "project_id", project_id), "to", j_text(time_end()))
		);
		equal(project_values(j_get(window, "entries"), "id"), one(j_get(first, "id")));
		count_is(j_get(mcp("list_time_entries", obj("client_id", j_nothing())), "entries"), 1);
		let edited = mcp(
			"update_time_entry",
			add(
				pair("entry_id", j_get(first, "id"), "expected_updated_at", j_get(first, "updated_at")),
				"changes",
				add(json("{\"started_at\":\"2026-03-16T06:00:00Z\",\"description\":null,\"duration_seconds\":1800}"), "project_id", other)
			)
		);
		has(
			edited,
			add(json("{\"duration_seconds\":1800,\"description\":null,\"ended_at\":\"2026-03-16T06:30:00.000Z\"}"), "project_id", other)
		);
		rejected(
			"update_time_entry",
			add(
				pair("changes", obj("description", j_text("stale")), "entry_id", j_get(first, "id")),
				"expected_updated_at", j_get(first, "updated_at")
			)
		);
		rejected("delete_time_entry", pair("entry_id", j_get(first, "id"), "expected_updated_at", j_get(first, "updated_at")));
		expect(rest_get(path_id("time-entries", first), cookie), "description", j_nothing());
		mcp("delete_time_entry", pair("entry_id", j_get(first, "id"), "expected_updated_at", j_get(edited, "updated_at")));
		rejected("get_time_entry", obj("entry_id", j_get(first, "id")));
		finish_case();
	}
	if begin_case("mcp-time / quick actions and suggestions use the same ranking and storage as the Timer page") {
		time_server(0);
		let project_id = mcp_project("Pupler");
		manual_entry(project_id, obj("description", j_text("Daily check")), mcp_token);
		manual_entry(
			project_id,
			add(pair("description", j_text("Daily report"), "started_at", j_text(time_end())), "ended_at", j_text(time_after())),
			mcp_token
		);
		let pin = pair("project_id", project_id, "description", j_text("  Favourite  "));
		mcp("star_time_quick_action", pin);
		mcp("star_time_quick_action", pin);
		mcp("star_time_quick_action", json("{\"project_id\":null,\"description\":\"Unassigned\"}"));
		let quick_actions = j_get(mcp("list_time_quick_actions", j_object()), "quick_actions");
		count_is(quick_actions, 4);
		equal(quick_actions, j_get(rest_get("time-entries?view=timer&user_id=1", cookie), "quick_actions"));
		matches(quick_actions, "1", add(json("{\"description\":\"Favourite\",\"starred\":true}"), "project_id", project_id));
		let page = mcp("list_time_quick_actions", obj("limit", j_number(1)));
		expect(
			mcp("list_time_quick_actions", pair("limit", j_number(1), "offset", j_get(page, "next_offset"))),
			"quick_actions", one(item(quick_actions, 1))
		);
		let results = mcp("suggest_time_descriptions", pair("project_id", project_id, "query", j_text("DAILY")));
		expect(
			results, "descriptions",
			rest_get(h_cat3("time-entries?view=descriptions&user_id=1&project_id=", as_text(project_id), "&q=daily"), cookie)
		);
		expect(results, "descriptions.0.text", j_text("Daily report"));
		mcp("unstar_time_quick_action", pin);
		count_is(j_get(mcp("list_time_quick_actions", j_object()), "quick_actions"), 3);
		let guest = account_with_profile("other", "example-password", 0, "legacy");
		let guest_token = access(authorize("time:read", session_of(guest)));
		count_is(j_get(mcp_with("list_time_quick_actions", j_object(), guest_token), "quick_actions"), 0);
		count_is(j_get(mcp_with("suggest_time_descriptions", obj("project_id", project_id), guest_token), "descriptions"), 0);
		finish_case();
	}
	if begin_case("mcp-time / split, merge and both bulk edit forms preserve intervals and roll back invalid batches") {
		time_server(0);
		let source = mcp_project("Pupler");
		let target = mcp_project("Refactor");
		let input = manual_entry(source, obj("description", j_text("Testing")), mcp_token);
		let entry_id = j_get(input, "id");
		let split_at = j_first(three(j_text(time_start()), j_text(time_end()), j_text(time_after())));
		while split_at {
			rejected("split_time_entry", pair("entry_id", entry_id, "split_at", split_at));
			split_at = j_next(split_at);
		}
		let midpoint = "2026-03-16T08:30:00.000Z";
		let split_rows = j_get(mcp("split_time_entry", pair("entry_id", entry_id, "split_at", j_text(midpoint))), "entries");
		let left = item(split_rows, 0);
		let right = item(split_rows, 1);
		has(left, add(pair("duration_seconds", j_number(1800), "id", entry_id), "ended_at", j_text(midpoint)));
		let expected = json("{\"description\":\"Testing\",\"duration_seconds\":1800}");
		add(expected, "started_at", j_text(midpoint));
		add(expected, "ended_at", j_text(time_end()));
		has(right, add(expected, "project_id", source));
		let entry_ids = two(j_get(left, "id"), j_get(right, "id"));
		rejected(
			"bulk_update_time_entries",
			obj(
				"updates",
				two(
					pair("entry_id", entry_id, "changes", obj("project_id", target)),
					pair("entry_id", j_get(right, "id"), "changes", obj("project_id", j_number(99999)))
				)
			)
		);
		expect(rest_get(m_cat("time-entries/", as_text(entry_id)), cookie), "project_id", source);
		rejected(
			"bulk_update_time_entries",
			pair("entry_ids", two(entry_id, j_number(99999)), "changes", obj("description", j_text("Partial")))
		);
		rejected(
			"bulk_update_time_entries",
			pair("entry_ids", two(entry_id, entry_id), "changes", obj("description", j_text("Duplicate")))
		);
		rejected(
			"bulk_update_time_entries",
			obj(
				"updates",
				two(
					pair("entry_id", entry_id, "changes", obj("description", j_text("Partial"))),
					add(
						pair("changes", obj("description", j_text("Stale")), "entry_id", j_get(right, "id")),
						"expected_updated_at", j_text(time_start())
					)
				)
			)
		);
		expect(rest_get(m_cat("time-entries/", as_text(entry_id)), cookie), "description", j_text("Testing"));
		let moved = mcp("bulk_update_time_entries", pair("entry_ids", entry_ids, "changes", obj("project_id", target)));
		expect(moved, "updated_count", j_number(2));
		equal(project_values(j_get(moved, "entries"), "project_id"), two(target, target));
		let updates = two(
			pair("entry_id", entry_id, "changes", obj("description", j_text("Part 1"))),
			pair("entry_id", j_get(right, "id"), "changes", obj("description", j_text("Part 2")))
		);
		mcp("bulk_update_time_entries", obj("updates", updates));
		rejected("merge_time_entries", obj("entry_ids", entry_ids));
		rejected("merge_time_entries", obj("entry_ids", two(entry_id, entry_id)));
		let combined = mcp("merge_time_entries", pair("entry_ids", reversed(entry_ids), "description", j_text("Both parts")));
		has(
			combined,
			add(
				add(add(json("{\"duration_seconds\":3600,\"description\":\"Both parts\"}"), "id", entry_id), "project_id", target),
				"removed_entry_ids", one(j_get(right, "id"))
			)
		);
		api("GET", path_id("/api/time-entries", right), 0, 404);
		let other = manual_entry(source, 0, mcp_token);
		let later = manual_entry(target, pair("started_at", j_text(time_after()), "ended_at", j_text("2026-03-16T11:00:00Z")), mcp_token);
		let running = mcp("start_timer", pair("project_id", target, "started_at", j_text(time_end())));
		let row = j_first(three(other, later, running));
		while row {
			rejected("merge_time_entries", pair("entry_ids", two(entry_id, j_get(row, "id")), "description", j_text("No")));
			row = j_next(row);
		}
		rejected("split_time_entry", pair("entry_id", j_get(running, "id"), "split_at", j_text(time_after())));
		let overlap = manual_entry(target, pair("started_at", j_text(midpoint), "ended_at", j_text(time_after())), mcp_token);
		expect(
			mcp("merge_time_entries", pair("entry_ids", two(entry_id, j_get(overlap, "id")), "description", j_text("Combined"))),
			"duration_seconds", j_number(7200)
		);
		finish_case();
	}
	if begin_case("mcp-time / splitting a finished entry preserves milliseconds in both pieces, summaries and clipped reports") {
		time_server(0);
		let project_id = mcp_project("Pupler");
		let split_at = "2026-03-16T08:00:04.096Z";
		let ended_at = "2026-03-16T08:00:08.064Z";
		let entry = manual_entry(project_id, obj("ended_at", j_text(ended_at)), mcp_token);
		let window = pair("from", j_text(time_start()), "to", j_text(time_end()));
		let before = mcp("get_time_report", window);
		let split_rows = j_get(mcp("split_time_entry", pair("entry_id", j_get(entry, "id"), "split_at", j_text(split_at))), "entries");
		let left = item(split_rows, 0);
		let right = item(split_rows, 1);
		let report = mcp("get_time_report", window);
		expect(report, "total_seconds", j_get(before, "total_seconds"));
		expect(left, "duration_seconds", json("4.096"));
		expect(right, "duration_seconds", json("3.968"));
		let left_ms = j_scaled_number(j_get(left, "duration_seconds"), 3);
		let right_ms = j_scaled_number(j_get(right, "duration_seconds"), 3);
		check(left_ms + right_ms == j_scaled_number(j_get(entry, "duration_seconds"), 3), "Split lost milliseconds");
		expect(report, "total_seconds", json("8.064"));
		expect(report, "project_totals.0.total_seconds", json("8.064"));
		expect(report, "client_totals.0.total_seconds", json("8.064"));
		expect(mcp("get_project", obj("project_id", project_id)), "usage.total_seconds", json("8.064"));
		expect(rest_get(m_cat("time-report?", encode_form(window)), cookie), "total_seconds", json("8.064"));
		let clip = json("{\"from\":\"2026-03-16T08:00:04.095Z\",\"to\":\"2026-03-16T08:00:04.097Z\"}");
		expect(mcp("get_time_report", clip), "total_seconds", json("0.002"));
		expect(mcp("compare_time_periods", pair("current", window, "previous", clip)), "difference_seconds", json("8.062"));
		let merged = mcp("merge_time_entries", obj("entry_ids", two(j_get(left, "id"), j_get(right, "id"))));
		expect(merged, "duration_seconds", j_get(entry, "duration_seconds"));
		finish_case();
	}
	if begin_case("mcp-time / reports clip cross-midnight work, compare periods, paginate days and match REST totals across both Helsinki clock changes") {
		time_server(0);
		let timezone = "Europe/Helsinki";
		let client = mcp("create_client", obj("name", j_text("Northern")));
		let project_id = j_get(mcp("create_project", pair("name", j_text("Shifts"), "client_id", j_get(client, "id"))), "id");
		let other = mcp_project("Personal");
		let cases = json(h_cat3(
			"[{\"date\":\"2026-03-29\",\"next\":\"2026-03-30\",\"from\":\"2026-03-28T22:00:00.000Z\",",
			"\"to\":\"2026-03-29T21:00:00.000Z\",\"hours\":23},{\"date\":\"2026-10-25\",\"next\":\"2026-10-26\",",
			"\"from\":\"2026-10-24T21:00:00.000Z\",\"to\":\"2026-10-25T22:00:00.000Z\",\"hours\":25}]"
		));
		let day = j_first(cases);
		while day {
			let early = j_text(dt_iso(dt_instant(text_at(day, "from")) - 1800000));
			let late = j_text(dt_iso(dt_instant(text_at(day, "to")) + 3600000));
			let shift = manual_entry(project_id, pair("started_at", early, "ended_at", late), mcp_token);
			let query = add(pair("from", j_get(day, "date"), "to", j_get(day, "next")), "timezone", j_text(timezone));
			let matching = mcp("list_time_entries", query);
			matches(matching, "entries", one(add(pair("id", j_get(shift, "id"), "started_at", early), "ended_at", late)));
			let summary = mcp("get_time_report", query);
			let expected = j_number(int_at(day, "hours") * 3600);
			matches(summary, "period", add(pair("from", j_get(day, "from"), "to", j_get(day, "to")), "timezone", j_text(timezone)));
			has(
				summary,
				add(add(json("{\"entry_count\":1,\"full_days\":1}"), "total_seconds", expected), "average_seconds_per_day", expected)
			);
			matches(
				summary, "project_totals.0",
				add(add(json("{\"project_name\":\"Shifts\",\"percentage\":100}"), "project_id", project_id), "total_seconds", expected)
			);
			matches(
				summary, "client_totals.0",
				add(
					add(json("{\"client_name\":\"Northern\",\"project_count\":1}"), "client_id", j_get(client, "id")),
					"total_seconds", expected
				)
			);
			let rest_report = rest_get(
				m_cat("time-report?", encode_form(add(pair("user_id", j_text("1"), "from", j_get(day, "from")), "to", j_get(day, "to")))),
				cookie
			);
			expect(summary, "total_seconds", j_get(rest_report, "total_seconds"));
			let daily = mcp(
				"get_daily_time_report",
				add(add(pair("limit", j_number(2), "from", early), "to", late), "timezone", j_text(timezone))
			);
			equal(project_values(j_get(daily, "days"), "total_seconds"), two(j_number(1800), expected));
			matches(daily, "days.1", add(pair("date", j_get(day, "date"), "from", j_get(day, "from")), "to", j_get(day, "to")));
			expect(daily, "next_cursor", j_get(day, "next"));
			let next_fields = pair("limit", j_number(2), "from", early);
			add(next_fields, "to", late);
			add(next_fields, "timezone", j_text(timezone));
			add(next_fields, "cursor", j_get(daily, "next_cursor"));
			let next = mcp("get_daily_time_report", next_fields);
			equal(project_values(j_get(next, "days"), "total_seconds"), json("[3600]"));
			expect(next, "next_cursor", j_nothing());
			let partial = mcp("get_time_report", add(pair("from", early, "to", late), "timezone", j_text(timezone)));
			has(
				partial,
				add(
					pair("full_days", j_number(1), "total_seconds", j_number(as_int(expected) + 5400)),
					"average_seconds_per_day", expected
				)
			);
			day = j_next(day);
		}
		let previous = pair("from", at(cases, "0.date"), "to", at(cases, "0.next"));
		let current = pair("from", at(cases, "1.date"), "to", at(cases, "1.next"));
		let comparison = mcp(
			"compare_time_periods",
			add(add(pair("current", current, "previous", previous), "timezone", j_text(timezone)), "project_id", project_id)
		);
		has(
			comparison,
			json("{\"current\":{\"total_seconds\":90000},\"previous\":{\"total_seconds\":82800},\"difference_seconds\":7200,\"change_percent\":8.7}")
		);
		let empty = mcp(
			"compare_time_periods",
			add(add(pair("current", current, "previous", previous), "timezone", j_text(timezone)), "project_id", other)
		);
		has(empty, json("{\"difference_seconds\":0,\"change_percent\":null}"));
		has(
			mcp("get_daily_time_report", add(pair("range", j_text("all"), "project_id", other), "timezone", j_text(timezone))),
			json("{\"days\":[],\"next_cursor\":null}")
		);
		manual_entry(other, 0, mcp_token);
		expect(mcp("get_time_report", pair("range", j_text("all"), "client_id", j_get(client, "id"))), "total_seconds", j_number(183600));
		expect(mcp("get_time_report", json("{\"range\":\"all\",\"client_id\":null}")), "total_seconds", j_number(3600));
		let days = mcp(
			"get_daily_time_report",
			add(json("{\"from\":\"2026-03-15\",\"to\":\"2026-03-18\"}"), "timezone", j_text(timezone))
		);
		equal(project_values(j_get(days, "days"), "total_seconds"), json("[0,3600,0]"));
		finish_case();
	}
	if begin_case("mcp-time / interval analysis handles nested work, touching edges, paging, thresholds and running time") {
		time_server(0);
		let project_id = mcp_project("Pupler");
		let from = "2026-03-16T07:00:00Z";
		let to = "2026-03-16T12:00:00Z";
		let outer = manual_entry(project_id, obj("ended_at", j_text(time_after())), mcp_token);
		let inner = manual_entry(project_id, obj("started_at", j_text("2026-03-16T08:30:00Z")), mcp_token);
		let inside = manual_entry(
			project_id,
			json("{\"started_at\":\"2026-03-16T08:45:00Z\",\"ended_at\":\"2026-03-16T09:30:00Z\"}"),
			mcp_token
		);
		manual_entry(project_id, pair("started_at", j_text(time_after()), "ended_at", j_text("2026-03-16T10:30:00Z")), mcp_token);
		let result = mcp("find_time_gaps", pair("from", j_text(from), "to", j_text(to)));
		equal(project_values(j_get(result, "gaps"), "duration_seconds"), json("[3600,5400]"));
		count_is(
			j_get(mcp("find_time_gaps", add(pair("min_seconds", j_number(3601), "from", j_text(from)), "to", j_text(to))), "gaps"),
			1
		);
		let pairs = mcp("find_time_overlaps", add(pair("limit", j_number(2), "from", j_text(from)), "to", j_text(to)));
		equal(
			project_values(j_get(pairs, "overlaps"), "entry_ids"),
			two(two(j_get(outer, "id"), j_get(inner, "id")), two(j_get(outer, "id"), j_get(inside, "id")))
		);
		let next = mcp(
			"find_time_overlaps",
			add(add(pair("limit", j_number(2), "from", j_text(from)), "to", j_text(to)), "offset", j_get(pairs, "next_offset"))
		);
		count_is(j_get(next, "overlaps"), 1);
		matches(next, "overlaps.0", pair("entry_ids", two(j_get(inner, "id"), j_get(inside, "id")), "duration_seconds", j_number(900)));
		expect(next, "next_offset", j_nothing());
		count_is(
			j_get(
				mcp("find_time_overlaps", add(pair("min_seconds", j_number(1801), "from", j_text(from)), "to", j_text(to))),
				"overlaps"
			),
			1
		);
		let running = mcp("start_timer", obj("started_at", j_text("2026-03-16T11:00:00Z")));
		let with_timer = mcp("get_time_report", pair("from", j_text(from), "to", j_text(to)));
		let finished = j_number((120 + 30 + 45 + 30) * 60);
		expect(with_timer, "total_seconds", j_number(as_int(finished) + 3600));
		expect(
			with_timer, "total_seconds",
			j_get(
				rest_get(
					m_cat("time-report?", encode_form(add(pair("user_id", j_text("1"), "from", j_text(from)), "to", j_text(to)))),
					cookie
				),
				"total_seconds"
			)
		);
		matches(
			with_timer, "project_totals.0",
			add(pair("percentage", json("78.95"), "project_id", project_id), "total_seconds", finished)
		);
		expect(member_of(j_get(with_timer, "client_totals"), "no_project", j_boolean(1)), "total_seconds", j_number(3600));
		equal(
			project_values(j_get(mcp("find_time_gaps", pair("from", j_text(from), "to", j_text(to))), "gaps"), "duration_seconds"),
			json("[3600,1800]")
		);
		mcp("stop_timer", add(pair("project_id", project_id, "entry_id", j_get(running, "id")), "ended_at", j_text(to)));
		finish_case();
	}
	if begin_case("mcp-time / time stays personal for admins by default and project merges require permission for every affected owner") {
		time_server(0);
		let source = mcp_project("Pupler");
		let target = mcp_project("Destination");
		let guest = account_with_profile("other", "example-password", 0, "legacy");
		let guest_token = access(authorize(time_personal(), session_of(guest)));
		let team = j_get(authorize(m_cat(time_admin_scopes(), " projects:read projects:write"), cookie), "access_token");
		let a = manual_entry(source, obj("description", j_text("Personal")), mcp_token);
		let b = manual_entry(source, obj("description", j_text("Private guest")), guest_token);
		let c = manual_entry(source, json("{\"user_id\":null,\"description\":\"Unassigned\"}"), as_text(team));
		let scope = pair("source_id", source, "target_id", target);
		equal(project_values(j_get(mcp("list_time_entries", j_object()), "entries"), "id"), one(j_get(a, "id")));
		expect(mcp("get_time_report", obj("range", j_text("all"))), "total_seconds", j_number(3600));
		expect(mcp("get_project", obj("project_id", source)), "usage.entry_count", j_number(1));
		equal(project_values(j_get(mcp_with("list_time_entries", j_object(), guest_token), "entries"), "id"), one(j_get(b, "id")));
		let unauthorized = rejected("get_time_entry", obj("entry_id", j_get(b, "id")));
		equal(j_text(unauthorized), j_text(rejected("get_time_entry", obj("entry_id", j_number(9999)))));
		rejected_with("delete_time_entry", obj("entry_id", j_get(a, "id")), guest_token);
		rejected("restart_timer", obj("entry_id", j_get(b, "id")));
		rejected("split_time_entry", pair("entry_id", j_get(b, "id"), "split_at", j_text("2026-03-16T08:30:00Z")));
		rejected("merge_time_entries", pair("entry_ids", two(j_get(a, "id"), j_get(b, "id")), "description", j_text("No")));
		rejected(
			"bulk_update_time_entries",
			pair("entry_ids", two(j_get(a, "id"), j_get(b, "id")), "changes", obj("description", j_text("No")))
		);
		expect(rest_get(path_id("time-entries", a), cookie), "description", j_text("Personal"));
		forbidden(mcp_token, "list_time_entries", obj("all_users", j_boolean(1)), "time:read_all");
		forbidden(guest_token, "get_time_report", obj("user_id", j_nothing()), "time:read_all");
		forbidden(mcp_token, "get_time_entry", pair("user_id", j_get(guest, "id"), "entry_id", j_get(b, "id")), "time:read_all");
		forbidden(mcp_token, "start_timer", obj("user_id", j_get(guest, "id")), "time:write_all");
		forbidden(mcp_token, "delete_time_entry", pair("user_id", j_nothing(), "entry_id", j_get(c, "id")), "time:write_all");
		expect(mcp("preview_project_merge", scope), "time_entry_count", j_number(1));
		contains_value(j_text(rejected("merge_projects", scope)), j_text("time:write_all"), 1);
		expect(rest_get(path_id("time-entries", b), cookie), "project_id", source);
		count_is(j_get(mcp_with("list_time_entries", j_object(), as_text(team)), "entries"), 1);
		count_is(j_get(mcp_with("list_time_entries", obj("all_users", j_boolean(1)), as_text(team)), "entries"), 3);
		expect(
			mcp_with("get_time_entry", pair("user_id", j_get(guest, "id"), "entry_id", j_get(b, "id")), as_text(team)),
			"description", j_text("Private guest")
		);
		expect(
			mcp_with("get_time_report", json("{\"all_users\":true,\"range\":\"all\"}"), as_text(team)),
			"total_seconds", j_number(10800)
		);
		rejected_with("get_time_report", pair("user_id", j_get(guest, "id"), "all_users", j_boolean(1)), as_text(team));
		mcp_with(
			"update_time_entry",
			add(pair("changes", obj("description", j_text("Correction")), "user_id", j_get(guest, "id")), "entry_id", j_get(b, "id")),
			as_text(team)
		);
		expect(rest_get(path_id("time-entries", b), session_of(guest)), "description", j_text("Correction"));
		let running = mcp_with(
			"start_timer",
			add(pair("user_id", j_get(guest, "id"), "project_id", source), "started_at", j_text(time_end())),
			as_text(team)
		);
		expect(mcp("get_running_timer", j_object()), "running", j_nothing());
		expect(mcp_with("get_running_timer", j_object(), guest_token), "running.id", j_get(running, "id"));
		has(
			mcp_with("preview_project_merge", scope, as_text(team)),
			json("{\"includes_all_users\":true,\"running_count\":1,\"time_entry_count\":4}")
		);
		has(
			mcp_with("merge_projects", replace(scope, "delete_source", j_boolean(1)), as_text(team)),
			json("{\"moved_time_entry_count\":4,\"source_deleted\":true}")
		);
		api("GET", m_cat("/api/projects/", as_text(source)), 0, 404);
		expect(mcp_with("get_running_timer", j_object(), guest_token), "running.project_id", target);
		mcp_with(
			"stop_timer",
			add(pair("user_id", j_get(guest, "id"), "entry_id", j_get(running, "id")), "ended_at", j_text(time_after())),
			as_text(team)
		);
		count_is(rest_get("time-entries?running=true", session_of(guest)), 0);
		finish_case();
	}
	if begin_case("mcp-time / write-only replies hide private fields and extra catalog permissions are independent") {
		time_server(0);
		let client = mcp("create_client", obj("name", j_text("Sensitive Client")));
		let project_id = j_get(mcp("create_project", pair("name", j_text("Sensitive Project"), "client_id", j_get(client, "id"))), "id");
		let entry_id = j_get(manual_entry(project_id, obj("description", j_text("Private work")), mcp_token), "id");
		let write = j_get(authorize("projects:write clients:write time:write", cookie), "access_token");
		let project_only = j_get(authorize("projects:read projects:write", cookie), "access_token");
		let client_only = j_get(authorize("clients:read clients:write", cookie), "access_token");
		let time_only = j_get(authorize("time:read", cookie), "access_token");
		forbidden(as_text(write), "get_time_entry", obj("entry_id", entry_id), "time:read");
		forbidden(
			as_text(time_only), "update_time_entry",
			pair("entry_id", entry_id, "changes", obj("description", j_text("No"))), "time:write"
		);
		forbidden(as_text(project_only), "preview_project_merge", j_object(), "time:read");
		forbidden(as_text(project_only), "merge_projects", j_object(), "time:write");
		forbidden(as_text(client_only), "merge_clients", j_object(), "projects:write");
		equal(
			mcp_with("update_client", pair("client_id", j_get(client, "id"), "changes", obj("color", j_text("#123456"))), as_text(write)),
			pair("id", j_get(client, "id"), "success", j_boolean(1))
		);
		equal(
			mcp_with("update_project", pair("project_id", project_id, "changes", obj("color", j_text("#123456"))), as_text(write)),
			pair("id", project_id, "success", j_boolean(1))
		);
		equal(
			mcp_with("update_time_entry", pair("entry_id", entry_id, "changes", obj("duration_seconds", j_number(900))), as_text(write)),
			pair("id", entry_id, "success", j_boolean(1))
		);
		equal(
			mcp_with(
				"bulk_update_time_entries",
				pair("entry_ids", one(entry_id), "changes", obj("duration_seconds", j_number(1200))),
				as_text(write)
			),
			obj("updated_count", j_number(1))
		);
		let restart = mcp_with("restart_timer", pair("entry_id", entry_id, "started_at", j_text(time_end())), as_text(write));
		write_only(restart);
		let switched = mcp_with(
			"switch_timer",
			add(pair("entry_id", j_get(restart, "id"), "project_id", project_id), "started_at", j_text(time_after())),
			as_text(write)
		);
		write_only(switched);
		equal(
			mcp_with("stop_timer", pair("entry_id", j_get(switched, "id"), "ended_at", j_text("2026-03-16T11:00:00Z")), as_text(write)),
			pair("id", j_get(switched, "id"), "success", j_boolean(1))
		);
		let split = mcp_with("split_time_entry", pair("entry_id", entry_id, "split_at", j_text("2026-03-16T08:10:00Z")), as_text(write));
		count_is(j_get(split, "entries"), 2);
		equal(at(split, "entries.0"), pair("id", entry_id, "success", j_boolean(1)));
		write_only(at(split, "entries.1"));
		expect(mcp_with("get_client", obj("client_id", j_get(client, "id")), as_text(client_only)), "projects", 0);
		let found = mcp_with("get_project", obj("project_id", project_id), as_text(project_only));
		expect(found, "client", 0);
		expect(found, "usage", 0);
		expect(mcp_with("get_time_entry", obj("entry_id", entry_id), as_text(time_only)), "project", 0);
		let report = mcp_with("get_time_report", obj("range", j_text("all")), as_text(time_only));
		expect(at(report, "project_totals.0"), "project_name", 0);
		expect(at(report, "client_totals.0"), "client_name", 0);
		finish_case();
	}
	if begin_case("mcp-time / consent, connection edits and demotion enforce team permissions on the same tokens") {
		time_server(0);
		let guest = account_with_profile("other", "example-password", 0, "legacy");
		let pending = pending_auth(m_cat("time:read ", time_admin_scopes()), session_of(guest));
		// Submit the requested admin scopes even though the server filtered
		// the consent screen down to the guest's available permissions.
		expect(pending, "scope", j_text("time:read"));
		let requested = text_at(pending, "params.scope");
		require_status(post_approval(j_get(pending, "approval"), session_of(guest), requested), 400);
		let guest_auth = authorize("time:read", session_of(guest));
		let guest_grant = item(rest_get("auth/connections", session_of(guest)), 0);
		scope_change(guest_grant, time_admin_scopes(), session_of(guest), 400);
		forbidden(access(guest_auth), "get_running_timer", obj("user_id", j_number(1)), "time:read_all");
		let grant = item(rest_get("auth/connections", cookie), 0);
		scope_change(grant, "time:read", cookie, 200);
		forbidden(mcp_token, "start_timer", j_object(), "time:write");
		forbidden(mcp_token, "list_clients", j_object(), "clients:read");
		scope_change(grant, time_admin_scopes(), cookie, 200);
		expect(mcp("get_running_timer", obj("user_id", j_get(guest, "id"))), "running", j_nothing());
		scope_change(grant, time_personal(), cookie, 200);
		forbidden(mcp_token, "get_running_timer", obj("user_id", j_get(guest, "id")), "time:read_all");
		let second = new_account("second", "example-password", 1);
		let elevated = authorize(m_cat(time_admin_scopes(), " time:read"), session_of(second));
		expect(mcp_with("get_running_timer", obj("user_id", j_number(1)), access(elevated)), "running", j_nothing());
		patch(path_id("/api/users", second), pair("is_admin", j_boolean(0), "access_profile", j_text("member")));
		forbidden(access(elevated), "list_time_entries", obj("all_users", j_boolean(1)), "time:read_all");
		forbidden(access(elevated), "start_timer", obj("user_id", j_number(1)), "time:write_all");
		expect(mcp_with("get_account", j_object(), access(elevated)), "scopes", json("[\"time:read\"]"));
		let refresh = form(
			"/oauth/token",
			add(
				pair("grant_type", j_text("refresh_token"), "refresh_token", j_get(elevated, "refresh_token")),
				"client_id", j_get(elevated, "client_id")
			),
			0
		);
		require_status(refresh, 200);
		let refreshed = response_body(refresh);
		expect(refreshed, "scope", j_text("time:read"));
		forbidden(access(refreshed), "get_running_timer", obj("user_id", j_number(1)), "time:read_all");
		finish_case();
	}
	if begin_case("mcp-time / empty, ambiguous and malformed inputs are rejected without changing the catalog or history") {
		time_server(0);
		let a = mcp_project("Pupler");
		let b = mcp_project("Another");
		let entry = manual_entry(a, 0, mcp_token);
		let ids = pair("source_id", a, "target_id", b);
		rejected("create_client", obj("name", j_text(" ")));
		rejected("create_project", json("{\"name\":\"X\",\"client_id\":9999}"));
		rejected("create_project", json("{\"name\":\"X\",\"color\":\"red\"}"));
		rejected("list_projects", obj("limit", j_number(101)));
		rejected("update_project", pair("project_id", a, "changes", j_object()));
		rejected("update_project", pair("project_id", a, "changes", obj("unexpected", j_text("X"))));
		rejected("merge_projects", replace(replace(ids, "archive_source", j_boolean(1)), "delete_source", j_boolean(1)));
		rejected("merge_projects", replace(ids, "target_id", a));
		rejected("merge_clients", json("{\"source_id\":1,\"target_id\":1}"));
		rejected("get_client", obj("client_id", j_number(-1)));
		rejected("create_time_entry", pair("project_id", a, "started_at", j_text(time_start())));
		rejected("create_time_entry", add(pair("project_id", a, "started_at", j_text(time_end())), "ended_at", j_text(time_end())));
		rejected(
			"create_time_entry",
			add(
				add(pair("duration_seconds", j_number(30), "project_id", a), "started_at", j_text(time_start())),
				"ended_at", j_text(time_end())
			)
		);
		rejected("create_time_entry", add(pair("duration_seconds", j_number(0), "project_id", a), "started_at", j_text(time_start())));
		rejected(
			"create_time_entry",
			add(pair("started_at", j_text("2026-03-16T08:00:00"), "project_id", a), "ended_at", j_text(time_end()))
		);
		rejected("update_time_entry", pair("entry_id", j_get(entry, "id"), "changes", j_object()));
		rejected("update_time_entry", pair("entry_id", j_get(entry, "id"), "changes", obj("project_id", j_nothing())));
		rejected("update_time_entry", pair("entry_id", j_get(entry, "id"), "changes", obj("ended_at", j_nothing())));
		rejected("update_time_entry", pair("entry_id", j_get(entry, "id"), "changes", obj("user_id", j_number(1))));
		rejected("bulk_update_time_entries", obj("updates", json("[]")));
		rejected("bulk_update_time_entries", obj("entry_ids", one(j_get(entry, "id"))));
		rejected(
			"bulk_update_time_entries",
			pair(
				"entry_ids", one(j_get(entry, "id")),
				"updates", one(pair("entry_id", j_get(entry, "id"), "changes", obj("description", j_text("X"))))
			)
		);
		rejected("list_time_entries", pair("from", j_text(time_end()), "to", j_text(time_start())));
		rejected("start_timer", obj("started_at", j_text("not a date")));
		rejected("list_time_entries", pair("range", j_text("yesterday"), "from", j_text(time_start())));
		rejected("list_time_entries", pair("range", j_text("all"), "from", j_text(time_start())));
		rejected("compare_time_periods", json("{\"current\":{},\"previous\":{\"range\":\"last_month\"}}"));
		rejected("get_time_report", obj("from", j_text("0000-01-02")));
		rejected("start_timer", obj("started_at", j_text("9999-12-31T23:59:00-03:00")));
		rejected("get_time_report", pair("from", j_text(time_start()), "to", j_text(time_start())));
		rejected("get_time_report", obj("timezone", j_text("Europe/Unknown")));
		rejected("get_time_report", pair("from", j_text(time_start()), "range", j_text("this_month")));
		rejected("get_time_report", pair("range", j_text("all"), "from", j_text(time_start())));
		rejected(
			"get_daily_time_report",
			add(pair("cursor", j_text("2026-03-30"), "from", j_text(time_start())), "to", j_text(time_end()))
		);
		rejected("get_daily_time_report", obj("limit", j_number(32)));
		rejected("find_time_gaps", obj("min_seconds", j_number(0)));
		rejected("find_time_overlaps", obj("all_users", j_boolean(0)));
		count_is(rest_get("clients", cookie), 0);
		count_is(rest_get("projects", cookie), 2);
		has(
			rest_get("time-entries", cookie),
			one(add(
				add(pair("id", j_get(entry, "id"), "project_id", a), "started_at", j_text(time_start())),
				"ended_at", j_text(time_end())
			))
		);
		finish_case();
	}
	if begin_case("mcp-time / concurrent MCP starts, switches and edits cannot duplicate running timers or overwrite a stale version") {
		time_server(0);
		let project_id = mcp_project("Pupler");
		let timer = time_race("start_timer", pair("project_id", project_id, "started_at", j_text(time_start())));
		count_is(rest_get("time-entries?running=true", cookie), 1);
		let change = pair("entry_id", j_get(timer, "id"), "project_id", project_id);
		let running = j_get(time_race("switch_timer", add(change, "started_at", j_text(time_end()))), "running");
		equal(project_values(rest_get("time-entries?running=true", cookie), "id"), one(j_get(running, "id")));
		let edit = pair("entry_id", j_get(running, "id"), "expected_updated_at", j_get(running, "updated_at"));
		time_race("update_time_entry", add(edit, "changes", obj("description", j_text("Updated"))));
		time_race("stop_timer", pair("entry_id", j_get(running, "id"), "ended_at", j_text(time_after())));
		count_is(rest_get("time-entries?running=true", cookie), 0);
		count_is(rest_get("time-entries", cookie), 2);
		finish_case();
	}
	if begin_case("mcp-time / Clockify project, entry and schedule dependencies are preserved through rejected changes") {
		time_server("clockify-links");
		let client = obj("id", j_number(1));
		let target = mcp("create_client", obj("name", j_text("Other")));
		let linked = j_number(1);
		let project_id = j_number(2);
		let entry = obj("id", j_number(1));
		let second = manual_entry(project_id, pair("started_at", j_text(time_end()), "ended_at", j_text(time_after())), mcp_token);
		rejected("delete_project", obj("project_id", linked));
		rejected(
			"merge_clients",
			add(pair("delete_source", j_boolean(1), "source_id", j_get(client, "id")), "target_id", j_get(target, "id"))
		);
		expect(rest_get(m_cat("projects/", as_text(project_id)), cookie), "client_id", j_get(client, "id"));
		rejected("split_time_entry", pair("entry_id", j_get(entry, "id"), "split_at", j_text("2026-03-16T08:30:00Z")));
		rejected("merge_time_entries", obj("entry_ids", two(j_get(entry, "id"), j_get(second, "id"))));
		count_is(rest_get("time-entries", cookie), 2);
		finish_case();
	}
	if begin_case("mcp-time / 100-entry batches preserve request order and roll back every change when the last edit is stale") {
		time_server("batch");
		let source = j_number(1);
		let target = mcp_project("Target");
		let first = mcp("list_time_entries", pair("limit", j_number(100), "project_id", source));
		let ids = project_values(j_get(first, "entries"), "id");
		count_is(ids, 100);
		let last = mcp(
			"list_time_entries",
			add(pair("limit", j_number(100), "project_id", source), "before_id", j_get(first, "next_before_id"))
		);
		count_is(j_get(last, "entries"), 1);
		let remaining = at(last, "entries.0.id");
		let too_many = add(subarray(ids, 0, 100), 0, remaining);
		rejected("bulk_update_time_entries", pair("entry_ids", too_many, "changes", obj("project_id", target)));
		let updates = j_array();
		let i = 0;
		while i < 100 {
			let expected = time_start();
			if i == 99 { expected = time_end(); }
			let entry = pair("entry_id", item(ids, i), "expected_updated_at", j_text(expected));
			let changes = pair("description", j_text(m_cat("New ", m_int(i))), "project_id", target);
			add(updates, 0, add(entry, "changes", changes));
			i = i + 1;
		}
		contains_value(j_text(rejected("bulk_update_time_entries", obj("updates", updates))), j_text("has changed"), 1);
		count_is(j_get(mcp("list_time_entries", obj("project_id", target)), "entries"), 0);
		count_is(j_get(mcp("list_time_entries", obj("query", j_text("New"))), "entries"), 0);
		j_put(item(updates, 99), "expected_updated_at", j_text(time_start()));
		let batch = mcp("bulk_update_time_entries", obj("updates", updates));
		expect(batch, "updated_count", j_number(100));
		equal(project_values(j_get(batch, "entries"), "id"), ids);
		matches(batch, "entries.99", pair("description", j_text("New 99"), "project_id", target));
		expect(rest_get(m_cat("time-entries/", as_text(remaining)), cookie), "project_id", source);
		let merged = mcp("merge_time_entries", pair("entry_ids", ids, "description", j_text("Combined")));
		count_is(j_get(merged, "removed_entry_ids"), 99);
		has(merged, pair("duration_seconds", j_number(3600), "project_id", target));
		count_is(rest_get("time-entries", cookie), 2);
		finish_case();
	}
	if begin_case("mcp-time / imported offsets are compared chronologically and guarded edits advance a newer stored version") {
		time_server("offset");
		let future_version = j_text("2099-12-31T23:59:59.000Z");
		let project_id = j_number(1);
		let early = obj("id", j_number(1));
		let later = manual_entry(project_id, pair("started_at", j_text(time_end()), "ended_at", j_text(time_after())), mcp_token);
		expect(
			mcp("get_project", obj("project_id", project_id)), "usage",
			add(json("{\"entry_count\":2,\"total_seconds\":7200}"), "latest_started_at", j_text(time_end()))
		);
		expect(mcp("get_time_report", pair("from", j_text(time_start()), "to", j_text(time_after()))), "total_seconds", j_number(7200));
		matches(mcp("list_time_entries", obj("to", j_text(time_end()))), "entries", one(obj("id", j_get(early, "id"))));
		matches(mcp("list_time_entries", obj("from", j_text(time_end()))), "entries", one(obj("id", j_get(later, "id"))));
		count_is(j_get(mcp("find_time_gaps", pair("from", j_text(time_start()), "to", j_text(time_after()))), "gaps"), 0);
		count_is(j_get(mcp("find_time_overlaps", pair("from", j_text(time_start()), "to", j_text(time_after()))), "overlaps"), 0);
		let edit = add(
			pair("changes", obj("description", j_text("Corrected")), "entry_id", j_get(early, "id")),
			"expected_updated_at", future_version
		);
		let changed = mcp("update_time_entry", edit);
		later(j_get(changed, "updated_at"), future_version);
		contains_value(j_text(rejected("update_time_entry", edit)), j_text("has changed"), 1);
		finish_case();
	}
	if begin_case("mcp-time / team read and write permissions remain independent from each other and personal access") {
		time_server(0);
		let guest = account_with_profile("other", "example-password", 0, "legacy");
		let project_id = mcp_project("Pupler");
		let guest_token = access(authorize("time:read time:write", session_of(guest)));
		let entry_id = j_get(manual_entry(project_id, obj("description", j_text("Guest details")), guest_token), "id");
		let user_id = j_get(guest, "id");
		let reader = j_get(authorize("time:read_all", cookie), "access_token");
		let writer = j_get(authorize("time:write_all time:read", cookie), "access_token");
		let edit = add(pair("user_id", user_id, "entry_id", entry_id), "changes", obj("ended_at", j_text(time_after())));
		forbidden(as_text(reader), "update_time_entry", edit, "time:write_all");
		forbidden(as_text(writer), "get_time_entry", pair("user_id", user_id, "entry_id", entry_id), "time:read_all");
		equal(mcp_with("update_time_entry", edit, as_text(writer)), pair("id", entry_id, "success", j_boolean(1)));
		has(
			mcp_with("get_time_entry", pair("user_id", user_id, "entry_id", entry_id), as_text(reader)),
			json("{\"description\":\"Guest details\",\"duration_seconds\":7200}")
		);
		count_is(j_get(mcp_with("list_time_entries", j_object(), as_text(reader)), "entries"), 0);
		count_is(j_get(mcp_with("list_time_entries", obj("all_users", j_boolean(1)), as_text(reader)), "entries"), 1);
		equal(
			mcp_with(
				"bulk_update_time_entries",
				add(pair("user_id", user_id, "entry_ids", one(entry_id)), "changes", obj("ended_at", j_text(time_end()))),
				as_text(writer)
			),
			obj("updated_count", j_number(1))
		);
		expect(mcp_with("get_time_entry", obj("entry_id", entry_id), guest_token), "ended_at", j_text(time_end()));
		rejected_with("get_time_entry", obj("entry_id", entry_id), as_text(reader));
		rejected_with("delete_time_entry", obj("entry_id", entry_id), as_text(writer));
		expect(rest_get(m_cat("time-entries/", as_text(entry_id)), session_of(guest)), "id", entry_id);
		finish_case();
	}
	if begin_case("mcp-time / stopping an assigned timer cannot move it to a different project") {
		time_server(0);
		let first = mcp_project("Planning");
		let second = mcp_project("Development");
		let timer = mcp("start_timer", pair("project_id", first, "started_at", j_text(time_start())));
		let stop = pair("entry_id", j_get(timer, "id"), "ended_at", j_text(time_end()));
		contains_value(j_text(rejected("stop_timer", replace(stop, "project_id", second))), j_text("already has a project"), 1);
		matches(
			mcp("get_running_timer", j_object()), "running",
			add(pair("ended_at", j_nothing(), "id", j_get(timer, "id")), "project_id", first)
		);
		mcp("stop_timer", replace(stop, "project_id", first));
		has(rest_get(path_id("time-entries", timer), cookie), pair("project_id", first, "ended_at", j_text(time_end())));
		finish_case();
	}
	if begin_case("mcp-time / merges into archived targets leave source records and their links intact") {
		time_server(0);
		let source = mcp("create_client", obj("name", j_text("Original")));
		let target = mcp("create_client", obj("name", j_text("Archived")));
		let source_id = j_get(mcp("create_project", pair("name", j_text("Planning"), "client_id", j_get(source, "id"))), "id");
		let target_id = mcp_project("Closed");
		let id = j_get(manual_entry(source_id, 0, mcp_token), "id");
		mcp("archive_client", obj("client_id", j_get(target, "id")));
		mcp("archive_project", obj("project_id", target_id));
		contains_value(
			j_text(rejected("merge_clients", pair("source_id", j_get(source, "id"), "target_id", j_get(target, "id")))),
			j_text("Restore the target client"),
			1
		);
		contains_value(
			j_text(rejected("merge_projects", pair("source_id", source_id, "target_id", target_id))),
			j_text("Restore the target project"),
			1
		);
		expect(rest_get(path_id("clients", source), cookie), "archived_at", j_nothing());
		has(rest_get(m_cat("projects/", as_text(source_id)), cookie), pair("client_id", j_get(source, "id"), "archived_at", j_nothing()));
		expect(rest_get(m_cat("time-entries/", as_text(id)), cookie), "project_id", source_id);
		finish_case();
	}
	if begin_case("mcp-time / archive_source false keeps clients and projects active while moving their links") {
		time_server(0);
		let source = mcp("create_client", obj("name", j_text("Original")));
		let target = mcp("create_client", obj("name", j_text("Destination")));
		let source_id = j_get(mcp("create_project", pair("name", j_text("Planning"), "client_id", j_get(source, "id"))), "id");
		let target_id = mcp_project("Delivery");
		let entry = manual_entry(source_id, 0, mcp_token);
		let clients = mcp(
			"merge_clients",
			add(pair("archive_source", j_boolean(0), "source_id", j_get(source, "id")), "target_id", j_get(target, "id"))
		);
		has(clients, json("{\"source_archived\":false,\"source_deleted\":false,\"moved_project_count\":1}"));
		expect(rest_get(path_id("clients", source), cookie), "archived_at", j_nothing());
		expect(rest_get(m_cat("projects/", as_text(source_id)), cookie), "client_id", j_get(target, "id"));
		let projects = mcp("merge_projects", add(pair("archive_source", j_boolean(0), "source_id", source_id), "target_id", target_id));
		has(projects, json("{\"source_archived\":false,\"source_deleted\":false,\"moved_time_entry_count\":1}"));
		expect(rest_get(m_cat("projects/", as_text(source_id)), cookie), "archived_at", j_nothing());
		expect(rest_get(path_id("time-entries", entry), cookie), "project_id", target_id);
		finish_case();
	}
	if begin_case("mcp-time / calendar reports handle leap days, fractional offsets, repeated hours and years before 1970") {
		time_server(0);
		let days = mcp("get_daily_time_report", json("{\"from\":\"2024-02-01\",\"to\":\"2024-03-01\",\"timezone\":\"Asia/Kathmandu\"}"));
		count_is(j_get(days, "days"), 29);
		has(
			last(j_get(days, "days")),
			json("{\"date\":\"2024-02-29\",\"from\":\"2024-02-28T18:15:00.000Z\",\"to\":\"2024-02-29T18:15:00.000Z\"}")
		);
		let october = mcp(
			"get_time_report",
			json("{\"timezone\":\"Australia/Lord_Howe\",\"from\":\"2026-10-04\",\"to\":\"2026-10-05\"}")
		);
		let short_day = dt_instant(text_at(october, "period.to")) - dt_instant(text_at(october, "period.from"));
		check(short_day == 23 * 3600000 + 1800000, "Lord Howe should have a 23.5 hour day");
		expect(october, "full_days", j_number(1));
		let fold = json("{\"timezone\":\"Europe/Helsinki\",\"from\":\"2026-10-25T03:30:00+03:00\",\"to\":\"2026-10-25T03:30:00+02:00\"}");
		let repeated = mcp("get_time_report", fold);
		has(repeated, json("{\"full_days\":0,\"average_seconds_per_day\":null}"));
		check(dt_instant(text_at(repeated, "period.to")) - dt_instant(text_at(repeated, "period.from")) == 3600000, "Repeated hour lost");
		matches(
			mcp("get_daily_time_report", fold), "days",
			one(add(pair("date", j_text("2026-10-25"), "from", at(repeated, "period.from")), "to", at(repeated, "period.to")))
		);
		let project_id = mcp_project("Pupler");
		let early = mcp(
			"create_time_entry",
			add(json("{\"started_at\":\"1969-12-31T23:59:59.250Z\",\"duration_seconds\":2}"), "project_id", project_id)
		);
		has(
			early,
			json("{\"started_at\":\"1969-12-31T23:59:59.250Z\",\"ended_at\":\"1970-01-01T00:00:01.250Z\",\"duration_seconds\":2}")
		);
		let epoch = mcp("get_time_report", json("{\"from\":\"1969-12-31\",\"to\":\"1970-01-02\"}"));
		has(epoch, json("{\"full_days\":2,\"total_seconds\":2,\"average_seconds_per_day\":1}"));
		equal(
			project_values(j_get(mcp("get_daily_time_report", json("{\"from\":\"0099-12-31\",\"to\":\"0100-01-02\"}")), "days"), "date"),
			json("[\"0099-12-31\",\"0100-01-01\"]")
		);
		rejected("get_time_report", json("{\"timezone\":\"Asia/Tokyo\",\"from\":\"2026-12-31\",\"to\":\"2026-12-29\"}"));
		expect(
			mcp("get_time_report", json("{\"from\":\"2026-12-29\",\"to\":\"2026-12-31\"}")),
			"period.from", j_text("2026-12-29T00:00:00.000Z")
		);
		finish_case();
	}
	if begin_case("mcp-time / report presets, Monday weeks and partial days use the server clock") {
		time_server(0);
		time_presets();
		finish_case();
	}
	if begin_case("mcp-time / daily pagination reaches the final supported day without requesting year 10000") {
		time_server(0);
		let from = "9999-12-30T23:59:59.999Z";
		let to = "9999-12-31T23:59:59.999Z";
		let project_id = mcp_project("Pupler");
		manual_entry(project_id, pair("started_at", j_text(from), "ended_at", j_text(to)), mcp_token);
		let range = add(add(json("{\"timezone\":\"UTC\",\"limit\":1}"), "from", j_text(from)), "to", j_text(to));
		let first = mcp("get_daily_time_report", range);
		matches(first, "days", json("[{\"date\":\"9999-12-30\",\"total_seconds\":0.001}]"));
		expect(first, "next_cursor", j_text("9999-12-31"));
		let last = mcp("get_daily_time_report", replace(range, "cursor", j_get(first, "next_cursor")));
		matches(last, "days", json("[{\"date\":\"9999-12-31\",\"total_seconds\":86399.999}]"));
		expect(last, "next_cursor", j_nothing());
		finish_case();
	}
	if begin_case("mcp-time / pre-epoch split, history filter and report windows agree at minus one millisecond") {
		time_server(0);
		let project_id = mcp_project("Pupler");
		let a = j_text(dt_iso(-2));
		let b = j_text(dt_iso(-1));
		let c = j_text(dt_iso(0));
		let d = j_text(dt_iso(1));
		let id = j_get(manual_entry(project_id, pair("started_at", a, "ended_at", d), mcp_token), "id");
		let halves = mcp("split_time_entry", pair("entry_id", id, "split_at", b));
		equal(project_values(j_get(halves, "entries"), "duration_seconds"), json("[0.001,0.002]"));
		let history = rest_get(m_cat("time-entries?view=history&before=", as_text(b)), cookie);
		equal(project_values(j_get(history, "entries"), "id"), one(id));
		let range = pair("from", b, "to", d);
		let mcp = mcp("get_time_report", replace(range, "timezone", j_text("UTC")));
		expect(mcp, "total_seconds", json("0.002"));
		let report = rest_get(m_cat("time-report?", encode_form(range)), cookie);
		matches(report, "period", range);
		expect(report, "total_seconds", j_get(mcp, "total_seconds"));
		let days = rest_get(m_cat("time-report?view=days&boundaries=", enc_url_component(j_encode(four(a, b, c, d)))), cookie);
		equal(project_values(days, "total_seconds"), json("[0.001,0.001,0.001]"));
		expect(rest_get("time-report?range=all", cookie), "total_seconds", json("0.003"));
		finish_case();
	}
	if begin_case("mcp-time / history and MCP cursors traverse ties, sparse IDs and the Unix epoch exactly once") {
		time_server(0);
		history_cursors();
		finish_case();
	}
	if begin_case("mcp-time / 50,000 intervals fit one report and narrowing an oversized scan recovers") {
		time_server("report");
		let range = json("{\"from\":\"2026-03-01\",\"to\":\"2026-04-01\"}");
		let summary = mcp("get_time_report", range);
		has(summary, json("{\"total_seconds\":1000000,\"entry_count\":50000,\"full_days\":31,\"average_seconds_per_day\":32258.06}"));
		let daily = mcp("get_daily_time_report", range);
		count_is(j_get(daily, "days"), 31);
		let total = 0;
		let day = j_first(j_get(daily, "days"));
		while day {
			total = total + int_at(day, "total_seconds");
			day = j_next(day);
		}
		expect(summary, "total_seconds", j_number(total));
		expect(mcp("find_time_overlaps", range), "overlaps", j_array());
		equal(
			project_values(j_get(mcp("find_time_gaps", replace(range, "offset", j_number(49998))), "gaps"), "duration_seconds"),
			json("[30,178430]")
		);
		count_is(j_get(mcp("list_time_quick_actions", j_object()), "quick_actions"), 8);
		count_is(j_get(mcp("suggest_time_descriptions", obj("project_id", j_number(1))), "descriptions"), 10);
		mcp("create_time_entry", json("{\"project_id\":1,\"started_at\":\"2026-03-01T00:00:00Z\",\"duration_seconds\":3600}"));
		contains_value(j_text(rejected("find_time_overlaps", range)), j_text("Too many entries"), 1);
		expect(
			mcp("find_time_overlaps", replace(replace(range, "to", j_text("2026-03-02")), "limit", j_number(1))),
			"next_offset", j_number(1)
		);
		finish_case();
	}
	if begin_case("mcp-time / dense overlaps stay paged and the report group limit applies before serialization") {
		time_server("overlaps");
		let window = pair("from", j_text(time_start()), "to", j_text(time_end()));
		contains_value(j_text(rejected("get_time_report", window)), j_text("Too many report groups"), 1);
		expect(mcp("get_time_report", replace(window, "project_id", j_number(1))), "total_seconds", j_number(3600));
		let page = mcp("find_time_overlaps", replace(replace(window, "limit", j_number(3)), "offset", j_number(1)));
		equal(project_values(j_get(page, "overlaps"), "entry_ids"), json("[[1,3],[2,3],[1,4]]"));
		expect(page, "next_offset", j_number(4));
		contains_value(
			j_text(rejected("find_time_overlaps", replace(replace(window, "limit", j_number(10)), "offset", j_number(100000)))),
			j_text("Too many matches"),
			1
		);
		expect(mcp("find_time_gaps", window), "gaps", j_array());
		finish_case();
	}
	if begin_case("mcp-time / pending and running imports block client deletion while completed and failed jobs allow it") {
		time_server("job-states");
		let client_id = j_first(json("[1,2]"));
		while client_id {
			contains_value(j_text(rejected("delete_client", obj("client_id", client_id))), j_text("import depends on this client"), 1);
			expect(mcp("get_client", obj("client_id", client_id)), "id", client_id);
			client_id = j_next(client_id);
		}
		client_id = j_first(json("[3,4]"));
		while client_id {
			equal(mcp("delete_client", obj("client_id", client_id)), pair("id", client_id, "deleted", j_boolean(1)));
			client_id = j_next(client_id);
		}
		finish_case();
	}
	if begin_case("mcp-time / description suggestions resolve equal start times by frequency and name before taking twelve") {
		time_server(0);
		let project_id = mcp_project("Pupler");
		manual_entry(project_id, obj("description", j_text("Common")), mcp_token);
		manual_entry(project_id, obj("description", j_text("Common")), mcp_token);
		let i = 0;
		while i < 14 {
			let prefix = "Item ";
			if i < 10 { prefix = "Item 0"; }
			manual_entry(project_id, obj("description", j_text(m_cat(prefix, m_int(i)))), mcp_token);
			i = i + 1;
		}
		manual_entry(
			project_id,
			add(pair("description", j_text("Latest"), "started_at", j_text(time_end())), "ended_at", j_text(time_after())),
			mcp_token
		);
		let descriptions = j_get(mcp("suggest_time_descriptions", obj("project_id", project_id)), "descriptions");
		count_is(descriptions, 12);
		equal(
			subarray(descriptions, 0, 3),
			three(
				add(json("{\"text\":\"Latest\",\"count\":1}"), "latest", j_text(time_end())),
				add(json("{\"text\":\"Common\",\"count\":2}"), "latest", j_text(time_start())),
				add(json("{\"text\":\"Item 00\",\"count\":1}"), "latest", j_text(time_start()))
			)
		);
		expect(last(descriptions), "text", j_text("Item 09"));
		equal(descriptions, rest_get(m_cat("time-entries?view=descriptions&user_id=1&project_id=", as_text(project_id)), cookie));
		finish_case();
	}
	return 0;
}
