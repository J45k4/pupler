import "support/server.flex";

fn actions(headers) {
	let data = http("GET", "/api/time-entries?view=timer", 0, headers, 200);
	return j_get(data, "quick_actions");
}
fn star(method, description, project, headers) {
	let input = pair("project_id", project, "description", j_text(description));
	return http(method, "/api/time-quick-actions", input, headers, 204);
}

fn run_e2e() {
	if begin_case("e2e / stars personal Quick Actions ahead of the existing automatic ranking") {
		seeded(0);
		let project = j_get(create("/api/projects", obj("name", j_text("Project"))), "id");
		let start = dt_instant("2026-10-25T00:00:00.000Z");
		let entries = j_array();
		let i = 0;
		while i < 10 {
			let row = pair("project_id", project, "description", j_text(m_cat("Task ", m_int(i))));
			add(row, "started_at", j_text(dt_iso(start + i * 3600000)));
			add(row, "ended_at", j_text(dt_iso(start + (i + 1) * 3600000)));
			add(entries, 0, create("/api/time-entries", row));
			i = i + 1;
		}
		let automatic = actions(0);
		count_is(automatic, 8);
		check(!member_of(automatic, "description", j_text("Task 0")), "Unexpected automatic suggestion");
		star("PUT", "  Task 0  ", project, 0);
		star("PUT", "Task 0", project, 0);
		let pinned = actions(0);
		count_is(pinned, 8);
		matches(pinned, "0", add(json("{\"description\":\"Task 0\",\"starred\":true,\"entry_count\":1}"), "project_id", project));
		i = 0;
		while i < 7 {
			equal(item(pinned, i + 1), item(automatic, i));
			i = i + 1;
		}
		let viewer = cookie_header(session_of(account_with_profile("star-viewer", "viewer-password", 0, "member")));
		equal(actions(viewer), j_array());
		star("DELETE", "Task 0", project, viewer);
		expect(actions(0), "0.starred", j_boolean(1));
		remove(path_id("/api/time-entries", item(entries, 0)));
		matches(actions(0), "0", json("{\"description\":\"Task 0\",\"starred\":true,\"entry_count\":0}"));
		i = 1;
		while i < 8 {
			star("PUT", m_cat("Task ", m_int(i)), project, 0);
			i = i + 1;
		}
		star("PUT", "Unassigned work", j_nothing(), 0);
		star("PUT", "Unassigned work", j_nothing(), 0);
		let pinned_all = actions(0);
		count_is(pinned_all, 9);
		let entry = j_first(pinned_all);
		while entry {
			expect(entry, "starred", j_boolean(1));
			entry = j_next(entry);
		}
		matches(pinned_all, "0", json("{\"project_id\":null,\"description\":\"Unassigned work\"}"));
		star("DELETE", "Unassigned work", j_nothing(), 0);
		star("DELETE", "Task 0", project, 0);
		let remaining = actions(0);
		has(item(remaining, j_count(remaining) - 1), json("{\"description\":\"Task 9\",\"starred\":false}"));
		finish_case();
	}
	if begin_case("e2e / keeps JSON 404s for unknown API routes") {
		seeded(0);
		let response = request("GET", "/api/missing", 0, 0);
		require_status(response, 404);
		contains_value(j_text(header_of(response, "content-type")), j_text("application/json"), 1);
		expect(response, "body.error", j_text("Route not found"));
		finish_case();
	}
	if begin_case("e2e / starts the server and looks up a product by barcode over HTTP") {
		seeded(0);
		let created = create(
			"/api/products",
			json("{\"name\":\"Milk\",\"category\":\"food\",\"barcode\":\"6414893400012\",\"default_unit\":\"pcs\",\"is_perishable\":true}")
		);
		expect(created, "barcode", j_text("6414893400012"));
		let listed = get("/api/products?barcode=6414893400012");
		count_is(listed, 1);
		expect(listed, "0.id", j_get(created, "id"));
		finish_case();
	}
	if begin_case("e2e / looks up a product by name case-insensitively over HTTP") {
		seeded(0);
		let created = create(
			"/api/products",
			json("{\"name\":\"Greek Yogurt\",\"category\":\"food\",\"barcode\":\"742\",\"default_unit\":\"cup\",\"is_perishable\":true}")
		);
		expect(created, "name", j_text("Greek Yogurt"));
		let listed = get("/api/products?name=greek%20yogurt");
		count_is(listed, 1);
		expect(listed, "0.id", j_get(created, "id"));
		finish_case();
	}
	if begin_case("e2e / looks up a product by partial name case-insensitively over HTTP") {
		seeded(0);
		let created = create(
			"/api/products",
			json("{\"name\":\"Organic Greek Yogurt\",\"category\":\"food\",\"barcode\":\"744\",\"default_unit\":\"cup\",\"is_perishable\":true}")
		);
		let listed = get("/api/products?name_contains=greek");
		count_is(listed, 1);
		expect(listed, "0.id", j_get(created, "id"));
		finish_case();
	}
	if begin_case("e2e / rejects deleting a referenced product over HTTP") {
		seeded(0);
		let product = create(
			"/api/products",
			json("{\"name\":\"Bread\",\"category\":\"food\",\"barcode\":\"12345\",\"default_unit\":\"pcs\",\"is_perishable\":true}")
		);
		create(
			"/api/product-links",
			add(json("{\"label\":\"Store\",\"url\":\"https://example.com/bread\"}"), "product_id", j_get(product, "id"))
		);
		let deleted = api("DELETE", path_id("/api/products", product), 0, 409);
		contains_value(j_get(deleted, "error"), j_text("referenced"), 1);
		finish_case();
	}
	if begin_case("e2e / patches a product over HTTP") {
		seeded(0);
		let created = create(
			"/api/products",
			json("{\"name\":\"Cheese\",\"category\":\"food\",\"barcode\":\"98765\",\"default_unit\":\"pcs\",\"is_perishable\":true}")
		);
		let updated = patch(path_id("/api/products", created), obj("default_unit", j_text("g")));
		expect(updated, "default_unit", j_text("g"));
		finish_case();
	}
	if begin_case("e2e / creates a group and grouped receipt over HTTP") {
		seeded(0);
		let group = create("/api/groups", obj("name", j_text("Grocery")));
		expect(group, "name", j_text("Grocery"));
		let receipt = create(
			"/api/receipts",
			add(
				json("{\"store_name\":\"Prisma\",\"purchased_at\":\"2026-04-13T12:00:00.000Z\",\"currency\":\"EUR\",\"total_amount\":18.5}"),
				"group_id", j_get(group, "id")
			)
		);
		expect(receipt, "group_id", j_get(group, "id"));
		expect(receipt, "group", pair("id", j_get(group, "id"), "name", j_text("Grocery")));
		let listed = get(m_cat("/api/receipts?group_id=", ref_id(group)));
		count_is(listed, 1);
		expect(listed, "0.id", j_get(receipt, "id"));
		finish_case();
	}
	if begin_case("e2e / creates receipt items over HTTP") {
		seeded(0);
		let product = create(
			"/api/products",
			json("{\"name\":\"Yogurt\",\"category\":\"food\",\"barcode\":\"555\",\"default_unit\":\"cup\",\"is_perishable\":true}")
		);
		let receipt = create(
			"/api/receipts",
			json("{\"store_name\":\"K-Citymarket\",\"purchased_at\":\"2026-04-13T12:00:00.000Z\",\"currency\":\"EUR\",\"total_amount\":7.8}")
		);
		let created_fields = json("{\"quantity\":3,\"unit\":\"cup\",\"unit_price\":2.6,\"line_total\":7.8}");
		add(created_fields, "receipt_id", j_get(receipt, "id"));
		add(created_fields, "product_id", j_get(product, "id"));
		let created = create("/api/receipt-items", created_fields);
		expect(created, "receipt_id", j_get(receipt, "id"));
		expect(created, "product_id", j_get(product, "id"));
		let listed = get(m_cat("/api/receipt-items?receipt_id=", ref_id(receipt)));
		count_is(listed, 1);
		expect(listed, "0.id", j_get(created, "id"));
		expect(listed, "0.receipt_id", j_get(receipt, "id"));
		finish_case();
	}
	if begin_case("e2e / repairs receipt items over HTTP and unlinks inventory on delete") {
		seeded(0);
		let product = create(
			"/api/products",
			json("{\"name\":\"Yogurt\",\"category\":\"food\",\"barcode\":\"556\",\"default_unit\":\"cup\",\"is_perishable\":true}")
		);
		let replacement_product = create(
			"/api/products",
			json("{\"name\":\"Skyr\",\"category\":\"food\",\"barcode\":\"557\",\"default_unit\":\"cup\",\"is_perishable\":true}")
		);
		let receipt = create(
			"/api/receipts",
			json("{\"store_name\":\"K-Citymarket\",\"purchased_at\":\"2026-04-13T12:00:00.000Z\",\"currency\":\"EUR\",\"total_amount\":7.8}")
		);
		let created_fields = json("{\"quantity\":3,\"unit\":\"cup\",\"unit_price\":2.6,\"line_total\":7.8}");
		add(created_fields, "receipt_id", j_get(receipt, "id"));
		add(created_fields, "product_id", j_get(product, "id"));
		let created = create("/api/receipt-items", created_fields);
		let inventory_fields = json("{\"name\":\"Yogurt cup\",\"quantity\":1,\"unit\":\"cup\"}");
		add(inventory_fields, "product_id", j_get(product, "id"));
		add(inventory_fields, "receipt_item_id", j_get(created, "id"));
		let inventory = create("/api/inventory-items", stock_input(inventory_fields));
		let updated = patch(
			path_id("/api/receipt-items", created),
			add(json("{\"quantity\":2,\"line_total\":5.2}"), "product_id", j_get(replacement_product, "id"))
		);
		expect(updated, "product_id", j_get(replacement_product, "id"));
		expect(updated, "quantity", j_number(2));
		expect(updated, "line_total", json("5.2"));
		let invalid = api("PATCH", path_id("/api/receipt-items", created), obj("product_id", j_number(999999)), 400);
		contains_value(j_get(invalid, "error"), j_text("missing product"), 1);
		remove(path_id("/api/receipt-items", created));
		let refreshed_inventory = get(path_id("/api/inventory-items", inventory));
		expect(refreshed_inventory, "receipt_item_id", j_nothing());
		finish_case();
	}
	if begin_case("e2e / deletes receipts over HTTP with linked receipt items") {
		seeded(0);
		let product = create(
			"/api/products",
			json("{\"name\":\"Cream\",\"category\":\"food\",\"barcode\":\"558\",\"default_unit\":\"pcs\",\"is_perishable\":true}")
		);
		let receipt = create(
			"/api/receipts",
			json("{\"store_name\":\"K-Citymarket\",\"purchased_at\":\"2026-04-13T12:00:00.000Z\",\"currency\":\"EUR\",\"total_amount\":3.4}")
		);
		let item_fields = json("{\"quantity\":1,\"unit\":\"pcs\",\"unit_price\":3.4,\"line_total\":3.4}");
		add(item_fields, "receipt_id", j_get(receipt, "id"));
		add(item_fields, "product_id", j_get(product, "id"));
		let item = create("/api/receipt-items", item_fields);
		let inventory_fields = json("{\"name\":\"Cream carton\",\"quantity\":1,\"unit\":\"pcs\"}");
		add(inventory_fields, "product_id", j_get(product, "id"));
		add(inventory_fields, "receipt_item_id", j_get(item, "id"));
		let inventory = create("/api/inventory-items", stock_input(inventory_fields));
		remove(path_id("/api/receipts", receipt));
		api("GET", path_id("/api/receipts", receipt), 0, 404);
		api("GET", path_id("/api/receipt-items", item), 0, 404);
		let refreshed_inventory = get(path_id("/api/inventory-items", inventory));
		expect(refreshed_inventory, "receipt_item_id", j_nothing());
		finish_case();
	}
	if begin_case("e2e / creates inventory containers and assigns inventory items over HTTP") {
		seeded(0);
		let ingredient = create("/api/ingredients", json("{\"name\":\"Rice\",\"default_unit\":\"bag\"}"));
		let product = create(
			"/api/products",
			add(
				json("{\"name\":\"Rice\",\"category\":\"food\",\"barcode\":\"777\",\"default_unit\":\"bag\",\"is_perishable\":false}"),
				"ingredient_id", j_get(ingredient, "id")
			)
		);
		let parent = create(
			"/api/inventory-containers",
			json("{\"name\":\"Room X\",\"parent_container_id\":null,\"notes\":\"Kitchen\"}")
		);
		let child = create(
			"/api/inventory-containers",
			add(json("{\"name\":\"Closet B\",\"notes\":null}"), "parent_container_id", j_get(parent, "id"))
		);
		expect(child, "parent_container_id", j_get(parent, "id"));
		let item_fields = json("{\"name\":\"Rice bag\",\"quantity\":1,\"unit\":\"bag\",\"notes\":\"Cupboard stock\"}");
		add(item_fields, "ingredient_id", j_get(ingredient, "id"));
		add(item_fields, "product_id", j_get(product, "id"));
		let item = create("/api/inventory-items", stock_input(add(item_fields, "container_id", j_get(parent, "id"))));
		expect(item, "container_id", j_get(parent, "id"));
		expect(item, "name", j_text("Rice bag"));
		expect(item, "ingredient_id", j_get(ingredient, "id"));
		expect(item, "product_id", j_get(product, "id"));
		let filtered = get(m_cat("/api/inventory-items?container_id=", ref_id(parent)));
		count_is(filtered, 1);
		expect(filtered, "0.id", j_get(item, "id"));
		remove(path_id("/api/inventory-containers", parent));
		let refreshed_child = get(path_id("/api/inventory-containers", child));
		expect(refreshed_child, "parent_container_id", j_nothing());
		let refreshed_item = get(path_id("/api/inventory-items", item));
		expect(refreshed_item, "container_id", j_nothing());
		finish_case();
	}
	if begin_case("e2e / rejects container cycles over HTTP") {
		seeded(0);
		let parent = create("/api/inventory-containers", json("{\"name\":\"Room X\",\"parent_container_id\":null,\"notes\":null}"));
		let child = create(
			"/api/inventory-containers",
			add(json("{\"name\":\"Closet B\",\"notes\":null}"), "parent_container_id", j_get(parent, "id"))
		);
		let invalid = api("PATCH", path_id("/api/inventory-containers", parent), obj("parent_container_id", j_get(child, "id")), 400);
		contains_value(j_get(invalid, "error"), j_text("cycle"), 1);
		finish_case();
	}
	if begin_case("e2e / creates shoppinglist items over HTTP in an accessible list") {
		seeded(0);
		let created_list = create("/api/shopping-lists", obj("name", j_text("Hardware")));
		let created_item = create(
			"/api/shopping-list-items",
			add(
				json(h_cat(
					"{\"name\":\"Light bulb\",\"ingredient_id\":null,\"product_id\":null,\"quantity\":2,\"unit\":\"pcs\",",
					"\"done\":false,\"source_recipe_id\":null,\"notes\":\"hall closet\"}"
				)),
				"shopping_list_id", j_get(created_list, "id")
			)
		);
		expect(created_item, "name", j_text("Light bulb"));
		expect(created_item, "product_id", j_nothing());
		expect(created_item, "ingredient_id", j_nothing());
		expect(created_item, "done", j_boolean(0));
		let listed = get("/api/shopping-list-items");
		count_is(listed, 1);
		expect(listed, "0.name", j_text("Light bulb"));
		expect(listed, "0.product_id", j_nothing());
		expect(listed, "0.ingredient_id", j_nothing());
		expect(listed, "0.notes", j_text("hall closet"));
		finish_case();
	}
	return 0;
}
