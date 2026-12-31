import "support/mcp.flex";

fn todo_guest() {
	let guest = new_account("guest", "example-password", 0);
	let token = access(authorize("todos:read todos:write", session_of(guest)));
	return add(guest, "token", j_text(token));
}
fn todo_edit(token, action, list, target) {
	let name = "remove_todo_list_member";
	let args = pair("list_id", list, "user_id", target);
	if m_eq(action, "set") {
		name = "set_todo_list_member_role";
		add(args, "role", j_text("viewer"));
	}
	return start_request("POST", "/mcp", tool_message(name, args), rpc_headers(token));
}
fn only_manager(list) {
	let members = j_first(j_get(list, "members"));
	let count = 0;
	while members {
		if m_eq(text_at(members, "role"), "manager") { count = count + 1; }
		members = j_next(members);
	}
	return check(count == 1, "The list must retain exactly one manager");
}
fn exact_update(reply, fields) {
	let timestamp = text_at(reply, "updated_at");
	check(valid_time(timestamp), "Missing update timestamp");
	return equal(reply, replace(fields, "updated_at", j_text(timestamp)));
}
fn create_flour() {
	return j_get(mcp("create_product", json("{\"name\":\"Flour\",\"category\":\"Food\",\"is_perishable\":false}")), "id");
}
fn purchase(product, currency, lines) {
	let fields = json("{\"store_name\":\"Market\",\"purchased_at\":\"2026-10-01T10:00:00Z\",\"total_amount\":null}");
	add(fields, "currency", j_text(currency));
	add(fields, "idempotency_key", j_text(new_key()));
	let output = j_array();
	let line = j_first(lines);
	while line {
		add(output, 0, merge(pair("product_id", product, "unit", j_text("kg")), line));
		line = j_next(line);
	}
	return mcp("create_receipt", add(fields, "lines", output));
}
fn totals(expected) {
	let report = get("/api/spending?range=all&to=2026-10-01T12:00:00Z");
	expect(report, "categories.0.total", expected);
	expect(report, "currency_totals", one(pair("currency", j_text("EUR"), "total", expected)));
	matches(report, "daily_average_totals.0", pair("day_count", j_number(1), "total", expected));
	expect(report, "current_month_totals.0.total", expected);
	let product = item(get("/api/product-stats"), 0);
	expect(product, "total_costs", j_get(report, "currency_totals"));
	expect(product, "total_cost_sort", expected);
	return project_values(at(report, "categories.0.items"), "amount");
}

// Compute a rounded product independently by long division. Multiplying
// the two millionth-unit integers directly can overflow a signed word.
fn rounded_product(quantity, price, divisor) {
	let magnitude = price;
	if magnitude < 0 { magnitude = -magnitude; }
	let digits = m_int(quantity);
	let amount = 0;
	let remainder = 0;
	while load8(digits) {
		let partial = 10 * remainder + (load8(digits) - 48) * magnitude;
		amount = 10 * amount + partial / divisor;
		remainder = partial % divisor;
		digits = digits + 1;
	}
	if remainder * 2 >= divisor { amount = amount + 1; }
	if price < 0 { return -amount; }
	return amount;
}
fn check_precision(id, currency, digits) {
	let divisor = 1000000000000;
	let i = 0;
	while i < digits {
		divisor = divisor / 10;
		i = i + 1;
	}
	let cases = json(
		"[[419000,2446300],[1000,-4999700],[1000000,1004988],[1,1000000000000000],[1000000000000,-9007199254],[23456789123,223456789123]]"
	);
	add(cases, 0, two(j_number(1000000), j_number(divisor / 2000000)));
	let lines = j_array();
	let expected = 0;
	let row = j_first(cases);
	while row {
		let q = int_at(row, "0");
		let price = int_at(row, "1");
		add(lines, 0, pair("quantity", j_fixed_number(q, 6), "unit_price", j_fixed_number(price, 6)));
		expected = expected + rounded_product(q, price, divisor);
		row = j_next(row);
	}
	let receipt = purchase(id, currency, lines);
	return expect(receipt, "totals.calculated_total", j_fixed_number(expected, digits));
}

fn run_mcp_products_todos() {
	if begin_case("mcp-products-todos / inventory consumption and restoration conserve the last millionth of stock") {
		seeded(0);
		connect_mcp("inventory:read inventory:write");
		let row = mcp("create_inventory_item", json("{\"name\":\"Flour\",\"quantity\":1.000001,\"unit\":\"kg\"}"));
		let item = obj("item_id", j_get(row, "id"));
		let full = json("{\"quantity\":1.000001,\"consumed_at\":null}");
		let left = mcp("consume_inventory_item", replace(item, "quantity", j_number(1)));
		has(left, json("{\"quantity\":0.000001,\"consumed_at\":null}"));
		has(mcp("update_inventory_item", replace(item, "changes", obj("quantity", json("1.000001")))), full);
		let args = j_first(json("[{},{\"quantity\":1.000001},{\"quantity\":1000000}]"));
		while args {
			let consumed = mcp("consume_inventory_item", merge(item, args));
			expect(consumed, "quantity", json("1.000001"));
			kind_is(j_get(consumed, "consumed_at"), 2);
			rejected("consume_inventory_item", replace(item, "quantity", json("0.000001")));
			has(mcp("update_inventory_item", replace(item, "changes", obj("consumed_at", j_nothing()))), full);
			args = j_next(args);
		}
		rejected("consume_inventory_item", replace(item, "quantity", json("0.0000001")));
		has(mcp("get_inventory_item", item), full);
		finish_case();
	}
	if begin_case("mcp-products-todos / MCP receipt amounts match exact integer products without overflow or intermediate rounding") {
		seeded(0);
		connect_mcp(receipt_scopes());
		let id = create_flour();
		check_precision(id, "JPY", 0);
		check_precision(id, "EUR", 2);
		check_precision(id, "KWD", 3);
		check_precision(id, "CLF", 4);
		let fields = json("{\"store_name\":\"Market\",\"purchased_at\":\"2026-10-01T10:00:00Z\",\"total_amount\":null,\"currency\":\"EUR\"}");
		add(fields, "idempotency_key", j_text(new_key()));
		let line = json("{\"quantity\":1000000,\"unit_price\":1000000000,\"unit\":\"kg\"}");
		add(fields, "lines", one(add(line, "product_id", id)));
		rejected("create_receipt", fields);
		count_is(j_get(mcp("list_receipts", 0), "receipts"), 4);
		finish_case();
	}
	if begin_case("mcp-products-todos / spending, averages and product costs round only after multiplying, converting and grouping") {
		seeded(0);
		connect_mcp(receipt_scopes());
		let id = j_get(create("/api/products", json("{\"name\":\"Flour\",\"category\":\"Food\",\"is_perishable\":false}")), "id");
		let line = json("{\"quantity\":0.419,\"unit_price\":2.4463}");
		expect(purchase(id, "EUR", one(line)), "totals.calculated_total", json("1.02"));
		equal(totals(json("1.02")), json("[1.02]"));
		purchase(id, "EUR", one(replace(line, "unit_price", json("-2.4463"))));
		totals(j_number(0));
		// Each line displays as zero, but their exact sum is 0.0099994.
		let small = json("{\"quantity\":0.001,\"unit_price\":4.9997}");
		expect(purchase(id, "EUR", two(small, small)), "totals.calculated_total", j_number(0));
		totals(json("0.01"));
		let printed = replace(line, "line_total", json("-0.01"));
		expect(purchase(id, "EUR", one(printed)), "totals.calculated_total", json("-0.01"));
		totals(j_number(0));
		purchase(id, "USD", json("[{\"quantity\":0.419,\"unit_price\":0.5305}]"));
		includes_row(totals(json("0.19")), json("0.19"));
		finish_case();
	}
	if begin_case("mcp-products-todos / MCP product creation works across receipts, inventory and shopping, including duplicate and invalid inputs") {
		seeded(0);
		let token = access(authorize("products:read products:write inventory:write shopping_lists:write", cookie));
		let ingredient = create("/api/ingredients", json("{\"name\":\"Oats\",\"default_unit\":\"g\"}"));
		let input = add(
			json(
				"{\"name\":\"  Rolled Oats \",\"barcode\":\"  6414893400012 \",\"default_unit\":\"g\",\"category\":\" Grains \",\"is_perishable\":false}"
			),
			"ingredient_id", j_get(ingredient, "id")
		);
		initialize(token);
		let oats = mcp_with("create_product", input, token);
		has(oats, json("{\"name\":\"Rolled Oats\",\"barcode\":\"6414893400012\",\"category\":\"Grains\",\"is_perishable\":false}"));
		expect(oats, "ingredient_id", j_get(ingredient, "id"));
		matches(oats, "ingredient", add(json("{\"name\":\"Oats\",\"default_unit\":\"g\"}"), "id", j_get(ingredient, "id")));
		let product_id = j_get(oats, "id");
		let found = mcp_with("search_products", obj("barcode", j_text(h_trim(text_at(input, "barcode")))), token);
		matches(found, "products", one(obj("id", product_id)));
		contains_value(at(rejected_result(token, "create_product", input), "content.0.text"), j_text("barcode already exists"), 1);
		let bad = j_first(json(
			"[{\"name\":\" \"},{\"category\":\"\"},{\"ingredient_id\":9999},{\"ingredient_id\":0},{\"is_perishable\":1},{\"extra\":1}]"
		));
		while bad {
			rejected_result(token, "create_product", merge(replace(input, "barcode", j_nothing()), bad));
			bad = j_next(bad);
		}
		count_is(get("/api/products"), 1);
		let product = mcp_with("create_product", json("{\"name\":\"Milk\",\"category\":\"Dairy\",\"is_perishable\":true}"), token);
		has(product, json("{\"barcode\":null,\"default_unit\":null,\"ingredient_id\":null,\"ingredient\":null}"));
		let receipt_token = access(authorize("receipts:read receipts:write", cookie));
		let receipt = mcp_with(
			"create_receipt",
			add(
				json(h_cat(
					"{\"store_name\":\"Market\",\"purchased_at\":\"2026-10-01T10:00:00Z\",\"currency\":\"EUR\",",
					"\"total_amount\":2,\"idempotency_key\":\"reuse\"}"
				)),
				"lines",
				one(add(json("{\"quantity\":1,\"unit\":\"g\",\"unit_price\":2}"), "product_id", product_id))
			),
			receipt_token
		);
		expect(receipt, "receipt_items.0.product_id", product_id);
		let expected = json("{\"name\":\"Oats\",\"quantity\":500,\"unit\":\"g\"}");
		add(expected, "product_id", product_id);
		add(expected, "ingredient_id", j_get(ingredient, "id"));
		has(mcp_with("create_inventory_item", expected, token), obj("product_id", product_id));
		let list_id = j_get(mcp_with("create_shopping_list", obj("name", j_text("Groceries")), token), "id");
		has(
			mcp_with(
				"create_shopping_list_item",
				add(pair("name", j_text("Milk"), "list_id", list_id), "product_id", j_get(product, "id")),
				token
			),
			obj("product_id", j_get(product, "id"))
		);
		finish_case();
	}
	if begin_case("mcp-products-todos / missing product permission challenges, rolls back image and line imports, and responds to a live grant edit") {
		seeded(0);
		let auth = authorize("receipts:read receipts:write products:read", cookie);
		let token = access(auth);
		let product = json("{\"name\":\"Milk\",\"category\":\"Dairy\",\"is_perishable\":true}");
		let denied = tool(token, "create_product", product);
		require_status(denied, 403);
		contains_value(j_text(header_of(denied, "www-authenticate")), j_text("scope=\"products:write\""), 1);
		let upload = mcp_with("prepare_receipt_image_upload", json("{\"filename\":\"milk.png\",\"content_type\":\"image/png\"}"), token);
		http("PUT", text_at(upload, "upload_url"), favicon(), anonymous(), 200);
		let lines = one(add(json("{\"quantity\":1,\"unit\":\"L\",\"unit_price\":2}"), "new_product", product));
		let input_fields = json(h_cat(
			"{\"store_name\":\"Market\",\"purchased_at\":\"2026-10-01T10:00:00Z\",\"currency\":\"EUR\",",
			"\"total_amount\":2,\"idempotency_key\":\"step-up\"}"
		));
		add(input_fields, "image_id", j_get(upload, "image_id"));
		add(input_fields, "lines", lines);
		let input = input_fields;
		let challenge = rejected_result(token, "create_receipt", input);
		contains_value(at(challenge, "_meta.mcp/www_authenticate.0"), j_text("scope=\"products:write\""), 1);
		count_is(get("/api/products"), 0);
		count_is(get("/api/receipts"), 0);
		let grant = item(get("/api/auth/connections"), 0);
		let expanded = m_cat(text_at(grant, "scope"), " products:write");
		scope_change(grant, expanded, cookie, 200);
		let receipt = mcp_with("create_receipt", input, token);
		equal(mcp_with("create_receipt", input, token), receipt);
		scope_change(grant, text_at(grant, "scope"), cookie, 200);
		let append = add(pair("idempotency_key", j_text("append"), "receipt_id", j_get(receipt, "id")), "lines", lines);
		let refused = rejected_result(token, "add_receipt_lines", append);
		contains_value(at(refused, "_meta.mcp/www_authenticate.0"), j_text("scope=\"products:write\""), 1);
		count_is(j_get(mcp_with("get_receipt", obj("receipt_id", j_get(receipt, "id")), token), "receipt_items"), 1);
		scope_change(grant, expanded, cookie, 200);
		count_is(j_get(mcp_with("add_receipt_lines", append, token), "receipt_items"), 2);
		let refresh = refresh_fields(auth);
		let scope = j_first(json("[\"\",\"inventory:write\"]"));
		while scope {
			require_status(token_form(replace(refresh, "scope", scope)), 400);
			scope = j_next(scope);
		}
		let response = token_form(replace(refresh, "scope", j_get(grant, "scope")));
		require_status(response, 200);
		contains_value(j_get(response_body(response), "scope"), j_text("products:write"), 1);
		finish_case();
	}
	if begin_case("mcp-products-todos / MCP todos page across lists, filter due instants with offsets, preserve completion history and agree with REST") {
		seeded(0);
		let token = access(authorize("todos:read todos:write", cookie));
		let home = mcp_with("create_todo_list", obj("name", j_text("Home")), token);
		has(home, json("{\"role\":\"manager\",\"hidden\":false}"));
		let list_id = j_get(mcp_with("create_todo_list", obj("name", j_text("Work")), token), "id");
		let page = mcp_with("list_todo_lists", obj("limit", j_number(1)), token);
		has(page, pair("next_before_id", list_id, "todo_lists", one(add(json("{\"role\":\"manager\",\"hidden\":false}"), "id", list_id))));
		has(
			mcp_with("list_todo_lists", obj("before_id", j_get(page, "next_before_id")), token),
			pair("next_before_id", j_nothing(), "todo_lists", one(obj("id", j_get(home, "id"))))
		);
		let due_at = "2026-12-21T12:00:00+03:00";
		let saved = mcp_with(
			"create_todo",
			add(add(json("{\"title\":\"  Pay bills \",\"notes\":\"Electricity\"}"), "list_id", list_id), "due_at", j_text(due_at)),
			token
		);
		let todo_id = j_get(saved, "id");
		has(
			saved,
			add(
				json("{\"title\":\"Pay bills\",\"notes\":\"Electricity\",\"status\":\"open\",\"completed_at\":null}"),
				"due_at", j_text(due_at)
			)
		);
		mcp_with("create_todo", pair("list_id", list_id, "title", j_text("Buy milk")), token);
		mcp_with("create_todo", pair("list_id", j_get(home, "id"), "title", j_text("Home task")), token);
		let later = mcp_with(
			"create_todo",
			add(json("{\"title\":\"Second\",\"due_at\":\"2026-12-21T10:00:00Z\"}"), "list_id", list_id),
			token
		);
		let i = 0;
		while i < 53 {
			let data = pair("list_id", list_id, "title", j_text(m_cat("Later ", m_int(i))));
			mcp_with("create_todo", add(data, "due_at", j_text("2026-12-21T10:00:00-03:00")), token);
			i = i + 1;
		}
		let bounds = add(
			json("{\"due_after\":\"2026-12-21T09:00:00Z\",\"due_before\":\"2026-12-21T10:00:00Z\",\"limit\":1}"),
			"list_id", list_id
		);
		let first = mcp_with("list_todos", bounds, token);
		has(first, pair("todos", one(obj("id", j_get(later, "id"))), "next_before_id", j_get(later, "id")));
		has(
			mcp_with("list_todos", replace(bounds, "before_id", j_get(first, "next_before_id")), token),
			pair("todos", one(obj("id", todo_id)), "next_before_id", j_nothing())
		);
		expect(mcp_with("list_todos", obj("query", j_text("bill")), token), "todos", one(saved));
		let completed = mcp_with("update_todo", pair("todo_id", todo_id, "changes", obj("status", j_text("done"))), token);
		check(valid_time(text_at(completed, "completed_at")), "Missing completion time");
		count_is(j_get(mcp_with("list_todos", obj("query", j_text("bill")), token), "todos"), 0);
		expect(mcp_with("list_todos", obj("status", j_text("done")), token), "todos", one(completed));
		has(
			mcp_with(
				"update_todo",
				pair("todo_id", todo_id, "changes", json("{\"status\":\"done\",\"notes\":null,\"due_at\":null}")),
				token
			),
			add(json("{\"notes\":null,\"due_at\":null}"), "completed_at", j_get(completed, "completed_at"))
		);
		has(
			mcp_with("update_todo", pair("todo_id", todo_id, "changes", obj("status", j_text("archived"))), token),
			obj("completed_at", j_get(completed, "completed_at"))
		);
		matches(mcp_with("list_todos", obj("status", j_text("archived")), token), "todos", one(obj("id", todo_id)));
		has(
			mcp_with("update_todo", pair("todo_id", todo_id, "changes", obj("status", j_text("open"))), token),
			obj("completed_at", j_nothing())
		);
		let explicit = "2026-12-20T08:00:00Z";
		has(
			mcp_with(
				"update_todo",
				pair("todo_id", todo_id, "changes", pair("status", j_text("done"), "completed_at", j_text(explicit))),
				token
			),
			obj("completed_at", j_text(explicit))
		);
		has(get(m_cat("/api/todos/", as_text(todo_id))), pair("status", j_number(2), "completed_at", j_text(explicit)));
		has(
			mcp_with("update_todo", pair("todo_id", todo_id, "changes", json("{\"status\":\"done\",\"completed_at\":null}")), token),
			obj("completed_at", j_nothing())
		);
		has(mcp_with("rename_todo_list", pair("list_id", list_id, "name", j_text("Office")), token), obj("name", j_text("Office")));
		equal(mcp_with("delete_todo", obj("todo_id", todo_id), token), obj("success", j_boolean(1)));
		rejected_result(token, "get_todo", obj("todo_id", todo_id));
		equal(mcp_with("delete_todo_list", obj("list_id", list_id), token), obj("success", j_boolean(1)));
		rejected_result(token, "list_todos", obj("list_id", list_id));
		matches(mcp_with("list_todos", obj("status", j_text("all")), token), "todos", json("[{\"title\":\"Home task\"}]"));
		api("GET", m_cat("/api/todos/", ref_id(later)), 0, 404);
		finish_case();
	}
	if begin_case("mcp-products-todos / MCP todo membership, private lists, visibility, live grants and write-only results stay separate") {
		seeded(0);
		let token = access(authorize("todos:read todos:write", cookie));
		let list_id = j_get(mcp_with("create_todo_list", obj("name", j_text("Private")), token), "id");
		let todo_id = j_get(
			mcp_with("create_todo", add(json("{\"title\":\"Secret\",\"notes\":\"Sensitive\"}"), "list_id", list_id), token),
			"id"
		);
		let guest = todo_guest();
		let user_id = j_get(guest, "id");
		let guest_session = session_of(guest);
		let other = text_at(guest, "token");
		let writer = access(authorize("todos:write", guest_session));
		let reader = access(authorize("todos:read", cookie));
		let read_call = j_first(four(
			two(j_text("get_todo_list"), obj("list_id", list_id)),
			two(j_text("list_todo_list_members"), obj("list_id", list_id)),
			two(j_text("list_todos"), obj("list_id", list_id)),
			two(j_text("get_todo"), obj("todo_id", todo_id))
		));
		while read_call {
			let name = item(read_call, 0);
			let args = item(read_call, 1);
			rejected_result(other, as_text(name), args);
			forbidden(writer, as_text(name), args, "todos:read");
			read_call = j_next(read_call);
		}
		expect(mcp_with("list_todo_lists", 0, other), "todo_lists", j_array());
		expect(mcp_with("list_todos", 0, other), "todos", j_array());
		let shared = mcp_with("share_todo_list", add(json("{\"username\":\"guest\",\"role\":\"viewer\"}"), "list_id", list_id), token);
		matches(
			shared, "members",
			two(obj("role", j_text("manager")), add(json("{\"role\":\"viewer\",\"user\":{\"username\":\"guest\"}}"), "user_id", user_id))
		);
		expect(mcp_with("get_todo", obj("todo_id", todo_id), other), "title", j_text("Secret"));
		forbidden(reader, "set_todo_list_visibility", pair("list_id", list_id, "hidden", j_boolean(1)), "todos:write");
		equal(
			mcp_with("set_todo_list_visibility", pair("list_id", list_id, "hidden", j_boolean(1)), writer),
			add(json("{\"hidden\":true,\"role\":\"viewer\"}"), "id", list_id)
		);
		matches(mcp_with("list_todo_lists", obj("hidden", j_boolean(1)), other), "todo_lists", one(obj("id", list_id)));
		expect(mcp_with("list_todo_lists", obj("hidden", j_boolean(0)), other), "todo_lists", j_array());
		expect(mcp_with("get_todo_list", obj("list_id", list_id), token), "hidden", j_boolean(0));
		let members = j_get(mcp_with("list_todo_list_members", obj("list_id", list_id), other), "members");
		equal(members, j_get(shared, "members"));
		expect(item(members, 1), "hidden", 0);
		expect(at(members, "1.user"), "password_hash", 0);
		rejected_result(other, "rename_todo_list", pair("list_id", list_id, "name", j_text("Oops")));
		rejected_result(other, "delete_todo_list", obj("list_id", list_id));
		rejected_result(other, "create_todo", pair("list_id", list_id, "title", j_text("No")));
		rejected_result(other, "delete_todo", obj("todo_id", todo_id));
		rejected_result(other, "update_todo", pair("todo_id", todo_id, "changes", obj("title", j_text("No"))));
		rejected_result(other, "remove_todo_list_member", pair("list_id", list_id, "user_id", j_number(1)));
		rejected_result(other, "set_todo_list_member_role", add(json("{\"user_id\":1,\"role\":\"viewer\"}"), "list_id", list_id));
		mcp_with("set_todo_list_member_role", add(pair("role", j_text("manager"), "list_id", list_id), "user_id", user_id), token);
		let renamed = mcp_with("rename_todo_list", pair("list_id", list_id, "name", j_text("Shared")), writer);
		exact_update(renamed, pair("id", list_id, "name", j_text("Shared")));
		let status = j_first(json("[\"done\",\"done\",\"open\",\"open\"]"));
		while status {
			let update = mcp_with("update_todo", pair("todo_id", todo_id, "changes", obj("status", status)), writer);
			exact_update(update, pair("id", todo_id, "status", status));
			status = j_next(status);
		}
		let grant = member_of(get("/api/auth/connections"), "scope", j_text("todos:read"));
		scope_change(grant, "todos:read todos:write", cookie, 200);
		equal(mcp_with("remove_todo_list_member", pair("list_id", list_id, "user_id", user_id), reader), obj("success", j_boolean(1)));
		rejected_result(other, "get_todo", obj("todo_id", todo_id));
		rejected_result(writer, "delete_todo", obj("todo_id", todo_id));
		has(mcp_with("get_todo", obj("todo_id", todo_id), token), json("{\"title\":\"Secret\",\"notes\":\"Sensitive\"}"));
		finish_case();
	}
	if begin_case("mcp-products-todos / MCP rejects malformed todos, duplicate sharing, self edits and racing removal of the last manager") {
		seeded(0);
		let token = access(authorize("todos:read todos:write", cookie));
		let writer = access(authorize("todos:write", cookie));
		let guest = todo_guest();
		let user_id = j_get(guest, "id");
		let other = text_at(guest, "token");
		let list_id = j_get(mcp_with("create_todo_list", obj("name", j_text("Team")), token), "id");
		let todo_id = j_get(mcp_with("create_todo", pair("list_id", list_id, "title", j_text("Keep")), token), "id");
		let bad = j_first(json(h_cat(
			"[{\"title\":\"  \"},{\"status\":\"pending\"},{\"due_at\":\"2026-02-29T11:00:00Z\"},",
			"{\"due_at\":\"2026-01-01T00:00+02:00\"},{\"title\":\"Ok\",\"extra\":true}]"
		)));
		while bad {
			rejected_result(token, "create_todo", merge(pair("list_id", list_id, "title", j_text("Test")), bad));
			rejected_result(token, "update_todo", pair("todo_id", todo_id, "changes", bad));
			bad = j_next(bad);
		}
		rejected_result(token, "update_todo", pair("todo_id", todo_id, "changes", j_object()));
		let args = j_first(json("[{\"limit\":0},{\"limit\":101},{\"status\":\"bad\"},{\"due_after\":\"tomorrow\"},{\"list_id\":999}]"));
		while args {
			rejected_result(token, "list_todos", args);
			args = j_next(args);
		}
		matches(mcp_with("list_todos", 0, token), "todos", json("[{\"title\":\"Keep\"}]"));
		let actions = j_first(json("[[\"remove\",\"remove\"],[\"set\",\"set\"],[\"remove\",\"set\"]]"));
		while actions {
			let a = item(actions, 0);
			let b = item(actions, 1);
			let id = j_get(mcp_with("create_todo_list", obj("name", j_text("Race")), token), "id");
			let share = add(json("{\"username\":\"guest\",\"role\":\"manager\"}"), "list_id", id);
			equal(mcp_with("share_todo_list", share, writer), add(pair("role", j_text("manager"), "list_id", id), "user_id", user_id));
			rejected_result(token, "share_todo_list", share);
			rejected_result(other, "remove_todo_list_member", pair("list_id", id, "user_id", user_id));
			let requests = h_vec();
			h_add(requests, todo_edit(token, j_value(a), id, user_id));
			h_add(requests, todo_edit(other, j_value(b), id, j_number(1)));
			let results = collect(requests);
			one_tool_winner(results);
			let winner = token;
			if j_value(at(results, "0.body.result.isError")) { winner = other; }
			let list = mcp_with("list_todo_list_members", obj("list_id", id), winner);
			only_manager(list);
			actions = j_next(actions);
		}
		finish_case();
	}
	return 0;
}
