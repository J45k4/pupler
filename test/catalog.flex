import "support/server.flex";

fn created_id(resource, fields) { return j_get(create(m_cat("/api/", resource), fields), "id"); }
fn receipt_id(currency, date) {
	let fields = pair("store_name", j_text("Store"), "currency", j_text(currency));
	return created_id("receipts", add(fields, "purchased_at", j_text(date)));
}
fn epoch_timer(project, start) {
	let fields = pair("project_id", project, "user_id", j_number(1));
	return request("POST", "/api/time-entries/start", add(fields, "started_at", start), 0);
}
fn add_meeting(title, day, project, session) {
	let date = m_cat("2026-03-", m_int(day));
	if day < 10 { date = m_cat("2026-03-0", m_int(day)); }
	let user = 1;
	if !m_eq(session, cookie) { user = 2; }
	let input = pair("description", j_text(title), "project_id", project);
	add(input, "user_id", j_number(user));
	add(input, "started_at", j_text(m_cat(date, "T10:00:00Z")));
	add(input, "ended_at", j_text(m_cat(date, "T10:30:00Z")));
	return http("POST", "/api/time-entries", input, cookie_header(session), 201);
}
fn rejected_creation(path, input) {
	api("POST", path, input, 400);
	return equal(get(path), j_array());
}
fn sample_receipt(date, name, group, currency, amount) {
	let fields = pair("store_name", j_text(name), "group_id", group);
	add(fields, "currency", j_text(currency));
	add(fields, "total_amount", amount);
	return create("/api/receipts", add(fields, "purchased_at", j_text(date)));
}

fn run_catalog() {
	if begin_case("native / PUT replaces optional fields while PATCH preserves them and missing required values roll back") {
		setup();
		let created = create(
			"/api/products",
			json("{\"name\":\"Juice\",\"category\":\"Drinks\",\"barcode\":\"123\",\"default_unit\":\"l\",\"is_perishable\":true}")
		);
		let patched = patch("/api/products/1", obj("name", j_text("Orange juice")));
		has(patched, json("{\"name\":\"Orange juice\",\"barcode\":\"123\",\"default_unit\":\"l\"}"));
		api("PUT", "/api/products/1", json("{\"name\":\"Soda\",\"category\":\"Drinks\"}"), 400);
		equal(get("/api/products/1"), patched);
		let replaced = api("PUT", "/api/products/1", json("{\"name\":\"Soda\",\"category\":\"Drinks\",\"is_perishable\":false}"), 200);
		has(
			replaced,
			add(
				json("{\"name\":\"Soda\",\"barcode\":null,\"default_unit\":null,\"is_perishable\":false}"),
				"created_at", j_get(created, "created_at")
			)
		);
		create("/api/shopping-lists", obj("name", j_text("Party")));
		create(
			"/api/shopping-list-items",
			json("{\"shopping_list_id\":2,\"name\":\"Drink\",\"quantity\":1,\"unit\":\"can\",\"done\":false,\"notes\":\"Cold\",\"product_id\":1}")
		);
		let values = json("{\"name\":\"Soda\",\"quantity\":3,\"unit\":\"can\",\"done\":false}");
		api("PUT", "/api/shopping-list-items/1", replace(values, "shopping_list_id", j_number(1)), 400);
		has(
			api("PUT", "/api/shopping-list-items/1", values, 200),
			replace(replace(replace(values, "shopping_list_id", j_number(2)), "product_id", j_nothing()), "notes", j_nothing())
		);
		let other = other_member();
		let project_id = j_get(create("/api/projects", obj("name", j_text("Maps"))), "id");
		let started_at = "2026-03-10T09:00:00.000Z";
		let ended_at = "2026-03-10T10:00:00.000Z";
		let point = add(pair("project_id", project_id, "started_at", j_text(started_at)), "ended_at", j_text(ended_at));
		expect(create("/api/time-entries", point), "user_id", j_nothing());
		expect(
			http("POST", "/api/time-entries", replace(point, "description", j_text("Test")), cookie_header(other), 201),
			"user_id", j_number(2)
		);
		has(
			http("PUT", "/api/time-entries/2", point, cookie_header(other), 200),
			replace(replace(point, "user_id", j_number(2)), "description", j_nothing())
		);
		http("PUT", "/api/time-entries/2", obj("user_id", j_number(1)), cookie_header(other), 403);
		finish_case();
	}
	if begin_case("native / catalog sorting orders names, active projects and decimal values") {
		setup();
		let colors = json("{\"Honey\":\"#ba5a31\",\"Apple\":\"#b7791f\",\"Ääni ⌚\":\"#6f5aa8\",\"Bakery 🍞\":\"#3f6f9f\"}");
		let name = j_first(json("[\"Honey\",\"Apple\",\"Apple\",\"Ääni ⌚\",\"Bakery 🍞\"]"));
		while name {
			create("/api/products", add(json("{\"is_perishable\":false,\"category\":\"Food\"}"), "name", name));
			let archive = j_nothing();
			if m_eq(j_value(name), "Apple") { archive = j_text("2026-01-02T00:00:00Z"); }
			let project = create("/api/projects", pair("name", name, "archived_at", archive));
			expect(project, "color", j_get(colors, j_value(name)));
			name = j_next(name);
		}
		equal(project_values(get("/api/products"), "id"), json("[2,3,5,1,4]"));
		equal(project_values(get("/api/products?sort=id&offset=2&limit=2"), "id"), json("[3,4]"));
		equal(project_values(get("/api/projects"), "id"), json("[5,1,4,2,3]"));
		let total_amount = j_first(json("[10.5,0,-4.25,2.25,null]"));
		while total_amount {
			create(
				"/api/receipts",
				add(
					json("{\"store_name\":\"Cafe\",\"purchased_at\":\"2026-03-10T10:15:00Z\",\"currency\":\"EUR\"}"),
					"total_amount", total_amount
				)
			);
			total_amount = j_next(total_amount);
		}
		equal(project_values(get("/api/receipts?sort=total_amount"), "id"), json("[5,3,2,4,1]"));
		equal(project_values(get("/api/receipts?sort=total_amount&order=desc"), "id"), json("[1,4,2,3,5]"));
		finish_case();
	}
	if begin_case("native / private lists, viewer and editor roles, hiding, soft removal and restoration") {
		setup();
		let other = other_member();
		let input = json("{\"name\":\"Leipä 🍞\",\"quantity\":1.25,\"unit\":\"kg\",\"done\":false}");
		has(create("/api/shopping-list-items", input), input);
		equal(http("GET", "/api/shopping-list-items", 0, cookie_header(other), 200), j_array());
		http("GET", "/api/shopping-list-items/1", 0, cookie_header(other), 404);
		create("/api/shopping-lists/1/members", json("{\"username\":\"other\",\"role\":\"viewer\"}"));
		http("PATCH", "/api/shopping-list-items/1", obj("done", j_boolean(1)), cookie_header(other), 403);
		http("PATCH", "/api/shopping-lists/1", json("{\"hidden\":true,\"name\":\"unauthorized\"}"), cookie_header(other), 403);
		expect(http("GET", "/api/shopping-lists/1", 0, cookie_header(other), 200), "hidden", j_boolean(0));
		expect(http("PATCH", "/api/shopping-lists/1", obj("hidden", j_boolean(1)), cookie_header(other), 200), "hidden", j_boolean(1));
		expect(get("/api/shopping-lists/1"), "hidden", j_boolean(0));
		patch("/api/shopping-lists/1/members/2", obj("role", j_text("editor")));
		expect(http("PATCH", "/api/shopping-list-items/1", obj("done", j_boolean(1)), cookie_header(other), 200), "done", j_boolean(1));
		expect(patch("/api/shopping-list-items/1", obj("removed", j_boolean(1))), "done", j_boolean(0));
		equal(get("/api/shopping-list-items"), j_array());
		count_is(get("/api/shopping-list-items?removed=true"), 1);
		expect(patch("/api/shopping-list-items/1", obj("removed", j_boolean(0))), "removed_at", j_nothing());
		remove("/api/shopping-lists/1/members/2");
		http("GET", "/api/shopping-list-items/1", 0, cookie_header(other), 404);
		create("/api/todos", json("{\"todo_list_id\":1,\"title\":\"Test\"}"));
		check(m_len(text_at(patch("/api/todos/1", obj("status", j_number(2))), "completed_at")) > 0, "Expected a non-empty value");
		expect(patch("/api/todos/1", obj("status", j_number(1))), "completed_at", j_nothing());
		equal(http("GET", "/api/todos", 0, cookie_header(other), 200), j_array());
		finish_case();
	}
	if begin_case("native / timers enforce ownership and project assignment, switch atomically and survive restart") {
		setup();
		let other = other_member();
		create("/api/clients", obj("name", j_text("Company")));
		create("/api/projects", json("{\"name\":\"Project\",\"client_id\":1}"));
		let started_at = "2026-03-10T09:00:00+02:00";
		let later = "2026-03-10T08:30:00.000Z";
		expect(
			create("/api/time-entries/start", obj("started_at", j_text(started_at))), "started_at",
			j_text("2026-03-10T07:00:00.000Z")
		);
		api("POST", "/api/time-entries/1/stop", obj("ended_at", j_text(later)), 400);
		api("POST", "/api/time-entries/start", pair("started_at", j_text(later), "project_id", j_number(1)), 400);
		http("PATCH", "/api/time-entries/1", obj("project_id", j_number(1)), cookie_header(other), 404);
		http("POST", "/api/time-entries/start", obj("user_id", j_number(1)), cookie_header(other), 403);
		patch("/api/time-entries/1", obj("project_id", j_number(1)));
		create("/api/time-entries/start", pair("started_at", j_text(later), "project_id", j_number(1)));
		expect(get("/api/time-entries/1"), "ended_at", j_text(later));
		stop_server();
		launch(db_file, 0, port);
		equal(project_values(get("/api/time-entries?running=true"), "id"), json("[2]"));
		api("POST", "/api/time-entries/2/stop", obj("ended_at", j_text("2026-03-10T09:00:00Z")), 200);
		equal(get("/api/time-entries?running=true"), j_array());
		equal(http("GET", "/api/time-entries", 0, cookie_header(other), 200), j_array());
		finish_case();
	}
	if begin_case("native / immediate timer stops still produce positive durations without rewriting supplied times") {
		setup();
		let project_id = j_get(create("/api/projects", obj("name", j_text("Quick"))), "id");
		let i = 0;
		while i < 12 {
			let row = create("/api/time-entries/start", obj("project_id", project_id));
			let stopped = api("POST", indexed("/api/time-entries", row, "/stop"), j_object(), 200);
			let end = dt_instant(text_at(stopped, "ended_at"));
			check(end > dt_instant(text_at(row, "started_at")), "Expected positive timer duration");
			i = i + 1;
		}
		let start = "2026-03-10T10:00:00Z";
		api(
			"POST", "/api/time-entries",
			add(pair("project_id", project_id, "started_at", j_text(start)), "ended_at", j_text(start)),
			400
		);
		finish_case();
	}
	if begin_case("native / REST timers keep negative milliseconds distinct from invalid timestamps") {
		setup();
		let project_id = j_get(create("/api/projects", obj("name", j_text("Epoch"))), "id");
		let first = epoch_timer(project_id, j_text("1970-01-01T00:59:59.998+01:00"));
		require_status(first, 201);
		expect(first, "body.started_at", j_text(dt_iso(-2)));
		let bad = j_first(three(j_text(dt_iso(-3)), j_text(dt_iso(-2)), j_text("1969-11-31T00:00:00Z")));
		while bad {
			require_status(epoch_timer(project_id, bad), 400);
			bad = j_next(bad);
		}
		let second = epoch_timer(project_id, j_text(dt_iso(-1)));
		require_status(second, 201);
		expect(get("/api/time-entries/1"), "ended_at", j_text(dt_iso(-1)));
		api("POST", "/api/time-entries/2/stop", obj("ended_at", j_text("bad time")), 400);
		api("POST", "/api/time-entries/2/stop", obj("ended_at", j_text(dt_iso(-1))), 400);
		api("POST", "/api/time-entries/2/stop", obj("ended_at", j_text(dt_iso(0))), 200);
		expect(get("/api/time-report?range=all"), "total_seconds", json("0.002"));
		finish_case();
	}
	if begin_case("native / timer options search active projects, clients and only the user's pins and descriptions") {
		setup();
		let other = other_member();
		let client = created_id("clients", obj("name", j_text("Käpy Studio")));
		let project = created_id("projects", pair("name", j_text("Website"), "client_id", client));
		let unused = created_id("projects", pair("name", j_text("Brand"), "client_id", client));
		let old = created_id("projects", obj("name", j_text("Archived")));
		add_meeting("  Page review ", 1, project, cookie);
		add_meeting("Page REVIEW", 2, project, cookie);
		add_meeting("Retired", 3, old, cookie);
		add_meeting("Private", 4, project, other);
		patch(m_cat("/api/projects/", as_text(old)), obj("archived_at", j_text("2026-03-19T10:00:00Z")));
		api("PUT", "/api/time-quick-actions", pair("description", j_text("Planning"), "project_id", j_nothing()), 204);
		http("PUT", "/api/time-quick-actions", pair("description", j_text("Other pin"), "project_id", project), cookie_header(other), 204);
		let path = "/api/time-entries?view=timer-options";
		let mine = get(path);
		equal(project_values(j_get(mine, "projects"), "project_id"), two(unused, project));
		equal(project_values(j_get(mine, "descriptions"), "description"), json("[\"Planning\",\"Page REVIEW\"]"));
		expect(mine, "descriptions.0.project_id", j_nothing());
		expect(mine, "more", j_boolean(0));
		let theirs = http("GET", path, 0, cookie_header(other), 200);
		equal(project_values(j_get(theirs, "descriptions"), "description"), json("[\"Other pin\",\"Private\"]"));
		let match = get(h_cat3(path, "&q=", enc_url_component("rev  KÄP web")));
		count_is(j_get(match, "projects"), 0);
		count_is(j_get(match, "descriptions"), 1);
		expect(match, "descriptions.0", json("{\"project_id\":1,\"project\":\"Website\",\"client\":\"Käpy Studio\",\"description\":\"Page REVIEW\"}"));
		let first_page = get(m_cat(path, "&limit=1"));
		expect(first_page, "projects.0.project_id", unused);
		expect(first_page, "more", j_boolean(1));
		let second = get(m_cat(path, "&offset=1&limit=1"));
		expect(second, "projects.0.project_id", project);
		expect(second, "descriptions.0.description", j_text("Page REVIEW"));
		expect(second, "more", j_boolean(0));
		let only = get(m_cat(path, "&q=studio&projects_only=1"));
		equal(j_get(only, "projects"), j_get(mine, "projects"));
		count_is(j_get(only, "descriptions"), 0);
		api("GET", m_cat(path, "&user_id=2"), 0, 400);
		api("GET", m_cat(path, "&limit=0"), 0, 400);
		finish_case();
	}
	if begin_case("native / timer options include unused projects beyond 65 and keep the same work on separate projects") {
		setup();
		let a = created_id("projects", obj("name", j_text("Alpine")));
		let b = created_id("projects", obj("name", j_text("Baltic")));
		let i = 0;
		while i < 65 {
			created_id("projects", obj("name", j_text(m_cat("Team ", m_int(i)))));
			i = i + 1;
		}
		let unused = created_id("projects", obj("name", j_text("Zebra")));
		add_meeting("Design", 1, a, cookie);
		add_meeting("Design", 2, b, cookie);
		api("PUT", "/api/time-quick-actions", pair("project_id", a, "description", j_text("Design")), 204);
		let path = "/api/time-entries?view=timer-options";
		let end = get(m_cat(path, "&offset=65"));
		count_is(j_get(end, "projects"), 3);
		expect(end, "projects.2.project_id", unused);
		expect(end, "more", j_boolean(0));
		let found = get(m_cat(path, "&q=zeb"));
		expect(found, "projects.0.project_id", unused);
		expect(found, "projects.0.client", j_nothing());
		expect(found, "projects.0.description", j_nothing());
		let work = get(m_cat(path, "&q=design"));
		equal(project_values(j_get(work, "descriptions"), "project_id"), two(a, b));
		count_is(j_get(work, "projects"), 0);
		finish_case();
	}
	if begin_case("native / timer shortcuts combine private pins with frequent active projects and suggested descriptions") {
		setup();
		let other = other_member();
		let project = create("/api/projects", obj("name", j_text("Active")));
		let archived = create("/api/projects", obj("name", j_text("Old")));
		let i = 1;
		while i < 13 {
			add_meeting(m_cat("Meeting ", m_int(i)), i, j_get(project, "id"), cookie);
			i = i + 1;
		}
		add_meeting("Meeting 1", 14, j_get(project, "id"), cookie);
		add_meeting("  Ääni  ", 15, j_get(project, "id"), cookie);
		add_meeting("ÄÄNI", 16, j_get(project, "id"), cookie);
		add_meeting("Closed", 17, j_get(archived, "id"), cookie);
		add_meeting("Private", 18, j_get(project, "id"), other);
		patch(m_cat("/api/projects/", ref_id(archived)), obj("archived_at", j_text("2026-03-19T10:00:00Z")));
		http(
			"PUT", "/api/time-quick-actions",
			pair("description", j_text("Private"), "project_id", j_get(project, "id")),
			cookie_header(other), 204
		);
		api("PUT", "/api/time-quick-actions", pair("description", j_text("Meeting 3"), "project_id", j_get(project, "id")), 204);
		http(
			"PUT", "/api/time-quick-actions",
			pair("description", j_text("Personal"), "project_id", j_nothing()), cookie_header(cookie),
			204
		);
		let rows = j_get(get("/api/time-entries?view=timer&user_id=1"), "quick_actions");
		count_is(rows, 8);
		matches(rows, "0", json("{\"description\":\"Personal\",\"starred\":true,\"project_id\":null}"));
		matches(rows, "1", json("{\"description\":\"Meeting 3\",\"starred\":true,\"entry_count\":1,\"total_seconds\":1800}"));
		matches(rows, "2", json("{\"description\":\"Meeting 1\",\"starred\":false,\"entry_count\":2,\"total_seconds\":3600}"));
		expect(rows, "3.description", j_text("ÄÄNI"));
		matches(
			http("GET", "/api/time-entries?view=timer", 0, cookie_header(other), 200),
			"quick_actions", json("[{\"description\":\"Private\",\"starred\":true}]")
		);
		let descriptions = j_text(m_cat("time-entries?view=descriptions&user_id=1&project_id=", ref_id(project)));
		equal(
			get(m_cat("/api/", h_cat3(as_text(descriptions), "&q=", enc_url_component("ää")))),
			json("[{\"text\":\"ÄÄNI\",\"count\":2,\"latest\":\"2026-03-16T10:00:00.000Z\"}]")
		);
		count_is(get(m_cat("/api/", as_text(descriptions))), 12);
		http("GET", m_cat("/api/", as_text(descriptions)), 0, cookie_header(other), 403);
		api("DELETE", "/api/time-quick-actions", pair("description", j_text("Meeting 3"), "project_id", j_get(project, "id")), 204);
		i = 1;
		while i <= 8 {
			let pin = pair("description", j_text(m_cat("Pin ", m_int(i))), "project_id", j_get(project, "id"));
			api("PUT", "/api/time-quick-actions", pin, 204);
			i = i + 1;
		}
		equal(
			project_values(j_get(get("/api/time-entries?view=timer&user_id=1"), "quick_actions"), "description"),
			json("[\"Pin 8\",\"Pin 7\",\"Pin 6\",\"Pin 5\",\"Pin 4\",\"Pin 3\",\"Pin 2\",\"Pin 1\",\"Personal\"]")
		);
		finish_case();
	}
	if begin_case("native / spending uses the selected time zone only for that request") {
		setup_with(obj("TZ", j_text("UTC")));
		let product_id = j_get(
			create("/api/products", json("{\"is_perishable\":false,\"name\":\"Coffee\",\"category\":\"Drink\"}")),
			"id"
		);
		let receipt_id = j_get(
			create("/api/receipts", json("{\"store_name\":\"Cafe\",\"purchased_at\":\"2026-01-31T23:30:00Z\",\"currency\":\"EUR\"}")),
			"id"
		);
		create(
			"/api/receipt-items",
			add(add(json("{\"quantity\":1,\"unit\":\"pcs\",\"line_total\":10}"), "receipt_id", receipt_id), "product_id", product_id)
		);
		let endpoint = "spending?range=all&to=2026-02-01T12:00:00Z";
		let local = http("GET", m_cat("/api/", endpoint), 0, cookie_header(m_cat(cookie, "; pupler_flex_tz=Europe/Helsinki")), 200);
		expect(local, "current_month_totals", json("[{\"currency\":\"EUR\",\"total\":10}]"));
		expect(local, "daily_average_totals.0.day_count", j_number(1));
		let suffix = j_first(json("[\"\",\"; pupler_flex_tz=../../etc/passwd\",\"; pupler_flex_tz=UTC\"]"));
		while suffix {
			let utc = http("GET", m_cat("/api/", endpoint), 0, cookie_header(m_cat(cookie, as_text(suffix))), 200);
			expect(utc, "current_month_totals", j_array());
			expect(utc, "daily_average_totals.0.day_count", j_number(2));
			suffix = j_next(suffix);
		}
		finish_case();
	}
	if begin_case("native / receipt search, combined filters, totals and stable pages agree across offsets, missing amounts and currencies") {
		setup();
		let group_id = j_get(create("/api/groups", obj("name", j_text("Home"))), "id");
		let purchased_at = "2026-03-10T01:00:00.123Z";
		sample_receipt(purchased_at, "MÄKI", j_nothing(), "GBP", j_nothing());
		sample_receipt(purchased_at, "Mäki", group_id, "USD", j_number(0));
		sample_receipt(purchased_at, "Mäki", group_id, "EUR", json("1.15"));
		sample_receipt(purchased_at, "Mäki", group_id, "EUR", j_nothing());
		sample_receipt(purchased_at, "Other", group_id, "EUR", j_number(8));
		sample_receipt("2026-03-10T01:00:00.124Z", "Mäki", group_id, "EUR", json("2.2"));
		let filters = encode_form(json("{\"q\":\" mäki \",\"before\":\"2026-03-10T03:00:00.124+02:00\"}"));
		let totals = get(m_cat("/api/receipts?view=totals&", filters));
		equal(
			totals,
			three(
				json("{\"group_id\":null,\"currency\":\"GBP\",\"total_amount\":null,\"receipt_count\":1,\"unknown_count\":1}"),
				add(json("{\"currency\":\"EUR\",\"total_amount\":1.15,\"receipt_count\":2,\"unknown_count\":1}"), "group_id", group_id),
				add(json("{\"currency\":\"USD\",\"total_amount\":0,\"receipt_count\":1,\"unknown_count\":0}"), "group_id", group_id)
			)
		);
		filters = h_cat3(filters, "&group_id=", as_text(group_id));
		let page = m_cat("/api/receipts?view=page&limit=2&", filters);
		let first_page = get(page);
		let receipts = j_get(first_page, "receipts");
		let next_cursor = j_get(first_page, "next_cursor");
		equal(project_values(receipts, "id"), json("[4,3]"));
		kind_is(next_cursor, 2);
		let tail = get(h_cat3(page, "&cursor=", as_text(next_cursor)));
		equal(project_values(j_get(tail, "receipts"), "id"), json("[2]"));
		expect(tail, "next_cursor", j_nothing());
		expect(get("/api/receipts?view=page&q=%235"), "receipts.0.store_name", j_text("Other"));
		let queries = j_split("group_id=0 group_id= group_id=-1 group_id=text cursor= before=bad limit=101", 32);
		add(queries, 0, j_text(m_cat("q=", h_repeat("a", 201))));
		let bad = j_first(queries);
		while bad {
			api("GET", m_cat("/api/receipts?view=page&", as_text(bad)), 0, 400);
			bad = j_next(bad);
		}
		finish_case();
	}
	if begin_case("native / linked purchases, spending totals, inventory usage and container cycles") {
		setup();
		let ingredient_id = created_id("ingredients", obj("name", j_text("Rye")));
		let product_id = created_id(
			"products",
			add(
				json("{\"is_perishable\":false,\"name\":\"Bread\",\"category\":\"Food\",\"barcode\":\"123\"}"),
				"ingredient_id", ingredient_id
			)
		);
		let soap = created_id("products", json("{\"is_perishable\":false,\"name\":\"Soap\",\"category\":\"Supplies\"}"));
		let receipt_id = receipt_id("eur", "2026-03-01T10:00:00Z");
		let line = created_id(
			"receipt-items",
			add(add(json("{\"quantity\":1.5,\"unit\":\"kg\",\"unit_price\":2.4}"), "receipt_id", receipt_id), "product_id", product_id)
		);
		created_id(
			"receipt-items",
			add(
				add(json("{\"quantity\":5,\"unit\":\"pcs\",\"unit_price\":0.1,\"line_total\":1.15}"), "receipt_id", receipt_id),
				"product_id", soap
			)
		);
		let usd = receipt_id("USD", "2026-03-02T10:00:00Z");
		created_id(
			"receipt-items",
			add(add(json("{\"quantity\":0.75,\"unit\":\"kg\",\"line_total\":10}"), "receipt_id", usd), "product_id", product_id)
		);
		created_id("receipt-items", add(add(json("{\"quantity\":2,\"unit\":\"pcs\"}"), "receipt_id", usd), "product_id", product_id));
		let gbp = receipt_id("GBP", "2026-02-10T10:00:00Z");
		created_id(
			"receipt-items",
			add(add(json("{\"quantity\":2,\"unit\":\"kg\",\"line_total\":8}"), "receipt_id", gbp), "product_id", product_id)
		);
		let container_id = created_id("inventory-containers", obj("name", j_text("Kitchen")));
		let child = created_id("inventory-containers", pair("name", j_text("Shelf"), "parent_container_id", container_id));
		api("PATCH", m_cat("/api/inventory-containers/", as_text(container_id)), obj("parent_container_id", child), 400);
		let item = add(
			add(add(json("{\"name\":\"Loaf\",\"quantity\":1.5,\"unit\":\"kg\"}"), "product_id", product_id), "receipt_item_id", line),
			"container_id", container_id
		);
		created_id("inventory-items", item);
		created_id("inventory-items", replace(replace(item, "quantity", json("0.125")), "consumed_at", j_text("2026-03-02T10:00:00Z")));
		api("POST", "/api/inventory-items", replace(item, "receipt_item_id", j_number(9999)), 400);
		let summary = get("/api/spending?range=all&to=2026-03-02T12:00:00Z");
		expect(summary, "item_count", j_number(5));
		expect(summary, "missing_total_count", j_number(1));
		expect(summary, "currency_totals", json("[{\"currency\":\"EUR\",\"total\":13.52},{\"currency\":\"GBP\",\"total\":8}]"));
		matches(summary, "categories.0", json("{\"category\":\"Food\",\"currency\":\"EUR\",\"total\":12.37,\"item_count\":3}"));
		equal(project_values(at(summary, "categories.0.items"), "amount"), json("[8.77,null,3.6]"));
		expect(summary, "current_month_totals", json("[{\"currency\":\"EUR\",\"total\":13.52}]"));
		expect(summary, "daily_average_totals.0", json("{\"currency\":\"EUR\",\"total\":6.76,\"day_count\":2}"));
		api("GET", "/api/spending?range=all&days=1", 0, 400);
		expect(get("/api/spending?to=2026-03-02T12:00:00Z&days=1"), "item_count", j_number(2));
		let stats = get("/api/product-stats");
		matches(stats, "0", json("{\"product_name\":\"Bread\",\"bought_count\":4,\"used_count\":1,\"total_cost_sort\":20.37}"));
		expect(stats, "0.bought_quantities", json("[{\"unit\":\"kg\",\"quantity\":4.25},{\"unit\":\"pcs\",\"quantity\":2}]"));
		expect(stats, "0.used_quantities", json("[{\"unit\":\"kg\",\"quantity\":0.125}]"));
		let cursor = j_get(get("/api/receipts?view=page&limit=1"), "next_cursor");
		let decoded = enc_base64url_decode(as_text(cursor));
		expect(j_parse_bytes(decoded, enc_base64url_size(as_text(cursor))), "id", usd);
		expect(get(m_cat("/api/receipts?view=page&limit=1&cursor=", as_text(cursor))), "receipts.0.id", receipt_id);
		api("GET", "/api/receipts?view=page&cursor=oops", 0, 400);
		includes_row(
			get("/api/receipts?view=totals"),
			json("{\"group_id\":null,\"currency\":\"GBP\",\"unknown_count\":1,\"total_amount\":null,\"receipt_count\":1}")
		);
		api("DELETE", m_cat("/api/products/", as_text(product_id)), 0, 409);
		expect(get(m_cat("/api/products/", as_text(product_id))), "ingredient.name", j_text("Rye"));
		finish_case();
	}
	if begin_case("native / recipe detail keeps ordered ingredients, product summaries, meal plans and shopping links consistent") {
		setup();
		let ingredient_id = created_id("ingredients", json("{\"name\":\"Tomato\",\"default_unit\":\"pcs\"}"));
		let other = created_id("ingredients", obj("name", j_text("Onion")));
		let product_id = created_id(
			"products",
			add(
				json("{\"is_perishable\":false,\"name\":\"Cherry tomatoes\",\"category\":\"Produce\",\"default_unit\":\"g\"}"),
				"ingredient_id", ingredient_id
			)
		);
		let link = created_id(
			"product-links",
			add(json("{\"label\":\"Store\",\"url\":\"https://example.test/tomatoes\"}"), "product_id", product_id)
		);
		api("PATCH", m_cat("/api/product-links/", as_text(link)), obj("url", j_text("javascript:alert(1)")), 400);
		let recipe_id = created_id("recipes", json("{\"name\":\"Salad\",\"servings\":2,\"instructions\":\"Toss\",\"is_active\":true}"));
		let salt = created_id(
			"recipe-ingredients",
			add(json("{\"name\":\"Salt\",\"quantity\":0.5,\"unit\":\"tsp\",\"is_optional\":true}"), "recipe_id", recipe_id)
		);
		let tomato_fields = json("{\"name\":\"Tomato\",\"quantity\":200,\"unit\":\"g\",\"is_optional\":false}");
		add(tomato_fields, "recipe_id", recipe_id);
		add(tomato_fields, "ingredient_id", ingredient_id);
		let tomato = created_id("recipe-ingredients", add(tomato_fields, "product_id", product_id));
		api("PATCH", m_cat("/api/recipe-ingredients/", as_text(tomato)), obj("ingredient_id", other), 400);
		let meal = add(
			json("{\"planned_date\":\"2026-03-02\",\"meal_type\":\"dinner\",\"servings\":2,\"status\":\"planned\"}"),
			"recipe_id", recipe_id
		);
		api("POST", "/api/meal-plan-items", replace(meal, "planned_date", j_text("2026-02-29")), 400);
		let id = created_id("meal-plan-items", meal);
		let item_fields = json("{\"name\":\"Tomato\",\"quantity\":1,\"unit\":\"pack\",\"done\":false}");
		add(item_fields, "ingredient_id", ingredient_id);
		add(item_fields, "product_id", product_id);
		let item = created_id("shopping-list-items", add(item_fields, "source_recipe_id", recipe_id));
		api("DELETE", m_cat("/api/recipes/", as_text(recipe_id)), 0, 409);
		stop_server();
		launch(db_file, 0, port);
		let recipe = get(m_cat("/api/recipes/", as_text(recipe_id)));
		expect(recipe, "recipe_images", j_array());
		count_is(j_get(recipe, "ingredients"), 2);
		matches(
			recipe, "ingredients.0",
			add(json("{\"quantity\":0.5,\"ingredient\":null,\"product\":null,\"is_optional\":true}"), "id", salt)
		);
		matches(
			recipe, "ingredients.1",
			add(
				pair("ingredient", json("{\"name\":\"Tomato\",\"default_unit\":\"pcs\"}"), "id", tomato),
				"product",
				add(json("{\"name\":\"Cherry tomatoes\",\"default_unit\":\"g\",\"picture_file\":null}"), "ingredient_id", ingredient_id)
			)
		);
		matches(get(m_cat("/api/meal-plan-items?recipe_id=", as_text(recipe_id))), "0", merge(obj("id", id), meal));
		expect(get(m_cat("/api/shopping-list-items/", as_text(item))), "product", at(recipe, "ingredients.1.product"));
		remove(m_cat("/api/recipe-ingredients/", as_text(salt)));
		remove(m_cat("/api/recipe-ingredients/", as_text(tomato)));
		remove(m_cat("/api/meal-plan-items/", as_text(id)));
		patch(m_cat("/api/shopping-list-items/", as_text(item)), obj("source_recipe_id", j_nothing()));
		remove(m_cat("/api/recipes/", as_text(recipe_id)));
		finish_case();
	}
	if begin_case("native / location points enforce creator permissions, track sequences and detach on deletion") {
		setup();
		let other = other_member();
		let input = json("{\"name\":\"Walk\",\"activity_type\":\"walking\"}");
		create("/api/tracks", input);
		let point = json("{\"track_id\":1,\"sequence\":2,\"latitude\":61.41111,\"longitude\":23.45,\"altitude\":-1.2}");
		http("POST", "/api/locations", point, cookie_header(other), 403);
		api("POST", "/api/locations", replace(point, "latitude", j_number(-91)), 400);
		create("/api/location-points", point);
		api("POST", "/api/location-points", point, 409);
		create("/api/location-points", replace(replace(point, "sequence", j_number(0)), "latitude", json("1e-7")));
		let track = get("/api/tracks/1");
		expect(track, "_count.points", j_number(2));
		equal(project_values(j_get(track, "points"), "sequence"), json("[0,2]"));
		equal(get("/api/locations?kind=places"), j_array());
		api("GET", "/api/locations?kind=places&track_id=1", 0, 400);
		http("PATCH", "/api/location-points/1", obj("notes", j_text("test")), cookie_header(other), 403);
		http("DELETE", "/api/tracks/1", 0, cookie_header(other), 403);
		remove("/api/tracks/1");
		count_is(get("/api/locations?kind=places"), 2);
		finish_case();
	}
	if begin_case("native / catalog filtering folds Finnish names, respects nullable fields and validates empty results") {
		setup();
		api("GET", "/api/products?is_perishable=maybe", 0, 400);
		api("GET", "/api/products?unsupported=test", 0, 400);
		api("GET", "/api/users?password_hash=null", 0, 400);
		let name = "Öljy ja leipä";
		create("/api/products", add(json("{\"is_perishable\":false,\"category\":\"Food\"}"), "name", j_text(name)));
		count_is(get(m_cat("/api/products?name=", enc_url_component("ÖLJY JA LEIPÄ"))), 1);
		count_is(get("/api/products?name_contains=LEIP%C3%84&barcode=null"), 1);
		equal(get("/api/products?name=Leip%C3%A4"), j_array());
		create("/api/groups", obj("name", j_text("Käyttö")));
		api("POST", "/api/groups", obj("name", j_text("KÄYTTÖ")), 409);
		finish_case();
	}
	if begin_case("native / inventory counts follow nested moves, consumption, search and detachment") {
		setup();
		equal(
			get("/api/inventory-containers?view=tree"),
			json("{\"mode\":\"active\",\"item_count\":0,\"unassigned_count\":0,\"containers\":[]}")
		);
		create("/api/inventory-containers", pair("name", j_text("Kitchen"), "parent_container_id", j_nothing()));
		create("/api/inventory-containers", pair("name", j_text("Freezer"), "parent_container_id", j_number(1)));
		create("/api/inventory-containers", pair("name", j_text("Drawer"), "parent_container_id", j_number(2)));
		create(
			"/api/inventory-items",
			add(json("{\"name\":\"Hernekeitto\",\"unit\":\"pcs\",\"quantity\":1}"), "container_id", j_number(1))
		);
		create("/api/inventory-items", add(json("{\"name\":\"Jääpala\",\"unit\":\"pcs\",\"quantity\":1}"), "container_id", j_number(3)));
		create("/api/inventory-items", add(json("{\"name\":\"Coffee\",\"unit\":\"pcs\",\"quantity\":1}"), "container_id", j_nothing()));
		has(
			get("/api/inventory-containers?view=tree"),
			json(h_cat3(
				"{\"item_count\":3,\"unassigned_count\":1,\"containers\":[{\"id\":3,\"name\":\"Drawer\",\"direct_count\":1,",
				"\"item_count\":1},{\"id\":2,\"name\":\"Freezer\",\"direct_count\":0,\"item_count\":1},{\"id\":1,",
				"\"name\":\"Kitchen\",\"direct_count\":1,\"item_count\":2}]}"
			))
		);
		expect(get("/api/inventory-containers?view=tree&q=J%C3%84%C3%84"), "containers.2.item_count", j_number(1));
		api("PATCH", "/api/inventory-containers/1", obj("parent_container_id", j_number(3)), 400);
		patch("/api/inventory-containers/3", obj("parent_container_id", j_number(1)));
		patch("/api/inventory-items/3", obj("container_id", j_number(3)));
		patch("/api/inventory-items/2", obj("consumed_at", j_text("2026-03-04T10:00:00Z")));
		equal(project_values(j_get(get("/api/inventory-containers?view=tree"), "containers"), "item_count"), json("[1,0,2]"));
		equal(
			project_values(j_get(get("/api/inventory-containers?view=tree&mode=consumed"), "containers"), "item_count"),
			json("[1,0,1]")
		);
		equal(project_values(j_get(get("/api/inventory-containers?view=tree&mode=all"), "containers"), "item_count"), json("[2,0,3]"));
		remove("/api/inventory-containers/3");
		has(get("/api/inventory-containers?view=tree&mode=all"), json("{\"item_count\":3,\"unassigned_count\":2}"));
		api("GET", "/api/inventory-containers?view=tree&mode=unknown", 0, 400);
		api("GET", "/api/inventory-containers?view=tree&extra=1", 0, 400);
		finish_case();
	}
	if begin_case("native / creation requires explicit catalog flags, receipt currency and shopping fields") {
		setup();
		let recipe = obj("name", j_text("Bread"));
		api("POST", "/api/recipes", recipe, 400);
		expect(create("/api/recipes", replace(recipe, "is_active", j_boolean(0))), "id", j_number(1));
		rejected_creation("/api/products", json("{\"name\":\"Flour\",\"category\":\"Food\"}"));
		rejected_creation("/api/receipts", json("{\"store_name\":\"Store\",\"purchased_at\":\"2026-03-01T10:00:00Z\"}"));
		rejected_creation("/api/recipe-ingredients", json("{\"recipe_id\":1,\"name\":\"Flour\",\"quantity\":1,\"unit\":\"kg\"}"));
		rejected_creation("/api/shopping-list-items", json("{\"name\":\"Bread\",\"quantity\":1,\"unit\":\"pcs\"}"));
		rejected_creation("/api/shopping-list-items", json("{\"name\":\"Bread\",\"quantity\":1,\"done\":false}"));
		rejected_creation("/api/shopping-list-items", json("{\"name\":\"Bread\",\"unit\":\"pcs\",\"done\":false}"));
		finish_case();
	}
	if begin_case("native / inventory dates round-trip with their offset, sort and filter by instant") {
		setup();
		let expires_at = j_first(json("[\"2026-12-10T22:00:00Z\",\"2026-12-11T00:30:00+03:00\",\"2026-12-10T21:15:00-03:00\"]"));
		while expires_at {
			let item = create(
				"/api/inventory-items",
				add(json("{\"name\":\"Cherries\",\"quantity\":3,\"unit\":\"kg\"}"), "expires_at", expires_at)
			);
			expect(item, "expires_at", expires_at);
			expires_at = j_next(expires_at);
		}
		let ordered = get("/api/inventory-items?sort=expires_at");
		equal(project_values(ordered, "id"), json("[2,1,3]"));
		has(get("/api/inventory-items?expires_at=2026-12-10T21:30:00Z"), json("[{\"id\":2}]"));
		api("GET", "/api/inventory-items?expires_at=tomorrow", 0, 400);
		finish_case();
	}
	return 0;
}
