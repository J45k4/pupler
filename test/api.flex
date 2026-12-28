import "support/server.flex";

fn add_purchase(receipt, product, values) {
	add(values, "receipt_id", j_get(receipt, "id"));
	add(values, "product_id", j_get(product, "id"));
	return create("/api/receipt-items", values);
}

fn run_api() {
	if begin_case("api / creates, updates, lists, and deletes groups") {
		seeded(1);
		let created = create("/api/groups", obj("name", j_text(" Grocery ")));
		expect(created, "name", j_text("Grocery"));
		api("POST", "/api/groups", obj("name", j_text("grocery")), 409);
		let listed = get("/api/groups?name=GROCERY");
		count_is(listed, 1);
		expect(listed, "0.id", j_get(created, "id"));
		let updated = patch(path_id("/api/groups", created), obj("name", j_text("My Business")));
		expect(updated, "name", j_text("My Business"));
		remove(path_id("/api/groups", created));
		api("GET", path_id("/api/groups", created), 0, 404);
		finish_case();
	}
	if begin_case("api / creates, updates, lists, and deletes users") {
		seeded(1);
		let created = create(
			"/api/users",
			json(h_cat(
				"{\"name\":\" Alice \",\"username\":\" alice \",\"email\":\" alice@example.com \",",
				"\"password_hash\":\" hashed-password \",\"is_admin\":true}"
			))
		);
		expect(created, "name", j_text("Alice"));
		expect(created, "username", j_text("alice"));
		expect(created, "email", j_text("alice@example.com"));
		expect(created, "is_admin", j_boolean(1));
		expect(created, "password_hash", 0);
		let listed = get("/api/users?username=alice");
		count_is(listed, 1);
		expect(listed, "0.id", j_get(created, "id"));
		expect(listed, "0.is_admin", j_boolean(1));
		expect(listed, "0.password_hash", 0);
		let updated = patch(
			path_id("/api/users", created),
			json("{\"email\":null,\"password_hash\":\"replacement-hash\",\"is_admin\":false}")
		);
		expect(updated, "email", j_nothing());
		expect(updated, "is_admin", j_boolean(0));
		expect(updated, "password_hash", 0);
		remove(path_id("/api/users", created));
		api("GET", path_id("/api/users", created), 0, 404);
		finish_case();
	}
	if begin_case("api / creates a user with a one-character password") {
		seeded(1);
		create("/api/users", json("{\"name\":\"Short password\",\"username\":\"short-password\",\"password\":\"x\"}"));
		api("POST", "/api/auth/login", json("{\"username\":\"short-password\",\"password\":\"x\"}"), 200);
		finish_case();
	}
	if begin_case("api / authenticates users with server-managed cookie sessions") {
		seeded(1);
		let created = create(
			"/api/users",
			json("{\"name\":\"Alice\",\"username\":\"alice\",\"password\":\"correct horse battery staple\"}")
		);
		api("POST", "/api/auth/login", json("{\"username\":\"alice\",\"password\":\"wrong\"}"), 401);
		let login_response = request(
			"POST",
			"/api/auth/login",
			json("{\"username\":\"alice\",\"password\":\"correct horse battery staple\"}"),
			0
		);
		require_status(login_response, 200);
		let set_cookie = j_text(header_of(login_response, "set-cookie"));
		contains_value(set_cookie, j_text("pupler_flex_session="), 1);
		contains_value(set_cookie, j_text("HttpOnly"), 1);
		contains_value(set_cookie, j_text("SameSite=Strict"), 1);
		let login_body = response_body(login_response);
		expect(login_body, "user.id", j_get(created, "id"));
		expect(login_body, "user.username", j_text("alice"));
		expect(login_body, "user.password_hash", 0);
		let session_cookie = session_of(login_response);
		let session_body = http("GET", "/api/auth/session", 0, cookie_header(session_cookie), 200);
		expect(session_body, "user.id", j_get(created, "id"));
		http(
			"POST", "/api/auth/password",
			json("{\"current_password\":\"wrong\",\"new_password\":\"new correct horse battery staple\"}"),
			cookie_header(session_cookie), 401
		);
		http(
			"POST", "/api/auth/password",
			json("{\"current_password\":\"correct horse battery staple\",\"new_password\":\"new correct horse battery staple\"}"),
			cookie_header(session_cookie), 204
		);
		api("POST", "/api/auth/login", json("{\"username\":\"alice\",\"password\":\"correct horse battery staple\"}"), 401);
		api("POST", "/api/auth/login", json("{\"username\":\"alice\",\"password\":\"new correct horse battery staple\"}"), 200);
		let logout_response = request("POST", "/api/auth/logout", 0, cookie_header(session_cookie));
		require_status(logout_response, 204);
		contains_value(j_text(header_of(logout_response, "set-cookie")), j_text("Max-Age=0"), 1);
		http("GET", "/api/auth/session", 0, cookie_header(session_cookie), 401);
		finish_case();
	}
	if begin_case("api / tracks time projects, timers, entries, and report totals") {
		seeded(1);
		let user = create("/api/users", json("{\"name\":\"Alice\",\"email\":\"alice@example.com\"}"));
		let client = create("/api/clients", json("{\"name\":\"OpenAI\",\"color\":\"#6f5aa8\",\"archived_at\":null}"));
		expect(client, "name", j_text("OpenAI"));
		let project = create(
			"/api/projects",
			add(json("{\"name\":\"Pupler\",\"color\":\"#2d7c6f\",\"archived_at\":null}"), "client_id", j_get(client, "id"))
		);
		expect(project, "name", j_text("Pupler"));
		expect(project, "client_id", j_get(client, "id"));
		expect(project, "client.name", j_text("OpenAI"));
		let manual_entry_fields = json(
			"{\"description\":\"Planning\",\"started_at\":\"2026-05-26T08:00:00.000Z\",\"ended_at\":\"2026-05-26T09:30:00.000Z\"}"
		);
		add(manual_entry_fields, "user_id", j_get(user, "id"));
		add(manual_entry_fields, "project_id", j_get(project, "id"));
		let manual_entry = create("/api/time-entries", manual_entry_fields);
		expect(manual_entry, "user", add(json("{\"name\":\"Alice\",\"email\":\"alice@example.com\"}"), "id", j_get(user, "id")));
		expect(manual_entry, "project.name", j_text("Pupler"));
		api(
			"POST", "/api/time-entries",
			add(
				json("{\"started_at\":\"2026-05-26T10:00:00.000Z\",\"ended_at\":\"2026-05-26T09:00:00.000Z\"}"),
				"project_id", j_get(project, "id")
			),
			400
		);
		let first_running_fields = json("{\"description\":\"Build\",\"started_at\":\"2026-05-26T10:00:00.000Z\"}");
		add(first_running_fields, "user_id", j_get(user, "id"));
		add(first_running_fields, "project_id", j_get(project, "id"));
		let first_running = create("/api/time-entries/start", first_running_fields);
		expect(first_running, "ended_at", j_nothing());
		let second_running_fields = json("{\"description\":\"Review\",\"started_at\":\"2026-05-26T11:00:00.000Z\"}");
		add(second_running_fields, "user_id", j_get(user, "id"));
		add(second_running_fields, "project_id", j_get(project, "id"));
		let second_running = create("/api/time-entries/start", second_running_fields);
		expect(second_running, "ended_at", j_nothing());
		let first_entry = get(path_id("/api/time-entries", first_running));
		expect(first_entry, "ended_at", j_text("2026-05-26T11:00:00.000Z"));
		let stopped = api(
			"POST", indexed("/api/time-entries", second_running, "/stop"),
			obj("ended_at", j_text("2026-05-26T12:00:00.000Z")), 200
		);
		expect(stopped, "ended_at", j_text("2026-05-26T12:00:00.000Z"));
		api("POST", indexed("/api/time-entries", second_running, "/stop"), j_object(), 400);
		let report = get("/api/time-report?from=2026-05-26T00:00:00.000Z&to=2026-05-27T00:00:00.000Z");
		expect(report, "total_seconds", j_number(12600));
		count_is(j_get(report, "project_totals"), 1);
		expect(report, "project_totals.0.project_id", j_get(project, "id"));
		expect(report, "project_totals.0.client_id", j_get(client, "id"));
		expect(report, "project_totals.0.entry_count", j_number(3));
		count_is(j_get(report, "client_totals"), 1);
		expect(report, "client_totals.0.client_id", j_get(client, "id"));
		expect(report, "client_totals.0.client_name", j_text("OpenAI"));
		expect(report, "client_totals.0.project_count", j_number(1));
		expect(report, "client_totals.0.entry_count", j_number(3));
		let user_report = get(h_cat3(
			"/api/time-report?user_id=", ref_id(user),
			"&from=2026-05-26T00:00:00.000Z&to=2026-05-27T00:00:00.000Z"
		));
		expect(user_report, "total_seconds", j_number(12600));
		finish_case();
	}
	if begin_case("api / merges projects by moving time entries and archiving the source") {
		seeded(1);
		let keeper = create("/api/projects", json("{\"name\":\"puppybot\",\"color\":\"#2d7c6f\",\"archived_at\":null}"));
		let duplicate = create("/api/projects", json("{\"name\":\"puppybot\",\"color\":\"#6f5aa8\",\"archived_at\":null}"));
		create(
			"/api/time-entries",
			add(
				json("{\"started_at\":\"2026-05-26T08:00:00.000Z\",\"ended_at\":\"2026-05-26T09:00:00.000Z\"}"),
				"project_id", j_get(keeper, "id")
			)
		);
		let duplicate_entry = create(
			"/api/time-entries",
			add(
				json("{\"started_at\":\"2026-05-26T09:00:00.000Z\",\"ended_at\":\"2026-05-26T10:00:00.000Z\"}"),
				"project_id", j_get(duplicate, "id")
			)
		);
		api("POST", indexed("/api/projects", keeper, "/merge"), obj("source_id", j_get(keeper, "id")), 400);
		let merged = api("POST", indexed("/api/projects", keeper, "/merge"), obj("source_id", j_get(duplicate, "id")), 200);
		expect(merged, "target.id", j_get(keeper, "id"));
		expect(merged, "source.id", j_get(duplicate, "id"));
		expect(merged, "moved_time_entry_count", j_number(1));
		expect(merged, "source_deleted", j_boolean(0));
		expect(merged, "source_archived", j_boolean(1));
		different(at(merged, "source.archived_at"), j_nothing());
		let moved_entry = get(path_id("/api/time-entries", duplicate_entry));
		expect(moved_entry, "project_id", j_get(keeper, "id"));
		expect(moved_entry, "project.name", j_text("puppybot"));
		let source = get(path_id("/api/projects", duplicate));
		different(j_get(source, "archived_at"), j_nothing());
		finish_case();
	}
	if begin_case("api / reports unlabeled tracked time as a no-project bucket") {
		seeded(1);
		let project = create("/api/projects", json("{\"name\":\"Admin\",\"color\":\"#2d7c6f\",\"archived_at\":null}"));
		create("/api/time-entries/start", obj("started_at", j_text("2026-05-26T08:00:00.000Z")));
		create(
			"/api/time-entries",
			add(
				json("{\"description\":\"Planning\",\"started_at\":\"2026-05-26T08:30:00.000Z\",\"ended_at\":\"2026-05-26T09:00:00.000Z\"}"),
				"project_id", j_get(project, "id")
			)
		);
		let report = get("/api/time-report?from=2026-05-26T08:00:00.000Z&to=2026-05-26T09:00:00.000Z");
		expect(report, "total_seconds", j_number(5400));
		matches(
			report, "project_totals",
			two(
				json("{\"project_id\":null,\"project_name\":\"No project\",\"total_seconds\":3600,\"entry_count\":1}"),
				add(json("{\"project_name\":\"Admin\",\"total_seconds\":1800,\"entry_count\":1}"), "project_id", j_get(project, "id"))
			)
		);
		matches(
			report, "client_totals",
			two(
				json("{\"client_id\":null,\"client_name\":\"No project\",\"total_seconds\":3600,\"entry_count\":1,\"project_count\":0}"),
				json("{\"client_id\":null,\"client_name\":\"No client\",\"total_seconds\":1800,\"entry_count\":1,\"project_count\":1}")
			)
		);
		finish_case();
	}
	if begin_case("api / keeps running timers separate by user") {
		seeded(1);
		let first_user = create("/api/users", obj("name", j_text("Alice")));
		let second_user = create("/api/users", obj("name", j_text("Bob")));
		let project = create("/api/projects", json("{\"name\":\"Pupler\",\"color\":\"#2d7c6f\",\"archived_at\":null}"));
		let first_entry = create(
			"/api/time-entries/start",
			add(
				pair("started_at", j_text("2026-05-26T10:00:00.000Z"), "user_id", j_get(first_user, "id")),
				"project_id", j_get(project, "id")
			)
		);
		create(
			"/api/time-entries/start",
			add(
				pair("started_at", j_text("2026-05-26T11:00:00.000Z"), "user_id", j_get(second_user, "id")),
				"project_id", j_get(project, "id")
			)
		);
		let reloaded_first_entry = get(path_id("/api/time-entries", first_entry));
		expect(reloaded_first_entry, "ended_at", j_nothing());
		finish_case();
	}
	if begin_case("api / starts timers without a project but requires one before stopping") {
		seeded(1);
		let project = create("/api/projects", json("{\"name\":\"Assigned later\",\"color\":\"#2d7c6f\",\"archived_at\":null}"));
		let running = create("/api/time-entries/start", json("{\"description\":\"Triage\",\"started_at\":\"2026-05-26T13:00:00.000Z\"}"));
		expect(running, "project_id", j_nothing());
		expect(running, "project", j_nothing());
		api("POST", indexed("/api/time-entries", running, "/stop"), obj("ended_at", j_text("2026-05-26T14:00:00.000Z")), 400);
		let assigned = patch(path_id("/api/time-entries", running), obj("project_id", j_get(project, "id")));
		expect(assigned, "project_id", j_get(project, "id"));
		let stopped = api(
			"POST", indexed("/api/time-entries", running, "/stop"),
			obj("ended_at", j_text("2026-05-26T14:00:00.000Z")), 200
		);
		expect(stopped, "ended_at", j_text("2026-05-26T14:00:00.000Z"));
		finish_case();
	}
	if begin_case("api / groups receipts and clears receipt links when a group is deleted") {
		seeded(1);
		let group = create("/api/groups", obj("name", j_text("Grocery")));
		let receipt = create(
			"/api/receipts",
			add(
				json("{\"store_name\":\"Prisma\",\"purchased_at\":\"2026-04-13T12:00:00.000Z\",\"currency\":\"EUR\",\"total_amount\":5.4}"),
				"group_id", j_get(group, "id")
			)
		);
		expect(receipt, "group_id", j_get(group, "id"));
		expect(receipt, "group", pair("id", j_get(group, "id"), "name", j_text("Grocery")));
		let filtered = get(m_cat("/api/receipts?group_id=", ref_id(group)));
		count_is(filtered, 1);
		expect(filtered, "0.id", j_get(receipt, "id"));
		let ungrouped_response = get("/api/receipts?group_id=null");
		count_is(ungrouped_response, 0);
		api(
			"POST", "/api/receipts",
			json(
				"{\"group_id\":9999,\"store_name\":\"Missing\",\"purchased_at\":\"2026-04-13T12:00:00.000Z\",\"currency\":\"EUR\",\"total_amount\":null}"
			),
			400
		);
		let cleared = patch(path_id("/api/receipts", receipt), obj("group_id", j_nothing()));
		expect(cleared, "group_id", j_nothing());
		expect(cleared, "group", j_nothing());
		patch(path_id("/api/receipts", receipt), obj("group_id", j_get(group, "id")));
		remove(path_id("/api/groups", group));
		let refreshed = get(path_id("/api/receipts", receipt));
		expect(refreshed, "group_id", j_nothing());
		expect(refreshed, "group", j_nothing());
		finish_case();
	}
	if begin_case("api / creates and looks up a product by barcode") {
		seeded(1);
		let created = create(
			"/api/products",
			json("{\"name\":\"Milk\",\"category\":\"food\",\"barcode\":\"6414893400012\",\"default_unit\":\"pcs\",\"is_perishable\":true}")
		);
		expect(created, "barcode", j_text("6414893400012"));
		expect(created, "is_perishable", j_boolean(1));
		let listed = get("/api/products?barcode=6414893400012");
		count_is(listed, 1);
		expect(listed, "0.id", j_get(created, "id"));
		finish_case();
	}
	if begin_case("api / looks up a product by name case-insensitively") {
		seeded(1);
		let created = create(
			"/api/products",
			json("{\"name\":\"Greek Yogurt\",\"category\":\"food\",\"barcode\":\"741\",\"default_unit\":\"cup\",\"is_perishable\":true}")
		);
		let listed = get("/api/products?name=greek%20yogurt");
		count_is(listed, 1);
		expect(listed, "0.id", j_get(created, "id"));
		finish_case();
	}
	if begin_case("api / looks up a product by partial name case-insensitively") {
		seeded(1);
		let created = create(
			"/api/products",
			json("{\"name\":\"Organic Greek Yogurt\",\"category\":\"food\",\"barcode\":\"743\",\"default_unit\":\"cup\",\"is_perishable\":true}")
		);
		let listed = get("/api/products?name_contains=greek");
		count_is(listed, 1);
		expect(listed, "0.id", j_get(created, "id"));
		finish_case();
	}
	if begin_case("api / summarizes product purchase and usage stats") {
		seeded(1);
		let milk = create(
			"/api/products",
			json("{\"name\":\"Milk\",\"category\":\"food\",\"barcode\":\"stats-milk\",\"default_unit\":\"l\",\"is_perishable\":true}")
		);
		let bread = create(
			"/api/products",
			json("{\"name\":\"Bread\",\"category\":\"food\",\"barcode\":\"stats-bread\",\"default_unit\":\"pcs\",\"is_perishable\":true}")
		);
		let receipt = create(
			"/api/receipts",
			json("{\"store_name\":\"Prisma\",\"purchased_at\":\"2026-04-13T12:00:00.000Z\",\"currency\":\"EUR\",\"total_amount\":5.4}")
		);
		let milk_line_fields = json("{\"quantity\":2,\"unit\":\"l\",\"unit_price\":1.2,\"line_total\":2.4}");
		add(milk_line_fields, "receipt_id", j_get(receipt, "id"));
		add(milk_line_fields, "product_id", j_get(milk, "id"));
		let milk_line = create("/api/receipt-items", milk_line_fields);
		let fields = json("{\"quantity\":1,\"unit\":\"l\",\"unit_price\":1.2,\"line_total\":1.2}");
		add(fields, "receipt_id", j_get(receipt, "id"));
		add(fields, "product_id", j_get(milk, "id"));
		create("/api/receipt-items", fields);
		create(
			"/api/inventory-items",
			stock_input(add(
				add(
					json("{\"name\":\"Milk carton\",\"quantity\":1.5,\"unit\":\"l\",\"consumed_at\":\"2026-04-14T12:00:00.000Z\"}"),
					"product_id", j_get(milk, "id")
				),
				"receipt_item_id", j_get(milk_line, "id")
			))
		);
		create(
			"/api/inventory-items",
			stock_input(add(
				add(json("{\"name\":\"Milk carton open\",\"quantity\":0.5,\"unit\":\"l\"}"), "product_id", j_get(milk, "id")),
				"receipt_item_id", j_get(milk_line, "id")
			))
		);
		let stats = get("/api/product-stats");
		let milk_stats = member_of(stats, "product_id", j_get(milk, "id"));
		has(
			milk_stats,
			add(
				json(h_cat(
					"{\"product_name\":\"Milk\",\"category\":\"food\",\"default_unit\":\"l\",\"bought_count\":2,",
					"\"total_cost_sort\":3.6,\"used_count\":1,\"used_sort_quantity\":1.5}"
				)),
				"product_id", j_get(milk, "id")
			)
		);
		expect(milk_stats, "bought_quantities", json("[{\"unit\":\"l\",\"quantity\":3}]"));
		expect(milk_stats, "total_costs", json("[{\"currency\":\"EUR\",\"total\":3.6}]"));
		expect(milk_stats, "used_quantities", json("[{\"unit\":\"l\",\"quantity\":1.5}]"));
		let bread_stats = member_of(stats, "product_id", j_get(bread, "id"));
		has(
			bread_stats,
			add(
				json("{\"bought_count\":0,\"total_cost_sort\":0,\"used_count\":0,\"used_sort_quantity\":0}"),
				"product_id", j_get(bread, "id")
			)
		);
		expect(bread_stats, "total_costs", j_array());
		expect(bread_stats, "used_quantities", j_array());
		finish_case();
	}
	if begin_case("api / creates and lists ingredients") {
		seeded(1);
		let created = create("/api/ingredients", json("{\"name\":\"Sausage\",\"default_unit\":\"pcs\"}"));
		expect(created, "name", j_text("Sausage"));
		expect(created, "default_unit", j_text("pcs"));
		let listed = get("/api/ingredients?name=sausage");
		count_is(listed, 1);
		expect(listed, "0.id", j_get(created, "id"));
		finish_case();
	}
	if begin_case("api / rejects deleting a referenced product") {
		seeded(1);
		let product = create(
			"/api/products",
			json("{\"name\":\"Bread\",\"category\":\"food\",\"barcode\":\"12345\",\"default_unit\":\"pcs\",\"is_perishable\":true}")
		);
		create(
			"/api/product-links",
			add(json("{\"label\":\"Store\",\"url\":\"https://example.com/bread\"}"), "product_id", j_get(product, "id"))
		);
		let body = api("DELETE", path_id("/api/products", product), 0, 409);
		contains_value(j_get(body, "error"), j_text("referenced"), 1);
		finish_case();
	}
	if begin_case("api / patches a product field and ingredient link") {
		seeded(1);
		let ingredient = create("/api/ingredients", json("{\"name\":\"Cheese\",\"default_unit\":\"g\"}"));
		let created = create(
			"/api/products",
			json("{\"name\":\"Cheese\",\"category\":\"food\",\"barcode\":\"98765\",\"default_unit\":\"pcs\",\"is_perishable\":true}")
		);
		let updated = patch(
			path_id("/api/products", created),
			pair("default_unit", j_text("g"), "ingredient_id", j_get(ingredient, "id"))
		);
		expect(updated, "default_unit", j_text("g"));
		expect(updated, "ingredient_id", j_get(ingredient, "id"));
		expect(updated, "ingredient.name", j_text("Cheese"));
		let cleared = patch(path_id("/api/products", created), obj("ingredient_id", j_nothing()));
		expect(cleared, "ingredient_id", j_nothing());
		expect(cleared, "ingredient", j_nothing());
		finish_case();
	}
	if begin_case("api / returns standalone and linked recipe ingredients in recipe detail responses") {
		seeded(1);
		let tomato_ingredient = create("/api/ingredients", json("{\"name\":\"Tomato\",\"default_unit\":\"pcs\"}"));
		let onion_ingredient = create("/api/ingredients", json("{\"name\":\"Onion\",\"default_unit\":\"pcs\"}"));
		let tomato_product = create(
			"/api/products",
			add(
				json("{\"name\":\"Cherry Tomato Pack\",\"category\":\"food\",\"barcode\":\"2001\",\"default_unit\":\"pcs\",\"is_perishable\":true}"),
				"ingredient_id", j_get(tomato_ingredient, "id")
			)
		);
		let onion_product = create(
			"/api/products",
			add(
				json("{\"name\":\"Yellow Onion Net\",\"category\":\"food\",\"barcode\":\"2002\",\"default_unit\":\"pcs\",\"is_perishable\":true}"),
				"ingredient_id", j_get(onion_ingredient, "id")
			)
		);
		let recipe = create(
			"/api/recipes",
			json(
				"{\"name\":\"Tomato salad\",\"description\":\"Fresh salad\",\"instructions\":\"Slice and season\",\"servings\":2,\"is_active\":true}"
			)
		);
		create(
			"/api/recipe-ingredients",
			add(
				json(h_cat(
					"{\"ingredient_id\":null,\"product_id\":null,\"name\":\"Sea salt\",\"quantity\":1,\"unit\":\"tsp\",",
					"\"is_optional\":false,\"notes\":\"to taste\"}"
				)),
				"recipe_id", j_get(recipe, "id")
			)
		);
		let ingredient_fields = json("{\"name\":\"Tomato\",\"quantity\":2,\"unit\":\"pcs\",\"is_optional\":false,\"notes\":\"quartered\"}");
		add(ingredient_fields, "recipe_id", j_get(recipe, "id"));
		add(ingredient_fields, "ingredient_id", j_get(tomato_ingredient, "id"));
		let ingredient = create("/api/recipe-ingredients", add(ingredient_fields, "product_id", j_get(tomato_product, "id")));
		let detail = get(path_id("/api/recipes", recipe));
		count_is(j_get(detail, "ingredients"), 2);
		matches(
			detail, "ingredients.0",
			json("{\"name\":\"Sea salt\",\"ingredient_id\":null,\"product_id\":null,\"quantity\":1,\"unit\":\"tsp\"}")
		);
		let expected = json(h_cat(
			"{\"name\":\"Tomato\",\"quantity\":2,\"unit\":\"pcs\",\"ingredient\":{\"name\":\"Tomato\",",
			"\"default_unit\":\"pcs\"},\"product\":{\"name\":\"Cherry Tomato Pack\",\"default_unit\":\"pcs\"}}"
		));
		add(expected, "ingredient_id", j_get(tomato_ingredient, "id"));
		add(expected, "product_id", j_get(tomato_product, "id"));
		matches(detail, "ingredients.1", expected);
		let fields = json("{\"name\":\"Red onion\",\"quantity\":1.5,\"unit\":\"pcs\",\"is_optional\":true,\"notes\":\"thinly sliced\"}");
		add(fields, "ingredient_id", j_get(onion_ingredient, "id"));
		add(fields, "product_id", j_get(onion_product, "id"));
		patch(path_id("/api/recipe-ingredients", ingredient), fields);
		let updated_detail = get(path_id("/api/recipes", recipe));
		count_is(j_get(updated_detail, "ingredients"), 2);
		matches(
			updated_detail, "ingredients.1",
			add(
				add(
					json(h_cat3(
						"{\"name\":\"Red onion\",\"quantity\":1.5,\"unit\":\"pcs\",\"is_optional\":true,\"notes\":\"thinly sliced\",",
						"\"ingredient\":{\"name\":\"Onion\",\"default_unit\":\"pcs\"},\"product\":{\"name\":\"Yellow Onion Net\",",
						"\"default_unit\":\"pcs\"}}"
					)),
					"ingredient_id", j_get(onion_ingredient, "id")
				),
				"product_id", j_get(onion_product, "id")
			)
		);
		let patched = patch(path_id("/api/recipes", recipe), obj("description", j_text("Updated salad")));
		count_is(j_get(patched, "ingredients"), 2);
		expect(patched, "ingredients.1.ingredient.name", j_text("Onion"));
		finish_case();
	}
	if begin_case("api / rejects mismatched recipe ingredient product and ingredient links") {
		seeded(1);
		let tomato_ingredient = create("/api/ingredients", json("{\"name\":\"Tomato\",\"default_unit\":\"pcs\"}"));
		let onion_ingredient = create("/api/ingredients", json("{\"name\":\"Onion\",\"default_unit\":\"pcs\"}"));
		let tomato_product = create(
			"/api/products",
			add(
				json("{\"name\":\"Plum Tomato Pack\",\"category\":\"food\",\"barcode\":\"2003\",\"default_unit\":\"pcs\",\"is_perishable\":true}"),
				"ingredient_id", j_get(tomato_ingredient, "id")
			)
		);
		let recipe = create(
			"/api/recipes",
			json("{\"name\":\"Tomato soup\",\"description\":null,\"instructions\":null,\"servings\":4,\"is_active\":true}")
		);
		let body_fields = json("{\"name\":\"Wrong link\",\"quantity\":1,\"unit\":\"pcs\",\"is_optional\":false,\"notes\":null}");
		add(body_fields, "recipe_id", j_get(recipe, "id"));
		add(body_fields, "ingredient_id", j_get(onion_ingredient, "id"));
		let body = api("POST", "/api/recipe-ingredients", add(body_fields, "product_id", j_get(tomato_product, "id")), 400);
		contains_value(j_get(body, "error"), j_text("different ingredient"), 1);
		finish_case();
	}
	if begin_case("api / creates and lists receipt items") {
		seeded(1);
		let product = create(
			"/api/products",
			json("{\"name\":\"Banana\",\"category\":\"food\",\"barcode\":\"444\",\"default_unit\":\"pcs\",\"is_perishable\":true}")
		);
		let receipt = create(
			"/api/receipts",
			json("{\"store_name\":\"Prisma\",\"purchased_at\":\"2026-04-13T12:00:00.000Z\",\"currency\":\"EUR\",\"total_amount\":5.4}")
		);
		let created_fields = json("{\"quantity\":6,\"unit\":\"pcs\",\"unit_price\":0.9,\"line_total\":5.4}");
		add(created_fields, "receipt_id", j_get(receipt, "id"));
		add(created_fields, "product_id", j_get(product, "id"));
		let created = create("/api/receipt-items", created_fields);
		expect(created, "receipt_id", j_get(receipt, "id"));
		let listed = get(m_cat("/api/receipt-items?receipt_id=", ref_id(receipt)));
		count_is(listed, 1);
		expect(listed, "0.id", j_get(created, "id"));
		expect(listed, "0.line_total", json("5.4"));
		finish_case();
	}
	if begin_case("api / summarizes spending by product category from receipt items") {
		seeded(1);
		let food_product = create(
			"/api/products",
			json("{\"name\":\"Milk\",\"category\":\"food\",\"barcode\":\"spend-1\",\"default_unit\":\"pcs\",\"is_perishable\":true}")
		);
		let household_product = create(
			"/api/products",
			json("{\"name\":\"Soap\",\"category\":\"household\",\"barcode\":\"spend-2\",\"default_unit\":\"pcs\",\"is_perishable\":false}")
		);
		let recent_receipt = create(
			"/api/receipts",
			json("{\"store_name\":\"Prisma\",\"purchased_at\":\"2026-04-13T12:00:00.000Z\",\"currency\":\"EUR\",\"total_amount\":10.5}")
		);
		let usd_receipt = create(
			"/api/receipts",
			json("{\"store_name\":\"Anomaly\",\"purchased_at\":\"2026-04-14T12:00:00.000Z\",\"currency\":\"USD\",\"total_amount\":5}")
		);
		let old_receipt = create(
			"/api/receipts",
			json("{\"store_name\":\"Old Store\",\"purchased_at\":\"2026-03-01T12:00:00.000Z\",\"currency\":\"EUR\",\"total_amount\":99}")
		);
		add_purchase(recent_receipt, food_product, json("{\"quantity\":2,\"unit\":\"pcs\",\"unit_price\":1.25,\"line_total\":null}"));
		add_purchase(recent_receipt, food_product, json("{\"quantity\":1,\"unit\":\"pcs\",\"unit_price\":2,\"line_total\":3}"));
		add_purchase(
			recent_receipt,
			household_product,
			json("{\"quantity\":1,\"unit\":\"pcs\",\"unit_price\":null,\"line_total\":null}")
		);
		add_purchase(usd_receipt, household_product, json("{\"quantity\":1,\"unit\":\"month\",\"unit_price\":null,\"line_total\":5}"));
		add_purchase(old_receipt, household_product, json("{\"quantity\":1,\"unit\":\"pcs\",\"unit_price\":99,\"line_total\":99}"));
		let breakdown = get("/api/spending?from=2026-04-01T00:00:00.000Z&to=2026-04-30T23:59:59.999Z");
		expect(breakdown, "item_count", j_number(4));
		expect(breakdown, "missing_total_count", j_number(1));
		expect(breakdown, "currency_totals", json("[{\"currency\":\"EUR\",\"total\":9.89}]"));
		expect(breakdown, "monthly_average_totals", json("[{\"currency\":\"EUR\",\"total\":16.72,\"day_count\":18}]"));
		expect(breakdown, "weekly_average_totals", json("[{\"currency\":\"EUR\",\"total\":3.84,\"day_count\":18}]"));
		expect(breakdown, "daily_average_totals", json("[{\"currency\":\"EUR\",\"total\":0.55,\"day_count\":18}]"));
		expect(breakdown, "current_month_totals", json("[{\"currency\":\"EUR\",\"total\":9.89}]"));
		count_is(j_get(breakdown, "categories"), 2);
		matches(
			breakdown, "categories.0",
			json("{\"category\":\"food\",\"currency\":\"EUR\",\"total\":5.5,\"item_count\":2,\"missing_total_count\":0}")
		);
		count_is(at(breakdown, "categories.0.items"), 2);
		matches(
			breakdown, "categories.0.items.0",
			add(json("{\"product_name\":\"Milk\",\"store_name\":\"Prisma\",\"amount\":2.5}"), "receipt_id", j_get(recent_receipt, "id"))
		);
		matches(
			breakdown, "categories.1",
			json("{\"category\":\"household\",\"currency\":\"EUR\",\"total\":4.39,\"item_count\":2,\"missing_total_count\":1}")
		);
		count_is(at(breakdown, "categories.1.items"), 2);
		has(member_of(at(breakdown, "categories.1.items"), "amount", j_nothing()), json("{\"product_name\":\"Soap\",\"amount\":null}"));
		has(
			member_of(at(breakdown, "categories.1.items"), "receipt_id", j_get(usd_receipt, "id")),
			json("{\"product_name\":\"Soap\",\"amount\":4.39}")
		);
		let all_time_breakdown = get("/api/spending?range=all&to=2026-04-30T23:59:59.999Z");
		matches(
			all_time_breakdown, "period",
			json("{\"from\":null,\"to\":\"2026-04-30T23:59:59.999Z\",\"days\":null,\"range\":\"all\"}")
		);
		expect(all_time_breakdown, "item_count", j_number(5));
		expect(all_time_breakdown, "currency_totals", json("[{\"currency\":\"EUR\",\"total\":108.89}]"));
		expect(all_time_breakdown, "monthly_average_totals", json("[{\"currency\":\"EUR\",\"total\":54.34,\"day_count\":61}]"));
		expect(all_time_breakdown, "weekly_average_totals", json("[{\"currency\":\"EUR\",\"total\":12.5,\"day_count\":61}]"));
		expect(all_time_breakdown, "daily_average_totals", json("[{\"currency\":\"EUR\",\"total\":1.79,\"day_count\":61}]"));
		expect(all_time_breakdown, "current_month_totals", json("[{\"currency\":\"EUR\",\"total\":9.89}]"));
		api("GET", "/api/spending?range=all&days=30", 0, 400);
		finish_case();
	}
	if begin_case("api / updates receipt items, validates references, and unlinks inventory on delete") {
		seeded(1);
		let product = create(
			"/api/products",
			json("{\"name\":\"Banana\",\"category\":\"food\",\"barcode\":\"4441\",\"default_unit\":\"pcs\",\"is_perishable\":true}")
		);
		let replacement_product = create(
			"/api/products",
			json("{\"name\":\"Plantain\",\"category\":\"food\",\"barcode\":\"4442\",\"default_unit\":\"pcs\",\"is_perishable\":true}")
		);
		let receipt = create(
			"/api/receipts",
			json("{\"store_name\":\"Prisma\",\"purchased_at\":\"2026-04-13T12:00:00.000Z\",\"currency\":\"EUR\",\"total_amount\":5.4}")
		);
		let item_fields = json("{\"quantity\":6,\"unit\":\"pcs\",\"unit_price\":0.9,\"line_total\":5.4}");
		add(item_fields, "receipt_id", j_get(receipt, "id"));
		add(item_fields, "product_id", j_get(product, "id"));
		let item = create("/api/receipt-items", item_fields);
		let inventory_item_fields = json("{\"name\":\"Banana stash\",\"quantity\":6,\"unit\":\"pcs\"}");
		add(inventory_item_fields, "product_id", j_get(product, "id"));
		add(inventory_item_fields, "receipt_item_id", j_get(item, "id"));
		let inventory_item = create("/api/inventory-items", stock_input(inventory_item_fields));
		let patched = patch(
			path_id("/api/receipt-items", item),
			add(json("{\"quantity\":3,\"line_total\":2.7}"), "product_id", j_get(replacement_product, "id"))
		);
		expect(patched, "product_id", j_get(replacement_product, "id"));
		expect(patched, "quantity", j_number(3));
		expect(patched, "line_total", json("2.7"));
		let invalid_patch_response = api("PATCH", path_id("/api/receipt-items", item), obj("product_id", j_number(999999)), 400);
		contains_value(j_get(invalid_patch_response, "error"), j_text("missing product"), 1);
		remove(path_id("/api/receipt-items", item));
		let refreshed_inventory_response = get(path_id("/api/inventory-items", inventory_item));
		expect(refreshed_inventory_response, "receipt_item_id", j_nothing());
		finish_case();
	}
	if begin_case("api / deletes receipts with their items and unlinks inventory references") {
		seeded(1);
		let product = create(
			"/api/products",
			json("{\"name\":\"Milk\",\"category\":\"food\",\"barcode\":\"4450\",\"default_unit\":\"pcs\",\"is_perishable\":true}")
		);
		let receipt = create(
			"/api/receipts",
			json("{\"store_name\":\"Prisma\",\"purchased_at\":\"2026-04-13T12:00:00.000Z\",\"currency\":\"EUR\",\"total_amount\":5.4}")
		);
		let item_fields = json("{\"quantity\":2,\"unit\":\"pcs\",\"unit_price\":2.7,\"line_total\":5.4}");
		add(item_fields, "receipt_id", j_get(receipt, "id"));
		add(item_fields, "product_id", j_get(product, "id"));
		let item = create("/api/receipt-items", item_fields);
		let inventory_item_fields = json("{\"name\":\"Milk carton\",\"quantity\":1,\"unit\":\"pcs\"}");
		add(inventory_item_fields, "product_id", j_get(product, "id"));
		add(inventory_item_fields, "receipt_item_id", j_get(item, "id"));
		let inventory_item = create("/api/inventory-items", stock_input(inventory_item_fields));
		remove(path_id("/api/receipts", receipt));
		api("GET", path_id("/api/receipts", receipt), 0, 404);
		api("GET", path_id("/api/receipt-items", item), 0, 404);
		let refreshed_inventory_response = get(path_id("/api/inventory-items", inventory_item));
		expect(refreshed_inventory_response, "receipt_item_id", j_nothing());
		finish_case();
	}
	if begin_case("api / creates nested inventory containers") {
		seeded(1);
		let parent = create(
			"/api/inventory-containers",
			json("{\"name\":\"Room X\",\"parent_container_id\":null,\"notes\":\"Kitchen\"}")
		);
		expect(parent, "name", j_text("Room X"));
		let child = create(
			"/api/inventory-containers",
			add(json("{\"name\":\"Closet B\",\"notes\":null}"), "parent_container_id", j_get(parent, "id"))
		);
		expect(child, "parent_container_id", j_get(parent, "id"));
		let listed = get(m_cat("/api/inventory-containers?parent_container_id=", ref_id(parent)));
		count_is(listed, 1);
		expect(listed, "0.id", j_get(child, "id"));
		finish_case();
	}
	if begin_case("api / rejects moving a container into its own descendant") {
		seeded(1);
		let parent = create("/api/inventory-containers", json("{\"name\":\"Room X\",\"parent_container_id\":null,\"notes\":null}"));
		let child = create(
			"/api/inventory-containers",
			add(json("{\"name\":\"Closet B\",\"notes\":null}"), "parent_container_id", j_get(parent, "id"))
		);
		let body = api("PATCH", path_id("/api/inventory-containers", parent), obj("parent_container_id", j_get(child, "id")), 400);
		contains_value(j_get(body, "error"), j_text("cycle"), 1);
		finish_case();
	}
	if begin_case("api / unassigns inventory items and child containers when deleting a container") {
		seeded(1);
		let product = create(
			"/api/products",
			json("{\"name\":\"Pasta\",\"category\":\"food\",\"barcode\":\"666\",\"default_unit\":\"bag\",\"is_perishable\":false}")
		);
		let parent = create("/api/inventory-containers", json("{\"name\":\"Pantry\",\"parent_container_id\":null,\"notes\":null}"));
		let child = create(
			"/api/inventory-containers",
			add(json("{\"name\":\"Shelf A\",\"notes\":null}"), "parent_container_id", j_get(parent, "id"))
		);
		let item_fields = json("{\"name\":\"Oats\",\"quantity\":2,\"unit\":\"bag\",\"notes\":\"Dry storage\"}");
		add(item_fields, "product_id", j_get(product, "id"));
		add(item_fields, "container_id", j_get(parent, "id"));
		let item = create("/api/inventory-items", stock_input(item_fields));
		expect(item, "container_id", j_get(parent, "id"));
		let filtered = get(m_cat("/api/inventory-items?container_id=", ref_id(parent)));
		count_is(filtered, 1);
		expect(filtered, "0.id", j_get(item, "id"));
		remove(path_id("/api/inventory-containers", parent));
		let updated_item = get(path_id("/api/inventory-items", item));
		expect(updated_item, "container_id", j_nothing());
		let updated_child = get(path_id("/api/inventory-containers", child));
		expect(updated_child, "parent_container_id", j_nothing());
		finish_case();
	}
	if begin_case("api / creates inventory items with standalone and linked references and rejects mismatches") {
		seeded(1);
		let sausage_ingredient = create("/api/ingredients", json("{\"name\":\"Sausage\",\"default_unit\":\"pcs\"}"));
		let cheese_ingredient = create("/api/ingredients", json("{\"name\":\"Cheese\",\"default_unit\":\"pcs\"}"));
		let product = create(
			"/api/products",
			add(
				json(
					"{\"name\":\"Atria Grillimakkara\",\"category\":\"food\",\"barcode\":\"33331\",\"default_unit\":\"pcs\",\"is_perishable\":true}"
				),
				"ingredient_id", j_get(sausage_ingredient, "id")
			)
		);
		create(
			"/api/inventory-items",
			stock_input(json("{\"name\":\"Light bulb\",\"quantity\":2,\"unit\":\"pcs\",\"notes\":\"Hall closet\"}"))
		);
		let linked_fields = json("{\"name\":\"Frozen sausage\",\"quantity\":4,\"unit\":\"pcs\"}");
		add(linked_fields, "ingredient_id", j_get(sausage_ingredient, "id"));
		add(linked_fields, "product_id", j_get(product, "id"));
		let linked = create("/api/inventory-items", stock_input(linked_fields));
		expect(linked, "ingredient.name", j_text("Sausage"));
		expect(linked, "product.name", j_text("Atria Grillimakkara"));
		let fields = json("{\"name\":\"Wrong sausage\",\"quantity\":1,\"unit\":\"pcs\"}");
		add(fields, "ingredient_id", j_get(cheese_ingredient, "id"));
		add(fields, "product_id", j_get(product, "id"));
		api("POST", "/api/inventory-items", stock_input(fields), 400);
		finish_case();
	}
	if begin_case("api / creates shoppinglist items in the default shopping list") {
		seeded(1);
		let created_item = create(
			"/api/shopping-list-items",
			json(h_cat(
				"{\"name\":\"Light bulb\",\"ingredient_id\":null,\"product_id\":null,\"quantity\":6,\"unit\":\"pcs\",",
				"\"done\":false,\"source_recipe_id\":null,\"notes\":\"for breakfast\"}"
			))
		);
		expect(created_item, "name", j_text("Light bulb"));
		expect(created_item, "shopping_list_id", j_number(1));
		expect(created_item, "done", j_boolean(0));
		let items = get("/api/shopping-list-items");
		count_is(items, 1);
		expect(items, "0.notes", j_text("for breakfast"));
		finish_case();
	}
	if begin_case("api / shares a shopping list with viewer and editor roles") {
		seeded(1);
		let password = "shopping-share-password";
		let alice = new_account("shopping-alice", password, 0);
		let alice_auth = cookie_header(text_at(alice, "cookie"));
		let bob = new_account("shopping-bob", password, 0);
		let bob_auth = cookie_header(text_at(bob, "cookie"));
		let carol = new_account("shopping-carol", password, 0);
		let carol_auth = cookie_header(text_at(carol, "cookie"));
		let list = http("POST", "/api/shopping-lists", obj("name", j_text("Hardware")), alice_auth, 201);
		let list_path = path_id("/api/shopping-lists", list);
		equal(http("GET", "/api/shopping-lists", 0, bob_auth, 200), j_array());
		http("GET", list_path, 0, carol_auth, 404);
		let candidates = http("GET", m_cat(list_path, "/members"), 0, alice_auth, 200);
		expect(candidates, "list_id", j_get(list, "id"));
		includes_row(
			j_get(candidates, "users"),
			add(json("{\"name\":\"shopping-bob\",\"username\":\"shopping-bob\"}"), "id", j_get(bob, "id"))
		);
		includes_row(
			j_get(candidates, "users"),
			add(json("{\"name\":\"shopping-carol\",\"username\":\"shopping-carol\"}"), "id", j_get(carol, "id"))
		);
		check(!member_of(j_get(candidates, "users"), "id", j_get(alice, "id")), "Unexpected membership");
		http("GET", m_cat(list_path, "/members"), 0, carol_auth, 404);
		http("POST", m_cat(list_path, "/members"), json("{\"username\":\"shopping-bob\",\"role\":\"wrong\"}"), alice_auth, 400);
		http("POST", m_cat(list_path, "/members"), json("{\"username\":\"shopping-bob\",\"role\":\"viewer\"}"), alice_auth, 201);
		http("POST", m_cat(list_path, "/members"), json("{\"username\":\"shopping-bob\",\"role\":\"viewer\"}"), alice_auth, 409);
		http("GET", m_cat(list_path, "/members"), 0, bob_auth, 403);
		check(
			!member_of(j_get(http("GET", m_cat(list_path, "/members"), 0, alice_auth, 200), "users"), "id", j_get(bob, "id")),
			"Unexpected membership"
		);
		expect(http("GET", "/api/shopping-lists", 0, bob_auth, 200), "0.role", j_text("viewer"));
		let item = http(
			"POST", "/api/shopping-list-items",
			add(json("{\"name\":\"Hammer\",\"quantity\":1,\"unit\":\"pcs\",\"done\":false}"), "shopping_list_id", j_get(list, "id")),
			alice_auth, 201
		);
		count_is(http("GET", m_cat("/api/shopping-list-items?shopping_list_id=", ref_id(list)), 0, bob_auth, 200), 1);
		http("GET", path_id("/api/shopping-list-items", item), 0, bob_auth, 200);
		http("PATCH", path_id("/api/shopping-list-items", item), obj("done", j_boolean(1)), bob_auth, 403);
		http("PUT", path_id("/api/shopping-list-items", item), obj("name", j_text("Changed")), bob_auth, 403);
		http("DELETE", path_id("/api/shopping-list-items", item), 0, bob_auth, 403);
		http(
			"POST", "/api/shopping-list-items",
			add(json("{\"name\":\"Nails\",\"quantity\":1,\"unit\":\"pcs\",\"done\":false}"), "shopping_list_id", j_get(list, "id")),
			bob_auth, 403
		);
		http("PATCH", list_path, obj("name", j_text("Changed")), bob_auth, 403);
		expect(list, "hidden", j_boolean(0));
		http("PATCH", list_path, obj("hidden", j_boolean(1)), carol_auth, 404);
		http("PATCH", list_path, obj("hidden", j_boolean(1)), cookie_header("pupler_flex_session=invalid"), 401);
		let hidden = j_first(json("[\"true\",1,null]"));
		while hidden {
			http("PATCH", list_path, obj("hidden", hidden), bob_auth, 400);
			hidden = j_next(hidden);
		}
		http("PATCH", list_path, j_object(), bob_auth, 400);
		http("PATCH", list_path, pair("hidden", j_boolean(1), "user_id", j_get(alice, "id")), bob_auth, 400);
		http("PATCH", list_path, json("{\"hidden\":true,\"name\":\"Changed\"}"), bob_auth, 403);
		expect(http("GET", list_path, 0, bob_auth, 200), "hidden", j_boolean(0));
		let hidden_response = http("PATCH", list_path, obj("hidden", j_boolean(1)), bob_auth, 200);
		expect(hidden_response, "hidden", j_boolean(1));
		matches(
			http("GET", "/api/shopping-lists", 0, bob_auth, 200), "0",
			add(json("{\"hidden\":true,\"role\":\"viewer\"}"), "id", j_get(list, "id"))
		);
		expect(http("GET", "/api/shopping-lists", 0, alice_auth, 200), "0.hidden", j_boolean(0));
		expect(http("GET", list_path, 0, bob_auth, 200), "hidden", j_boolean(1));
		expect(http("GET", path_id("/api/shopping-list-items", item), 0, bob_auth, 200), "name", j_text("Hammer"));
		http("PATCH", list_path, obj("hidden", j_boolean(1)), bob_auth, 200);
		let restored_response = http("PATCH", list_path, obj("hidden", j_boolean(0)), bob_auth, 200);
		expect(restored_response, "hidden", j_boolean(0));
		expect(http("GET", "/api/shopping-lists", 0, bob_auth, 200), "0.hidden", j_boolean(0));
		http("PATCH", list_path, json("{\"hidden\":true,\"name\":\"Renamed hardware\"}"), alice_auth, 200);
		has(http("GET", list_path, 0, alice_auth, 200), json("{\"name\":\"Renamed hardware\",\"hidden\":true}"));
		has(http("GET", list_path, 0, bob_auth, 200), json("{\"name\":\"Renamed hardware\",\"hidden\":false}"));
		http("GET", path_id("/api/shopping-list-items", item), 0, carol_auth, 404);
		http("GET", m_cat("/api/shopping-list-items?shopping_list_id=", ref_id(list)), 0, carol_auth, 200);
		equal(http("GET", m_cat("/api/shopping-list-items?shopping_list_id=", ref_id(list)), 0, carol_auth, 200), j_array());
		http("POST", m_cat(list_path, "/members"), json("{\"username\":\"shopping-carol\",\"role\":\"viewer\"}"), bob_auth, 403);
		http("PATCH", h_cat3(list_path, "/members/", ref_id(alice)), obj("role", j_text("viewer")), bob_auth, 403);
		http("DELETE", h_cat3(list_path, "/members/", ref_id(alice)), 0, bob_auth, 403);
		http("PATCH", h_cat3(list_path, "/members/", ref_id(bob)), obj("role", j_text("editor")), alice_auth, 200);
		http("PATCH", path_id("/api/shopping-list-items", item), obj("done", j_boolean(1)), bob_auth, 200);
		http("DELETE", h_cat3(list_path, "/members/", ref_id(alice)), 0, alice_auth, 400);
		http("DELETE", h_cat3(list_path, "/members/", ref_id(bob)), 0, alice_auth, 204);
		http("GET", path_id("/api/shopping-list-items", item), 0, bob_auth, 404);
		http("GET", list_path, 0, bob_auth, 404);
		let removable = http("POST", "/api/shopping-lists", obj("name", j_text("Temporary")), alice_auth, 201);
		let removable_path = path_id("/api/shopping-lists", removable);
		let removable_item = http(
			"POST", "/api/shopping-list-items",
			add(json("{\"name\":\"Tape\",\"quantity\":1,\"unit\":\"pcs\",\"done\":false}"), "shopping_list_id", j_get(removable, "id")),
			alice_auth, 201
		);
		http("POST", m_cat(removable_path, "/members"), json("{\"username\":\"shopping-bob\",\"role\":\"viewer\"}"), alice_auth, 201);
		http("DELETE", removable_path, 0, bob_auth, 403);
		http("DELETE", removable_path, 0, carol_auth, 404);
		http("DELETE", removable_path, 0, alice_auth, 204);
		http("GET", removable_path, 0, alice_auth, 404);
		http("GET", removable_path, 0, bob_auth, 404);
		http("GET", path_id("/api/shopping-list-items", removable_item), 0, alice_auth, 404);
		http("GET", list_path, 0, alice_auth, 200);
		http("GET", list_path, 0, cookie_header("pupler_flex_session=invalid"), 401);
		http("GET", "/api/shopping-list-items", 0, cookie_header("pupler_flex_session=invalid"), 401);
		finish_case();
	}
	if begin_case("api / keeps todo cards private and enforces sharing roles and personal visibility") {
		seeded(1);
		let password = "todo-share-password";
		let alice = new_account("todo-alice", password, 0);
		let alice_auth = cookie_header(text_at(alice, "cookie"));
		let bob = new_account("todo-bob", password, 0);
		let bob_auth = cookie_header(text_at(bob, "cookie"));
		let carol = new_account("todo-carol", password, 0);
		let carol_auth = cookie_header(text_at(carol, "cookie"));
		let list = http("POST", "/api/todo-lists", obj("name", j_text("Hardware")), alice_auth, 201);
		let list_path = path_id("/api/todo-lists", list);
		equal(http("GET", "/api/todo-lists", 0, bob_auth, 200), j_array());
		http("GET", list_path, 0, carol_auth, 404);
		let candidates = http("GET", m_cat(list_path, "/members"), 0, alice_auth, 200);
		expect(candidates, "list_id", j_get(list, "id"));
		includes_row(j_get(candidates, "users"), add(json("{\"name\":\"todo-bob\",\"username\":\"todo-bob\"}"), "id", j_get(bob, "id")));
		includes_row(
			j_get(candidates, "users"),
			add(json("{\"name\":\"todo-carol\",\"username\":\"todo-carol\"}"), "id", j_get(carol, "id"))
		);
		check(!member_of(j_get(candidates, "users"), "id", j_get(alice, "id")), "Unexpected membership");
		http("GET", m_cat(list_path, "/members"), 0, carol_auth, 404);
		let role = j_first(json("[0,3,1.5,\"viewer\",\"editor\",\"1\",\"2\",true,null]"));
		while role {
			http("POST", m_cat(list_path, "/members"), pair("username", j_text("todo-bob"), "role", role), alice_auth, 400);
			role = j_next(role);
		}
		http("POST", m_cat(list_path, "/members"), json("{\"username\":\"todo-bob\",\"role\":1}"), alice_auth, 201);
		http("POST", m_cat(list_path, "/members"), json("{\"username\":\"todo-bob\",\"role\":1}"), alice_auth, 409);
		http("GET", m_cat(list_path, "/members"), 0, bob_auth, 403);
		check(
			!member_of(j_get(http("GET", m_cat(list_path, "/members"), 0, alice_auth, 200), "users"), "id", j_get(bob, "id")),
			"Unexpected membership"
		);
		expect(http("GET", "/api/todo-lists", 0, bob_auth, 200), "0.role", j_number(1));
		role = j_first(json("[0,3,1.5,\"viewer\",\"editor\",\"1\",\"2\",true,null]"));
		while role {
			http("PATCH", h_cat3(list_path, "/members/", ref_id(bob)), obj("role", role), alice_auth, 400);
			role = j_next(role);
		}
		expect(member_of(j_get(http("GET", list_path, 0, alice_auth, 200), "members"), "user_id", j_get(bob, "id")), "role", j_number(1));
		let item = http("POST", "/api/todos", pair("todo_list_id", j_get(list, "id"), "title", j_text("Hammer")), alice_auth, 201);
		count_is(http("GET", m_cat("/api/todos?todo_list_id=", ref_id(list)), 0, bob_auth, 200), 1);
		http("GET", path_id("/api/todos", item), 0, bob_auth, 200);
		http("PATCH", path_id("/api/todos", item), obj("status", j_number(2)), bob_auth, 403);
		http("PUT", path_id("/api/todos", item), obj("name", j_text("Changed")), bob_auth, 403);
		http("DELETE", path_id("/api/todos", item), 0, bob_auth, 403);
		http("POST", "/api/todos", pair("todo_list_id", j_get(list, "id"), "title", j_text("Nails")), bob_auth, 403);
		http("PATCH", list_path, obj("name", j_text("Changed")), bob_auth, 403);
		expect(list, "hidden", j_boolean(0));
		http("PATCH", list_path, obj("hidden", j_boolean(1)), carol_auth, 404);
		http("PATCH", list_path, obj("hidden", j_boolean(1)), cookie_header("pupler_flex_session=invalid"), 401);
		let hidden = j_first(json("[\"true\",1,null]"));
		while hidden {
			http("PATCH", list_path, obj("hidden", hidden), bob_auth, 400);
			hidden = j_next(hidden);
		}
		http("PATCH", list_path, j_object(), bob_auth, 400);
		http("PATCH", list_path, pair("hidden", j_boolean(1), "user_id", j_get(alice, "id")), bob_auth, 400);
		http("PATCH", list_path, json("{\"hidden\":true,\"name\":\"Changed\"}"), bob_auth, 403);
		expect(http("GET", list_path, 0, bob_auth, 200), "hidden", j_boolean(0));
		let hidden_response = http("PATCH", list_path, obj("hidden", j_boolean(1)), bob_auth, 200);
		expect(hidden_response, "hidden", j_boolean(1));
		matches(
			http("GET", "/api/todo-lists", 0, bob_auth, 200), "0",
			add(json("{\"hidden\":true,\"role\":1}"), "id", j_get(list, "id"))
		);
		expect(http("GET", "/api/todo-lists", 0, alice_auth, 200), "0.hidden", j_boolean(0));
		expect(http("GET", list_path, 0, bob_auth, 200), "hidden", j_boolean(1));
		expect(http("GET", path_id("/api/todos", item), 0, bob_auth, 200), "title", j_text("Hammer"));
		http("PATCH", list_path, obj("hidden", j_boolean(1)), bob_auth, 200);
		let restored_response = http("PATCH", list_path, obj("hidden", j_boolean(0)), bob_auth, 200);
		expect(restored_response, "hidden", j_boolean(0));
		expect(http("GET", "/api/todo-lists", 0, bob_auth, 200), "0.hidden", j_boolean(0));
		http("PATCH", list_path, json("{\"hidden\":true,\"name\":\"Renamed hardware\"}"), alice_auth, 200);
		has(http("GET", list_path, 0, alice_auth, 200), json("{\"name\":\"Renamed hardware\",\"hidden\":true}"));
		has(http("GET", list_path, 0, bob_auth, 200), json("{\"name\":\"Renamed hardware\",\"hidden\":false}"));
		http("GET", path_id("/api/todos", item), 0, carol_auth, 404);
		let todo_path = path_id("/api/todos", item);
		let intrusion = json("{\"title\":\"Intrusion\",\"status\":1}");
		http("PATCH", todo_path, intrusion, carol_auth, 404);
		http("PUT", todo_path, intrusion, carol_auth, 404);
		http("DELETE", todo_path, 0, carol_auth, 404);
		http("POST", "/api/todos", pair("todo_list_id", j_get(list, "id"), "title", j_text("Intrusion")), carol_auth, 404);
		http("PATCH", path_id("/api/todos", item), obj("todo_list_id", j_number(1)), alice_auth, 400);
		http(
			"PUT", path_id("/api/todos", item),
			json("{\"title\":\"Hammer\",\"status\":1,\"notes\":\"Keep in workshop\"}"), alice_auth,
			200
		);
		expect(http("GET", path_id("/api/todos", item), 0, alice_auth, 200), "todo_list_id", j_get(list, "id"));
		http("GET", m_cat("/api/todos?todo_list_id=", ref_id(list)), 0, carol_auth, 200);
		equal(http("GET", m_cat("/api/todos?todo_list_id=", ref_id(list)), 0, carol_auth, 200), j_array());
		http("POST", m_cat(list_path, "/members"), json("{\"username\":\"todo-carol\",\"role\":1}"), bob_auth, 403);
		http("PATCH", h_cat3(list_path, "/members/", ref_id(alice)), obj("role", j_number(1)), bob_auth, 403);
		http("DELETE", h_cat3(list_path, "/members/", ref_id(alice)), 0, bob_auth, 403);
		http("PATCH", h_cat3(list_path, "/members/", ref_id(bob)), obj("role", j_number(2)), alice_auth, 200);
		http("PATCH", path_id("/api/todos", item), obj("status", j_number(2)), bob_auth, 200);
		http("DELETE", h_cat3(list_path, "/members/", ref_id(alice)), 0, alice_auth, 400);
		http("DELETE", h_cat3(list_path, "/members/", ref_id(bob)), 0, alice_auth, 204);
		http("GET", path_id("/api/todos", item), 0, bob_auth, 404);
		http("GET", list_path, 0, bob_auth, 404);
		let removable = http("POST", "/api/todo-lists", obj("name", j_text("Temporary")), alice_auth, 201);
		let removable_path = path_id("/api/todo-lists", removable);
		let removable_item = http(
			"POST", "/api/todos",
			pair("todo_list_id", j_get(removable, "id"), "title", j_text("Tape")), alice_auth, 201
		);
		http("POST", m_cat(removable_path, "/members"), json("{\"username\":\"todo-bob\",\"role\":1}"), alice_auth, 201);
		http("DELETE", removable_path, 0, bob_auth, 403);
		http("DELETE", removable_path, 0, carol_auth, 404);
		http("DELETE", removable_path, 0, alice_auth, 204);
		http("GET", removable_path, 0, alice_auth, 404);
		http("GET", removable_path, 0, bob_auth, 404);
		http("GET", path_id("/api/todos", removable_item), 0, alice_auth, 404);
		http("GET", list_path, 0, alice_auth, 200);
		http("GET", list_path, 0, cookie_header("pupler_flex_session=invalid"), 401);
		http("GET", "/api/todos", 0, cookie_header("pupler_flex_session=invalid"), 401);
		finish_case();
	}
	if begin_case("api / creates shoppinglist items with ingredient and product links") {
		seeded(1);
		let ingredient = create("/api/ingredients", json("{\"name\":\"Sausage\",\"default_unit\":\"pack\"}"));
		let product = create(
			"/api/products",
			add(
				json(
					"{\"name\":\"Snellman Sausage Pack\",\"category\":\"food\",\"barcode\":\"5551\",\"default_unit\":\"pack\",\"is_perishable\":true}"
				),
				"ingredient_id", j_get(ingredient, "id")
			)
		);
		let recipe = create(
			"/api/recipes",
			json("{\"name\":\"Sausage pasta\",\"description\":null,\"instructions\":null,\"servings\":2,\"is_active\":true}")
		);
		let created_item_fields = json("{\"name\":\"Sausage\",\"quantity\":2,\"unit\":\"pack\",\"done\":false,\"notes\":\"for dinner\"}");
		add(created_item_fields, "ingredient_id", j_get(ingredient, "id"));
		add(created_item_fields, "product_id", j_get(product, "id"));
		let created_item = create("/api/shopping-list-items", add(created_item_fields, "source_recipe_id", j_get(recipe, "id")));
		expect(created_item, "ingredient.name", j_text("Sausage"));
		expect(created_item, "product.name", j_text("Snellman Sausage Pack"));
		expect(created_item, "source_recipe_id", j_get(recipe, "id"));
		finish_case();
	}
	if begin_case("api / creates, completes, archives, and deletes todos") {
		seeded(1);
		let created = create(
			"/api/todos",
			json(
				"{\"title\":\"Take bins out\",\"notes\":\"before evening\",\"status\":1,\"due_at\":\"2026-05-25T18:00:00.000Z\",\"completed_at\":null}"
			)
		);
		expect(created, "title", j_text("Take bins out"));
		require_status(created, 1);
		let completed = patch(path_id("/api/todos", created), json("{\"status\":2,\"completed_at\":\"2026-05-25T18:30:00.000Z\"}"));
		require_status(completed, 2);
		expect(completed, "completed_at", j_text("2026-05-25T18:30:00.000Z"));
		let done_todos = get("/api/todos?status=2");
		count_is(done_todos, 1);
		let archive_response = patch(path_id("/api/todos", created), obj("status", j_number(3)));
		require_status(archive_response, 3);
		api("POST", "/api/todos", json("{\"title\":\"Bad status\",\"status\":9}"), 400);
		remove(path_id("/api/todos", created));
		finish_case();
	}
	if begin_case("api / shopping removal preserves history, filters active items and allows restoration") {
		seeded(1);
		let item = create("/api/shopping-list-items", json("{\"name\":\"Milk\",\"quantity\":1,\"unit\":\"pcs\",\"done\":false}"));
		let path = path_id("/api/shopping-list-items", item);
		let removed = patch(path, obj("removed", j_boolean(1)));
		expect(removed, "done", j_boolean(0));
		check(valid_time(text_at(removed, "removed_at")), "Expected an ISO removal timestamp");
		count_is(get("/api/shopping-list-items?done=false"), 0);
		count_is(get("/api/shopping-list-items?done=true"), 0);
		count_is(get("/api/shopping-list-items?removed=true"), 1);
		count_is(get("/api/shopping-list-items?removed=all"), 1);
		expect(patch(path, obj("notes", j_text("Keep history"))), "removed_at", j_get(removed, "removed_at"));
		api("PATCH", path, json("{\"removed\":true,\"done\":true}"), 400);
		api("PATCH", path, obj("removed", j_text("yes")), 400);
		let restored = patch(path, obj("removed", j_boolean(0)));
		expect(restored, "removed_at", j_nothing());
		expect(restored, "done", j_boolean(0));
		patch(path, obj("done", j_boolean(1)));
		remove(path);
		let retained = get(path);
		expect(retained, "id", j_get(item, "id"));
		expect(retained, "done", j_boolean(0));
		different(j_get(retained, "removed_at"), j_nothing());
		let completed = patch(path, obj("done", j_boolean(1)));
		expect(completed, "done", j_boolean(1));
		expect(completed, "removed_at", j_nothing());
		finish_case();
	}
	return 0;
}
