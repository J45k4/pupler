import "support/mcp.flex";

fn blocked_write(viewer, reader, name, args) {
	rejected_result(access(viewer), name, args);
	return forbidden(access(reader), name, args, "shopping_lists:write");
}
fn invalid_visibility(token, method, list, guest) {
	rejected_result(token, method, obj("list_id", list));
	rejected_result(token, method, pair("list_id", list, "hidden", j_text("true")));
	rejected_result(token, method, pair("list_id", list, "hidden", j_nothing()));
	let fields = pair("hidden", j_boolean(1), "list_id", list);
	return rejected_result(token, method, add(fields, "user_id", j_get(guest, "id")));
}

fn run_mcp() {
	if begin_case("mcp / OAuth discovery, initialization, browser authorization, PKCE, refresh and replay revocation") {
		seeded(0);
		let missing = request("GET", "/mcp", 0, anonymous());
		require_status(missing, 401);
		check(h_has(header_of(missing, "www-authenticate"), "oauth-protected-resource/mcp"), "Missing discovery URL");
		let meta = http("GET", "/.well-known/oauth-protected-resource/mcp", 0, anonymous(), 200);
		expect(meta, "resource", j_text(oauth_resource()));
		let discovery = http("GET", "/.well-known/oauth-authorization-server", 0, anonymous(), 200);
		expect(discovery, "code_challenge_methods_supported", one(j_text("S256")));
		let grant = connect_mcp(receipt_scopes());
		check(member_of(list_tools(mcp_token), "name", j_text("create_receipt")), "Missing create_receipt");
		expect(mcp("get_account", 0), "user.username", j_text("test"));
		require_status(token_form(j_get(grant, "exchange")), 400);
		let refresh = refresh_fields(grant);
		let next = require_status(token_form(replace(refresh, "resource", j_text(oauth_resource()))), 200);
		different(j_get(next, "refresh_token"), j_get(grant, "refresh_token"));
		require_status(tool(access(next), "get_account", 0), 200);
		require_status(token_form(refresh), 400);
		require_status(tool(access(next), "get_account", 0), 401);
		finish_case();
	}
	if begin_case("mcp / receipt totals round weighted products once at currency precision") {
		seeded(0);
		let access_token = access(authorize(receipt_scopes(), cookie));
		let sample = j_first(json(h_cat(
			"[[0.0001,49.9982,0],[0.001,4.9997,0],[0.0001,-49.9968,0],[0.419,2.4463,1.02],[0.419,-2.4463,-1.02],[0.419,",
			"2.4464,1.03],[1,1.004988,1],[0.000001,1000000,1],[1000000,0.000001,1]]"
		)));
		while sample {
			let quantity = item(sample, 0);
			let unit_price = item(sample, 1);
			let expected = item(sample, 2);
			let input = receipt_input(new_key());
			let line_fields = pair(
				"unit", j_text("kg"),
				"new_product", replace(replace(at(input, "lines.0.new_product"), "name", j_text("Flour")), "default_unit", j_text("kg"))
			);
			add(line_fields, "quantity", quantity);
			add(line_fields, "unit_price", unit_price);
			let line = line_fields;
			let receipt = mcp_with("create_receipt", replace(replace(input, "total_amount", expected), "lines", one(line)), access_token);
			matches(receipt, "totals", add(json("{\"difference\":0,\"warnings\":[]}"), "calculated_total", expected));
			let saved = mcp_with("get_receipt", obj("receipt_id", j_get(receipt, "id")), access_token);
			expect(saved, "totals", j_get(receipt, "totals"));
			sample = j_next(sample);
		}
		finish_case();
	}
	if begin_case("mcp / matching purchase and discount cancel at each currency precision") {
		seeded(0);
		let access_token = access(authorize(receipt_scopes(), cookie));
		let currency = j_first(json("[\"JPY\",\"EUR\",\"KWD\",\"CLF\"]"));
		while currency {
			let input = receipt_input(new_key());
			let purchase = json("{\"quantity\":0.5,\"unit\":\"kg\",\"unit_price\":2.01}");
			let discount = replace(purchase, "unit_price", json("-2.01"));
			let template = at(input, "lines.0.new_product");
			add(purchase, "new_product", replace(template, "name", j_text("Purchase")));
			add(discount, "new_product", replace(template, "name", j_text("Discount")));
			let lines = two(purchase, discount);
			let result = mcp_with(
				"create_receipt",
				replace(replace(replace(input, "currency", currency), "total_amount", j_number(0)), "lines", lines),
				access_token
			);
			matches(result, "totals", json("{\"calculated_total\":0,\"difference\":0,\"warnings\":[]}"));
			currency = j_next(currency);
		}
		finish_case();
	}
	if begin_case("mcp / receipt import saves original image and lines atomically, retries safely and supports editing") {
		seeded(0);
		let connection = authorize(receipt_scopes(), cookie);
		let upload = mcp_with(
			"prepare_receipt_image_upload",
			json("{\"filename\":\"receipt.png\",\"content_type\":\"image/png\"}"), access(connection)
		);
		http("PUT", text_at(upload, "upload_url"), image_bytes(), anonymous(), 200);
		http("PUT", text_at(upload, "upload_url"), image_bytes(), anonymous(), 401);
		let preview = tool(access(connection), "get_uploaded_receipt_image", obj("image_id", j_get(upload, "image_id")));
		expect(require_status(preview, 200), "result.content.0.data", j_text(image64()));
		let input = replace(receipt_input(new_key()), "image_id", j_get(upload, "image_id"));
		let receipt = mcp_with("create_receipt", input, access(connection));
		count_is(j_get(receipt, "receipt_items"), 1);
		expect(receipt, "totals.difference", j_number(0));
		let retried = mcp_with("create_receipt", input, access(connection));
		expect(retried, "id", j_get(receipt, "id"));
		rejected_result(access(connection), "create_receipt", replace(input, "store_name", j_text("Different")));
		count_is(get("/api/receipts"), 1);
		let original = get(indexed("/api/receipts", receipt, "/picture"));
		same_bytes(original, image_bytes());
		let product_id = at(receipt, "receipt_items.0.product_id");
		let append = add(
			pair("idempotency_key", j_text("append"), "receipt_id", j_get(receipt, "id")), "lines",
			one(add(json("{\"quantity\":1,\"unit\":\"pcs\",\"unit_price\":-1,\"line_total\":-1}"), "product_id", product_id))
		);
		count_is(j_get(mcp_with("add_receipt_lines", append, access(connection)), "receipt_items"), 2);
		count_is(j_get(mcp_with("add_receipt_lines", append, access(connection)), "receipt_items"), 2);
		let changed = mcp_with(
			"update_receipt",
			pair("receipt_id", j_get(receipt, "id"), "changes", obj("total_amount", j_number(4))),
			access(connection)
		);
		expect(changed, "totals.difference", j_number(0));
		expect(
			mcp_with(
				"update_receipt_line",
				pair("line_id", at(receipt, "receipt_items.0.id"), "changes", json("{\"quantity\":3,\"line_total\":7.5}")),
				access(connection)
			),
			"quantity", j_number(3)
		);
		count_is(j_get(mcp_with("search_products", obj("query", j_text("Milk")), access(connection)), "products"), 1);
		let replaced = mcp_with(
			"prepare_receipt_image_upload",
			json("{\"filename\":\"replacement.png\",\"content_type\":\"image/png\"}"),
			access(connection)
		);
		http("PUT", text_at(replaced, "upload_url"), image_bytes(), anonymous(), 200);
		mcp_with(
			"replace_receipt_image",
			pair("receipt_id", j_get(receipt, "id"), "image_id", j_get(replaced, "image_id")),
			access(connection)
		);
		expect(
			require_status(tool(access(connection), "get_receipt_image", obj("receipt_id", j_get(receipt, "id"))), 200),
			"result.content.0.data", j_text(image64())
		);
		expect(mcp_with("remove_receipt_image", obj("receipt_id", j_get(receipt, "id")), access(connection)), "success", j_boolean(1));
		expect(
			mcp_with("delete_receipt_line", obj("line_id", at(receipt, "receipt_items.0.id")), access(connection)),
			"success", j_boolean(1)
		);
		expect(mcp_with("delete_receipt", obj("receipt_id", j_get(receipt, "id")), access(connection)), "success", j_boolean(1));
		finish_case();
	}
	if begin_case("mcp / shopping list MCP tools list accessible lists and manage items") {
		seeded(0);
		let connection = authorize("shopping_lists:read shopping_lists:write", cookie);
		let grant = access(connection);
		expect(mcp_with("get_account", 0, grant), "user.username", j_text("test"));
		expect(mcp_with("list_shopping_lists", 0, grant), "shopping_lists", j_array());
		let created = mcp_with("create_shopping_list", obj("name", j_text("Groceries")), grant);
		expect(created, "role", j_text("manager"));
		let list_id = j_get(created, "id");
		matches(
			mcp_with("list_shopping_lists", obj("limit", j_number(1)), grant), "shopping_lists",
			one(add(json("{\"name\":\"Groceries\",\"role\":\"manager\"}"), "id", list_id))
		);
		count_is(j_get(mcp_with("get_shopping_list", obj("list_id", list_id), grant), "members"), 1);
		let ids = j_array();
		let name = j_first(json("[\"Milk\",\"Bread\",\"Apples\"]"));
		while name {
			let item = mcp_with("create_shopping_list_item", pair("list_id", list_id, "name", name), grant);
			has(item, add(add(json("{\"quantity\":1,\"unit\":\"pcs\",\"done\":false}"), "shopping_list_id", list_id), "name", name));
			add(ids, 0, j_get(item, "id"));
			name = j_next(name);
		}
		let first_page = mcp_with("list_shopping_list_items", pair("list_id", list_id, "limit", j_number(2)), grant);
		equal(project_values(j_get(first_page, "items"), "name"), json("[\"Apples\",\"Bread\"]"));
		expect(first_page, "next_before_id", item(ids, 1));
		equal(
			project_values(
				j_get(
					mcp_with(
						"list_shopping_list_items",
						add(pair("limit", j_number(2), "list_id", list_id), "before_id", j_get(first_page, "next_before_id")),
						grant
					),
					"items"
				),
				"name"
			),
			json("[\"Milk\"]")
		);
		has(
			mcp_with(
				"update_shopping_list_item",
				pair("item_id", item(ids, 0), "changes", json("{\"done\":true,\"notes\":\"Bought\"}")),
				grant
			),
			json("{\"done\":true,\"notes\":\"Bought\"}")
		);
		equal(
			project_values(
				j_get(mcp_with("list_shopping_list_items", pair("list_id", list_id, "done", j_boolean(1)), grant), "items"),
				"id"
			),
			one(item(ids, 0))
		);
		has(mcp_with("remove_shopping_list_item", obj("item_id", item(ids, 0)), grant), obj("done", j_boolean(0)));
		count_is(j_get(mcp_with("list_shopping_list_items", obj("list_id", list_id), grant), "items"), 2);
		equal(
			project_values(
				j_get(mcp_with("list_shopping_list_items", pair("list_id", list_id, "removed", j_text("removed")), grant), "items"),
				"id"
			),
			one(item(ids, 0))
		);
		count_is(j_get(mcp_with("list_shopping_list_items", pair("list_id", list_id, "removed", j_text("all")), grant), "items"), 3);
		expect(mcp_with("restore_shopping_list_item", obj("item_id", item(ids, 0)), grant), "removed_at", j_nothing());
		expect(mcp_with("get_shopping_list_item", obj("item_id", item(ids, 0)), grant), "name", j_text("Milk"));
		expect(
			mcp_with("rename_shopping_list", pair("list_id", list_id, "name", j_text("Weekly groceries")), grant),
			"name", j_text("Weekly groceries")
		);
		expect(mcp_with("delete_shopping_list", obj("list_id", list_id), grant), "success", j_boolean(1));
		rejected_result(grant, "get_shopping_list", obj("list_id", list_id));
		finish_case();
	}
	if begin_case("mcp / shopping list MCP visibility persists per member, supports filtering and requires write scope") {
		seeded(0);
		let owner = authorize("shopping_lists:read shopping_lists:write", cookie);
		let grant = access(owner);
		let created = mcp_with("create_shopping_list", obj("name", j_text("Shared")), grant);
		let list_id = j_get(created, "id");
		expect(created, "hidden", j_boolean(0));
		let visible_id = j_get(mcp_with("create_shopping_list", obj("name", j_text("Visible")), grant), "id");
		let archive_id = j_get(mcp_with("create_shopping_list", obj("name", j_text("Archived")), grant), "id");
		let item_id = j_get(mcp_with("create_shopping_list_item", pair("list_id", list_id, "name", j_text("Milk")), grant), "id");
		let guest_user = create("/api/users", json("{\"name\":\"Guest\",\"username\":\"guest\",\"password\":\"guest\"}"));
		let guest_session = login("guest", "guest");
		let guest = authorize("shopping_lists:read shopping_lists:write", guest_session);
		let read_only = authorize("shopping_lists:read", guest_session);
		rejected_result(access(guest), "set_shopping_list_visibility", pair("list_id", list_id, "hidden", j_boolean(1)));
		rejected_result(grant, "set_shopping_list_visibility", pair("list_id", j_number(999999), "hidden", j_boolean(1)));
		mcp_with("share_shopping_list", add(json("{\"username\":\"guest\",\"role\":\"viewer\"}"), "list_id", list_id), grant);
		let discovery = list_tools(access(guest));
		check(member_of(discovery, "name", j_text("set_shopping_list_visibility")), "Unexpected membership");
		require_status(tool(access(read_only), "set_shopping_list_visibility", pair("list_id", list_id, "hidden", j_boolean(1))), 403);
		invalid_visibility(access(guest), "set_shopping_list_visibility", list_id, guest_user);
		expect(mcp_with("get_shopping_list", obj("list_id", list_id), access(guest)), "hidden", j_boolean(0));
		has(
			mcp_with("set_shopping_list_visibility", pair("list_id", list_id, "hidden", j_boolean(1)), access(guest)),
			add(json("{\"hidden\":true,\"role\":\"viewer\"}"), "id", list_id)
		);
		expect(
			mcp_with("set_shopping_list_visibility", pair("list_id", list_id, "hidden", j_boolean(1)), access(guest)),
			"hidden", j_boolean(1)
		);
		matches(mcp_with("list_shopping_lists", 0, access(guest)), "shopping_lists", one(pair("id", list_id, "hidden", j_boolean(1))));
		expect(mcp_with("list_shopping_lists", obj("hidden", j_boolean(0)), access(guest)), "shopping_lists", j_array());
		expect(mcp_with("get_shopping_list", obj("list_id", list_id), access(guest)), "hidden", j_boolean(1));
		expect(mcp_with("get_shopping_list", obj("list_id", list_id), grant), "hidden", j_boolean(0));
		expect(
			http("GET", m_cat("/api/shopping-lists/", as_text(list_id)), 0, cookie_header(guest_session), 200),
			"hidden", j_boolean(1)
		);
		expect(mcp_with("get_shopping_list_item", obj("item_id", item_id), access(guest)), "name", j_text("Milk"));
		rejected_result(access(guest), "set_shopping_list_visibility", pair("list_id", archive_id, "hidden", j_boolean(1)));
		expect(mcp_with("set_shopping_list_visibility", pair("list_id", list_id, "hidden", j_boolean(1)), grant), "hidden", j_boolean(1));
		expect(
			mcp_with("set_shopping_list_visibility", pair("list_id", archive_id, "hidden", j_boolean(1)), grant),
			"hidden", j_boolean(1)
		);
		count_is(j_get(mcp_with("list_shopping_lists", 0, grant), "shopping_lists"), 3);
		equal(
			project_values(j_get(mcp_with("list_shopping_lists", obj("hidden", j_boolean(0)), grant), "shopping_lists"), "id"),
			one(visible_id)
		);
		let first_page = mcp_with("list_shopping_lists", json("{\"hidden\":true,\"limit\":1}"), grant);
		equal(project_values(j_get(first_page, "shopping_lists"), "id"), one(archive_id));
		expect(first_page, "next_before_id", archive_id);
		let second_page = mcp_with(
			"list_shopping_lists",
			add(json("{\"hidden\":true,\"limit\":1}"), "before_id", j_get(first_page, "next_before_id")),
			grant
		);
		equal(project_values(j_get(second_page, "shopping_lists"), "id"), one(list_id));
		expect(second_page, "next_before_id", j_nothing());
		rejected_result(grant, "list_shopping_lists", obj("hidden", j_text("true")));
		require_status(tool(access(read_only), "set_shopping_list_visibility", pair("list_id", list_id, "hidden", j_boolean(0))), 403);
		expect(
			mcp_with("set_shopping_list_visibility", pair("list_id", list_id, "hidden", j_boolean(0)), access(guest)),
			"hidden", j_boolean(0)
		);
		matches(
			mcp_with("list_shopping_lists", obj("hidden", j_boolean(0)), access(guest)),
			"shopping_lists", one(pair("id", list_id, "hidden", j_boolean(0)))
		);
		expect(mcp_with("get_shopping_list", obj("list_id", list_id), grant), "hidden", j_boolean(1));
		private_visibility(grant, "get_shopping_list", list_id);
		finish_case();
	}
	if begin_case("mcp / shopping list MCP scopes and membership keep private lists private") {
		seeded(0);
		let owner = authorize("shopping_lists:read shopping_lists:write", cookie);
		let list_id = j_get(mcp_with("create_shopping_list", obj("name", j_text("Shared")), access(owner)), "id");
		let private_id = j_get(mcp_with("create_shopping_list", obj("name", j_text("Private")), access(owner)), "id");
		let first_page = mcp_with("list_shopping_lists", obj("limit", j_number(1)), access(owner));
		equal(project_values(j_get(first_page, "shopping_lists"), "id"), one(private_id));
		equal(
			project_values(
				j_get(
					mcp_with(
						"list_shopping_lists",
						pair("limit", j_number(1), "before_id", j_get(first_page, "next_before_id")),
						access(owner)
					),
					"shopping_lists"
				),
				"id"
			),
			one(list_id)
		);
		let item_id = j_get(mcp_with("create_shopping_list_item", pair("list_id", list_id, "name", j_text("Eggs")), access(owner)), "id");
		let created_user = create("/api/users", json("{\"name\":\"Guest\",\"username\":\"guest\",\"password\":\"guest\"}"));
		let guest_id = j_get(created_user, "id");
		let guest_session = login("guest", "guest");
		let guest = authorize("shopping_lists:read shopping_lists:write", guest_session);
		expect(mcp_with("list_shopping_lists", 0, access(guest)), "shopping_lists", j_array());
		rejected_result(access(guest), "get_shopping_list", obj("list_id", list_id));
		rejected_result(access(guest), "list_shopping_list_items", obj("list_id", list_id));
		rejected_result(access(guest), "get_shopping_list_item", obj("item_id", item_id));
		count_is(
			j_get(
				mcp_with(
					"share_shopping_list",
					add(json("{\"username\":\"guest\",\"role\":\"viewer\"}"), "list_id", list_id),
					access(owner)
				),
				"members"
			),
			2
		);
		matches(mcp_with("list_shopping_lists", 0, access(guest)), "shopping_lists", one(pair("id", list_id, "role", j_text("viewer"))));
		count_is(j_get(mcp_with("list_shopping_list_items", obj("list_id", list_id), access(guest)), "items"), 1);
		rejected_result(access(guest), "get_shopping_list", obj("list_id", private_id));
		rejected_result(access(guest), "create_shopping_list_item", pair("list_id", list_id, "name", j_text("No")));
		rejected_result(
			access(guest), "share_shopping_list",
			add(json("{\"username\":\"test\",\"role\":\"editor\"}"), "list_id", list_id)
		);
		let read_only = authorize("shopping_lists:read", guest_session);
		require_status(tool(access(read_only), "create_shopping_list", obj("name", j_text("No"))), 403);
		count_is(
			j_get(
				mcp_with(
					"set_shopping_list_member_role",
					add(pair("role", j_text("editor"), "list_id", list_id), "user_id", guest_id),
					access(owner)
				),
				"members"
			),
			2
		);
		expect(
			mcp_with("create_shopping_list_item", pair("list_id", list_id, "name", j_text("Allowed")), access(guest)),
			"name", j_text("Allowed")
		);
		count_is(j_get(mcp_with("list_shopping_list_members", obj("list_id", list_id), access(owner)), "members"), 2);
		expect(
			mcp_with("remove_shopping_list_member", pair("list_id", list_id, "user_id", guest_id), access(owner)),
			"success", j_boolean(1)
		);
		expect(mcp_with("list_shopping_lists", 0, access(guest)), "shopping_lists", j_array());
		rejected_result(access(owner), "remove_shopping_list_member", pair("list_id", list_id, "user_id", j_number(1)));
		finish_case();
	}
	if begin_case("mcp / shopping list MCP denies content and sharing mutations to viewers and read-only OAuth grants") {
		seeded(0);
		let owner = authorize("shopping_lists:read shopping_lists:write", cookie);
		let list_id = j_get(mcp_with("create_shopping_list", obj("name", j_text("Shared")), access(owner)), "id");
		let item_id = j_get(mcp_with("create_shopping_list_item", pair("list_id", list_id, "name", j_text("Milk")), access(owner)), "id");
		let created = create("/api/users", json("{\"name\":\"Guest\",\"username\":\"guest\",\"password\":\"guest\"}"));
		let guest_session = login("guest", "guest");
		mcp_with("share_shopping_list", add(json("{\"username\":\"guest\",\"role\":\"viewer\"}"), "list_id", list_id), access(owner));
		let viewer = authorize("shopping_lists:read shopping_lists:write", guest_session);
		let read_only = authorize("shopping_lists:read", guest_session);
		blocked_write(viewer, read_only, "rename_shopping_list", pair("list_id", list_id, "name", j_text("Changed")));
		blocked_write(viewer, read_only, "delete_shopping_list", obj("list_id", list_id));
		blocked_write(viewer, read_only, "create_shopping_list_item", pair("list_id", list_id, "name", j_text("Bread")));
		blocked_write(
			viewer, read_only, "update_shopping_list_item",
			pair("item_id", item_id, "changes", obj("name", j_text("Changed")))
		);
		blocked_write(viewer, read_only, "remove_shopping_list_item", obj("item_id", item_id));
		blocked_write(viewer, read_only, "restore_shopping_list_item", obj("item_id", item_id));
		blocked_write(
			viewer, read_only, "share_shopping_list",
			add(json("{\"username\":\"test\",\"role\":\"editor\"}"), "list_id", list_id)
		);
		blocked_write(
			viewer, read_only, "set_shopping_list_member_role",
			add(pair("role", j_text("editor"), "list_id", list_id), "user_id", j_get(created, "id"))
		);
		blocked_write(viewer, read_only, "remove_shopping_list_member", pair("list_id", list_id, "user_id", j_get(created, "id")));
		require_status(tool(access(read_only), "create_shopping_list", obj("name", j_text("No"))), 403);
		has(
			mcp_with("get_shopping_list", obj("list_id", list_id), access(owner)),
			json("{\"name\":\"Shared\",\"members\":[{\"role\":\"manager\"},{\"role\":\"viewer\"}]}")
		);
		has(
			mcp_with("get_shopping_list_item", obj("item_id", item_id), access(owner)),
			json("{\"name\":\"Milk\",\"done\":false,\"removed_at\":null}")
		);
		count_is(get(h_cat3("/api/shopping-list-items?shopping_list_id=", as_text(list_id), "&removed=all")), 1);
		finish_case();
	}
	if begin_case("mcp / shopping list MCP rejects invalid items, duplicate sharing and missing resources without changing data") {
		seeded(0);
		let grant = access(authorize("shopping_lists:read shopping_lists:write", cookie));
		let owner_id = at(mcp_with("get_account", 0, grant), "user.id");
		let list_id = j_get(mcp_with("create_shopping_list", obj("name", j_text("Shared")), grant), "id");
		let refs = flour_refs("Milk");
		let created = create("/api/users", json("{\"name\":\"Guest\",\"username\":\"guest\",\"password\":\"guest\"}"));
		rejected_result(grant, "create_shopping_list_item", pair("list_id", list_id, "name", j_text(" ")));
		rejected_result(grant, "create_shopping_list_item", add(json("{\"name\":\"Milk\",\"quantity\":0}"), "list_id", list_id));
		rejected_result(grant, "create_shopping_list_item", add(json("{\"name\":\"Milk\",\"product_id\":999999}"), "list_id", list_id));
		rejected_result(
			grant, "create_shopping_list_item",
			add(json("{\"name\":\"Milk\",\"ingredient_id\":999999}"), "list_id", list_id)
		);
		let fields = pair("name", j_text("Milk"), "list_id", list_id);
		add(fields, "ingredient_id", j_get(refs, "otherIngredientId"));
		add(fields, "product_id", j_get(refs, "productId"));
		rejected_result(grant, "create_shopping_list_item", fields);
		count_is(get(h_cat3("/api/shopping-list-items?shopping_list_id=", as_text(list_id), "&removed=all")), 0);
		let item_id = j_get(mcp_with("create_shopping_list_item", pair("list_id", list_id, "name", j_text("Milk")), grant), "id");
		let changes = j_first(json("[{\"quantity\":-1},{\"product_id\":999999},{\"ingredient_id\":999999},{}]"));
		while changes {
			rejected_result(grant, "update_shopping_list_item", pair("item_id", item_id, "changes", changes));
			changes = j_next(changes);
		}
		has(
			mcp_with("get_shopping_list_item", obj("item_id", item_id), grant),
			json("{\"name\":\"Milk\",\"quantity\":1,\"product_id\":null,\"ingredient_id\":null}")
		);
		let linked_id_fields = pair("name", j_text("Flour"), "list_id", list_id);
		add(linked_id_fields, "ingredient_id", j_get(refs, "ingredientId"));
		add(linked_id_fields, "product_id", j_get(refs, "productId"));
		let linked_id = j_get(mcp_with("create_shopping_list_item", linked_id_fields, grant), "id");
		rejected_result(
			grant, "update_shopping_list_item",
			pair("item_id", linked_id, "changes", obj("ingredient_id", j_get(refs, "otherIngredientId")))
		);
		has(
			mcp_with("get_shopping_list_item", obj("item_id", linked_id), grant),
			pair("ingredient_id", j_get(refs, "ingredientId"), "product_id", j_get(refs, "productId"))
		);
		let shared = mcp_with(
			"share_shopping_list",
			add(json("{\"username\":\"guest\",\"role\":\"viewer\"}"), "list_id", list_id), grant
		);
		count_is(j_get(shared, "members"), 2);
		let args = j_first(three(
			add(json("{\"username\":\"guest\",\"role\":\"editor\"}"), "list_id", list_id),
			add(json("{\"username\":\"missing\",\"role\":\"viewer\"}"), "list_id", list_id),
			add(json("{\"username\":\"test\",\"role\":\"invalid\"}"), "list_id", list_id)
		));
		while args {
			rejected_result(grant, "share_shopping_list", args);
			args = j_next(args);
		}
		args = j_first(three(
			add(pair("role", j_text("viewer"), "list_id", list_id), "user_id", owner_id),
			add(json("{\"user_id\":999999,\"role\":\"editor\"}"), "list_id", list_id),
			add(pair("role", j_text("invalid"), "list_id", list_id), "user_id", j_get(created, "id"))
		));
		while args {
			rejected_result(grant, "set_shopping_list_member_role", args);
			args = j_next(args);
		}
		rejected_result(grant, "remove_shopping_list_member", pair("list_id", list_id, "user_id", j_number(999999)));
		matches(
			mcp_with("list_shopping_list_members", obj("list_id", list_id), grant), "members",
			json("[{\"role\":\"manager\"},{\"role\":\"viewer\"}]")
		);
		rejected_result(grant, "get_shopping_list", obj("list_id", j_number(999999)));
		rejected_result(grant, "list_shopping_list_items", obj("list_id", j_number(999999)));
		rejected_result(grant, "rename_shopping_list", json("{\"list_id\":999999,\"name\":\"No\"}"));
		rejected_result(grant, "delete_shopping_list", obj("list_id", j_number(999999)));
		rejected_result(grant, "get_shopping_list_item", obj("item_id", j_number(999999)));
		rejected_result(grant, "update_shopping_list_item", json("{\"item_id\":999999,\"changes\":{\"name\":\"No\"}}"));
		rejected_result(grant, "remove_shopping_list_item", obj("item_id", j_number(999999)));
		rejected_result(grant, "restore_shopping_list_item", obj("item_id", j_number(999999)));
		different(j_get(mcp_with("remove_shopping_list_item", obj("item_id", item_id), grant), "removed_at"), j_nothing());
		has(
			mcp_with("update_shopping_list_item", pair("item_id", item_id, "changes", obj("done", j_boolean(1))), grant),
			json("{\"done\":true,\"removed_at\":null}")
		);
		finish_case();
	}
	if begin_case("mcp / inventory MCP tools manage containers and items") {
		seeded(0);
		let grant = access(authorize("inventory:read inventory:write", cookie));
		let fridge = mcp_with("create_inventory_container", obj("name", j_text("Fridge")), grant);
		let shelf = mcp_with(
			"create_inventory_container",
			pair("name", j_text("Top shelf"), "parent_container_id", j_get(fridge, "id")), grant
		);
		expect(shelf, "parent_container_id", j_get(fridge, "id"));
		rejected_result(
			grant, "update_inventory_container",
			pair("container_id", j_get(fridge, "id"), "changes", obj("parent_container_id", j_get(shelf, "id")))
		);
		rejected_result(grant, "create_inventory_container", json("{\"name\":\"Box\",\"parent_container_id\":999999}"));
		let milk = mcp_with(
			"create_inventory_item",
			add(
				json("{\"name\":\"Milk\",\"quantity\":2,\"unit\":\"l\",\"expires_at\":\"2026-10-05T00:00:00Z\"}"),
				"container_id", j_get(shelf, "id")
			),
			grant
		);
		has(
			milk,
			add(json("{\"name\":\"Milk\",\"quantity\":2,\"unit\":\"l\",\"consumed_at\":null}"), "container_id", j_get(shelf, "id"))
		);
		let eggs = mcp_with("create_inventory_item", json("{\"name\":\"Eggs\",\"quantity\":6}"), grant);
		has(eggs, json("{\"unit\":\"pcs\",\"container_id\":null}"));
		let args = j_first(json(h_cat3(
			"[{\"name\":\" \"},{\"name\":\"Milk\",\"quantity\":0},{\"name\":\"Milk\",\"container_id\":999999},",
			"{\"name\":\"Milk\",\"product_id\":999999},{\"name\":\"Milk\",\"receipt_item_id\":999999},{\"name\":\"Milk\",",
			"\"expires_at\":\"soon\"}]"
		)));
		while args {
			rejected_result(grant, "create_inventory_item", args);
			args = j_next(args);
		}
		count_is(get("/api/inventory-items"), 2);
		let first_page = mcp_with("list_inventory_items", obj("limit", j_number(1)), grant);
		equal(project_values(j_get(first_page, "items"), "name"), json("[\"Eggs\"]"));
		equal(
			project_values(
				j_get(mcp_with("list_inventory_items", obj("before_id", j_get(first_page, "next_before_id")), grant), "items"),
				"name"
			),
			json("[\"Milk\"]")
		);
		equal(
			project_values(j_get(mcp_with("list_inventory_items", obj("container_id", j_get(shelf, "id")), grant), "items"), "id"),
			one(j_get(milk, "id"))
		);
		equal(
			project_values(j_get(mcp_with("list_inventory_items", obj("container_id", j_nothing()), grant), "items"), "id"),
			one(j_get(eggs, "id"))
		);
		has(
			mcp_with("consume_inventory_item", pair("item_id", j_get(eggs, "id"), "quantity", j_number(2)), grant),
			json("{\"quantity\":4,\"consumed_at\":null}")
		);
		different(
			j_get(mcp_with("consume_inventory_item", pair("item_id", j_get(eggs, "id"), "quantity", j_number(4)), grant), "consumed_at"),
			j_nothing()
		);
		rejected_result(grant, "consume_inventory_item", obj("item_id", j_get(eggs, "id")));
		equal(
			project_values(j_get(mcp_with("list_inventory_items", obj("status", j_text("consumed")), grant), "items"), "id"),
			one(j_get(eggs, "id"))
		);
		count_is(j_get(mcp_with("list_inventory_items", obj("query", j_text("Mil")), grant), "items"), 1);
		has(
			mcp_with(
				"update_inventory_item",
				pair("item_id", j_get(milk, "id"), "changes", pair("container_id", j_get(fridge, "id"), "notes", j_text("Opened"))),
				grant
			),
			pair("container_id", j_get(fridge, "id"), "notes", j_text("Opened"))
		);
		rejected_result(grant, "update_inventory_item", pair("item_id", j_get(milk, "id"), "changes", j_object()));
		equal(
			project_values(
				j_get(mcp_with("get_inventory_container", obj("container_id", j_get(fridge, "id")), grant), "child_containers"),
				"id"
			),
			one(j_get(shelf, "id"))
		);
		matches(
			mcp_with("list_inventory_containers", obj("parent_container_id", j_nothing()), grant),
			"containers",
			one(add(json("{\"available_item_count\":1,\"child_container_count\":1}"), "id", j_get(fridge, "id")))
		);
		expect(mcp_with("delete_inventory_container", obj("container_id", j_get(fridge, "id")), grant), "success", j_boolean(1));
		expect(mcp_with("get_inventory_item", obj("item_id", j_get(milk, "id")), grant), "container_id", j_nothing());
		expect(mcp_with("delete_inventory_item", obj("item_id", j_get(milk, "id")), grant), "success", j_boolean(1));
		rejected_result(grant, "get_inventory_item", obj("item_id", j_get(milk, "id")));
		finish_case();
	}
	if begin_case("mcp / concurrent inventory consumption preserves quantities and rejects double consumption") {
		seeded(0);
		let grant = access(authorize("inventory:read inventory:write", cookie));
		let item = mcp_with("create_inventory_item", json("{\"name\":\"Eggs\",\"quantity\":6}"), grant);
		let consume = pair("item_id", j_get(item, "id"), "quantity", j_number(2));
		let partial = race_tool(grant, "consume_inventory_item", consume);
		let result = j_first(partial);
		while result {
			different(at(result, "body.result.isError"), j_boolean(1));
			result = j_next(result);
		}
		has(mcp_with("get_inventory_item", obj("item_id", j_get(item, "id")), grant), json("{\"quantity\":2,\"consumed_at\":null}"));
		let final = race_tool(grant, "consume_inventory_item", consume);
		one_tool_winner(final);
		expect(
			member_of(final, "body.result.isError", j_boolean(1)), "body.result.content.0.text",
			j_text("Inventory item is already consumed")
		);
		different(j_get(mcp_with("get_inventory_item", obj("item_id", j_get(item, "id")), grant), "consumed_at"), j_nothing());
		finish_case();
	}
	if begin_case("mcp / inventory MCP writes require the inventory write scope") {
		seeded(0);
		let grant = access(authorize("inventory:read", cookie));
		expect(mcp_with("list_inventory_items", 0, grant), "items", j_array());
		forbidden(grant, "create_inventory_item", obj("name", j_text("Milk")), "inventory:write");
		forbidden(grant, "update_inventory_item", json("{\"item_id\":1,\"changes\":{\"name\":\"No\"}}"), "inventory:write");
		forbidden(grant, "consume_inventory_item", obj("item_id", j_number(1)), "inventory:write");
		forbidden(grant, "delete_inventory_item", obj("item_id", j_number(1)), "inventory:write");
		forbidden(grant, "create_inventory_container", obj("name", j_text("Fridge")), "inventory:write");
		forbidden(grant, "update_inventory_container", json("{\"container_id\":1,\"changes\":{\"name\":\"No\"}}"), "inventory:write");
		forbidden(grant, "delete_inventory_container", obj("container_id", j_number(1)), "inventory:write");
		let other = access(authorize("receipts:read", cookie));
		require_status(tool(other, "list_inventory_items", 0), 403);
		finish_case();
	}
	if begin_case("mcp / inventory MCP links references, filters, removes images and handles edge cases") {
		seeded(0);
		let grant = access(authorize("inventory:read inventory:write receipts:read receipts:write products:read products:write", cookie));
		let tools = list_tools(grant);
		let name = j_first(json("[\"list_inventory_items\",\"get_inventory_item\",\"list_inventory_containers\",\"get_inventory_container\"]"));
		while name {
			has(j_get(member_of(tools, "name", name), "annotations"), json("{\"readOnlyHint\":true,\"destructiveHint\":false}"));
			name = j_next(name);
		}
		name = j_first(json(h_cat(
			"[\"create_inventory_item\",\"update_inventory_item\",\"consume_inventory_item\",",
			"\"create_inventory_container\",\"update_inventory_container\"]"
		)));
		while name {
			has(j_get(member_of(tools, "name", name), "annotations"), json("{\"readOnlyHint\":false,\"destructiveHint\":false}"));
			name = j_next(name);
		}
		name = j_first(json("[\"delete_inventory_item\",\"delete_inventory_container\"]"));
		while name {
			has(j_get(member_of(tools, "name", name), "annotations"), json("{\"readOnlyHint\":false,\"destructiveHint\":true}"));
			name = j_next(name);
		}
		let receipt = mcp_with("create_receipt", receipt_input(new_key()), grant);
		let refs = replace(flour_refs("Sugar"), "receiptItemId", at(receipt, "receipt_items.0.id"));
		let source = json("{\"purchased_at\":\"2026-09-26T12:30:00+03:00\",\"expires_at\":\"2027-01-01T00:00:00Z\"}");
		add(source, "ingredient_id", j_get(refs, "ingredientId"));
		add(source, "product_id", j_get(refs, "productId"));
		add(source, "receipt_item_id", j_get(refs, "receiptItemId"));
		let stock = json("{\"name\":\"Flour\",\"quantity\":1,\"unit\":\"kg\"}");
		let flour = mcp_with("create_inventory_item", merge(stock, source), grant);
		has(flour, source);
		expect(flour, "product.id", j_get(refs, "productId"));
		expect(flour, "ingredient.id", j_get(refs, "ingredientId"));
		let sugar = mcp_with(
			"create_inventory_item",
			pair("name", j_text("Sugar"), "ingredient_id", j_get(refs, "otherIngredientId")), grant
		);
		rejected_result(
			grant, "create_inventory_item",
			add(
				pair("name", j_text("Mismatch"), "ingredient_id", j_get(refs, "otherIngredientId")),
				"product_id", j_get(refs, "productId")
			)
		);
		rejected_result(
			grant, "update_inventory_item",
			pair("item_id", j_get(flour, "id"), "changes", obj("ingredient_id", j_get(refs, "otherIngredientId")))
		);
		has(
			mcp_with("get_inventory_item", obj("item_id", j_get(flour, "id")), grant),
			pair("ingredient_id", j_get(refs, "ingredientId"), "product_id", j_get(refs, "productId"))
		);
		equal(
			project_values(j_get(mcp_with("list_inventory_items", obj("product_id", j_get(refs, "productId")), grant), "items"), "id"),
			one(j_get(flour, "id"))
		);
		equal(
			project_values(
				j_get(mcp_with("list_inventory_items", obj("ingredient_id", j_get(refs, "otherIngredientId")), grant), "items"),
				"id"
			),
			one(j_get(sugar, "id"))
		);
		count_is(j_get(mcp_with("list_inventory_items", obj("status", j_text("all")), grant), "items"), 2);
		expect(
			mcp_with(
				"update_inventory_item",
				pair(
					"item_id", j_get(flour, "id"),
					"changes", json("{\"expires_at\":\"2027-02-01T00:00:00+02:00\",\"consumed_at\":null}")
				),
				grant
			),
			"expires_at", j_text("2027-02-01T00:00:00+02:00")
		);
		equal(
			j_text(rejected_with(
				"update_inventory_item",
				pair("item_id", j_get(flour, "id"), "changes", obj("container_id", j_number(999999))),
				grant
			)),
			j_text("Inventory container not found")
		);
		equal(
			j_text(rejected_with(
				"update_inventory_item",
				pair("item_id", j_get(flour, "id"), "changes", obj("receipt_item_id", j_number(999999))),
				grant
			)),
			j_text("Receipt line not found")
		);
		equal(
			j_text(rejected_with("create_inventory_item", json("{\"name\":\"Milk\",\"container_id\":999999}"), grant)),
			j_text("Inventory container not found")
		);
		equal(
			j_text(rejected_with("create_inventory_item", json("{\"name\":\"Milk\",\"receipt_item_id\":999999}"), grant)),
			j_text("Receipt line not found")
		);
		equal(
			j_text(rejected_with("create_inventory_container", json("{\"name\":\"Box\",\"parent_container_id\":999999}"), grant)),
			j_text("Inventory container not found")
		);
		rejected_result(grant, "update_inventory_item", pair("item_id", j_get(flour, "id"), "changes", obj("unknown", j_number(1))));
		has(
			mcp_with("consume_inventory_item", pair("item_id", j_get(sugar, "id"), "quantity", j_number(5)), grant),
			obj("quantity", j_number(1))
		);
		different(j_get(mcp_with("get_inventory_item", obj("item_id", j_get(sugar, "id")), grant), "consumed_at"), j_nothing());
		equal(
			j_text(rejected_with("consume_inventory_item", obj("item_id", j_get(sugar, "id")), grant)),
			j_text("Inventory item is already consumed")
		);
		rejected_result(grant, "consume_inventory_item", pair("item_id", j_get(flour, "id"), "quantity", j_number(0)));
		let pictures = indexed("/api/inventory-items", flour, "/pictures");
		let upload = upload_picture(pictures, "flour.png", "image/png", image_bytes());
		require_status(upload, 201);
		let images = j_get(mcp_with("get_inventory_item", obj("item_id", j_get(flour, "id")), grant), "inventory_item_images");
		count_is(images, 1);
		let picture = path_id(pictures, item(images, 0));
		same_bytes(get(picture), image_bytes());
		expect(mcp_with("delete_inventory_item", obj("item_id", j_get(flour, "id")), grant), "success", j_boolean(1));
		api("GET", picture, 0, 404);
		count_is(j_get(mcp_with("list_receipts", 0, grant), "receipts"), 1);
		rejected_result(grant, "get_inventory_item", obj("item_id", j_number(999999)));
		rejected_result(grant, "update_inventory_item", json("{\"item_id\":999999,\"changes\":{\"name\":\"No\"}}"));
		rejected_result(grant, "consume_inventory_item", obj("item_id", j_number(999999)));
		rejected_result(grant, "delete_inventory_item", obj("item_id", j_number(999999)));
		rejected_result(grant, "get_inventory_container", obj("container_id", j_number(999999)));
		rejected_result(grant, "update_inventory_container", json("{\"container_id\":999999,\"changes\":{\"name\":\"No\"}}"));
		rejected_result(grant, "delete_inventory_container", obj("container_id", j_number(999999)));
		rejected_result(grant, "create_inventory_container", obj("name", j_text(" ")));
		rejected_result(grant, "list_inventory_items", obj("limit", j_number(101)));
		rejected_result(grant, "list_inventory_items", obj("status", j_text("eaten")));
		let box = mcp_with("create_inventory_container", obj("name", j_text("Box")), grant);
		rejected_result(
			grant, "update_inventory_container",
			pair("container_id", j_get(box, "id"), "changes", obj("parent_container_id", j_get(box, "id")))
		);
		rejected_result(
			grant, "update_inventory_container",
			pair("container_id", j_get(box, "id"), "changes", obj("parent_container_id", j_number(999999)))
		);
		rejected_result(grant, "update_inventory_container", pair("container_id", j_get(box, "id"), "changes", j_object()));
		has(
			mcp_with(
				"update_inventory_container",
				pair("container_id", j_get(box, "id"), "changes", json("{\"name\":\"Big box\",\"notes\":\"Garage\"}")),
				grant
			),
			json("{\"name\":\"Big box\",\"notes\":\"Garage\",\"parent_container_id\":null}")
		);
		let first_page = mcp_with("list_inventory_containers", json("{\"limit\":1,\"query\":\"box\"}"), grant);
		has(
			first_page,
			pair("containers", one(pair("id", j_get(box, "id"), "available_item_count", j_number(0))), "next_before_id", j_nothing())
		);
		finish_case();
	}
	if begin_case("mcp / connection permissions can be changed on the fly without reconnecting") {
		seeded(0);
		let connection = authorize("receipts:read products:read", cookie);
		require_status(tool(access(connection), "create_receipt", receipt_input(new_key())), 403);
		let grants = get("/api/auth/connections");
		count_is(grants, 1);
		let grant_id = at(grants, "0.id");
		let expanded = patch(
			m_cat("/api/auth/connections/", as_text(grant_id)),
			obj("scope", j_text("receipts:read receipts:write products:read products:write"))
		);
		expect(expanded, "scope", j_text("receipts:read receipts:write products:read products:write"));
		mcp_with("create_receipt", receipt_input(new_key()), access(connection));
		api("PATCH", m_cat("/api/auth/connections/", as_text(grant_id)), obj("scope", j_text("evil:scope")), 400);
		api("PATCH", m_cat("/api/auth/connections/", as_text(grant_id)), obj("scope", j_text("")), 400);
		api("PATCH", "/api/auth/connections/missing", obj("scope", j_text("receipts:read")), 404);
		patch(m_cat("/api/auth/connections/", as_text(grant_id)), obj("scope", j_text("receipts:read")));
		require_status(tool(access(connection), "create_receipt", receipt_input(new_key())), 403);
		require_status(tool(access(connection), "list_receipts", 0), 200);
		finish_case();
	}
	if begin_case("mcp / simultaneous retries commit a single receipt and product") {
		seeded(0);
		let connection = authorize(receipt_scopes(), cookie);
		let input = receipt_input("concurrent-import");
		let results = race_tool(access(connection), "create_receipt", input);
		let result = j_first(results);
		while result {
			different(at(result, "body.result.isError"), j_boolean(1));
			result = j_next(result);
		}
		expect(results, "0.body.result.structuredContent.id", at(results, "1.body.result.structuredContent.id"));
		count_is(get("/api/receipts"), 1);
		count_is(get("/api/products"), 1);
		finish_case();
	}
	if begin_case("mcp / todo list MCP visibility persists per member, supports filtering and requires write scope") {
		seeded(0);
		let owner = authorize("todos:read todos:write", cookie);
		let grant = access(owner);
		let created = mcp_with("create_todo_list", obj("name", j_text("Shared")), grant);
		let list_id = j_get(created, "id");
		expect(created, "hidden", j_boolean(0));
		let visible_id = j_get(mcp_with("create_todo_list", obj("name", j_text("Visible")), grant), "id");
		let archive_id = j_get(mcp_with("create_todo_list", obj("name", j_text("Archived")), grant), "id");
		let todo_id = j_get(mcp_with("create_todo", pair("list_id", list_id, "title", j_text("Milk")), grant), "id");
		let guest_user = create("/api/users", json("{\"name\":\"Guest\",\"username\":\"guest\",\"password\":\"guest\"}"));
		let guest_session = login("guest", "guest");
		let guest = authorize("todos:read todos:write", guest_session);
		let read_only = authorize("todos:read", guest_session);
		rejected_result(access(guest), "set_todo_list_visibility", pair("list_id", list_id, "hidden", j_boolean(1)));
		rejected_result(grant, "set_todo_list_visibility", pair("list_id", j_number(999999), "hidden", j_boolean(1)));
		mcp_with("share_todo_list", add(json("{\"username\":\"guest\",\"role\":\"viewer\"}"), "list_id", list_id), grant);
		forbidden(access(read_only), "set_todo_list_visibility", pair("list_id", list_id, "hidden", j_boolean(1)), "todos:write");
		invalid_visibility(access(guest), "set_todo_list_visibility", list_id, guest_user);
		expect(mcp_with("get_todo_list", obj("list_id", list_id), access(guest)), "hidden", j_boolean(0));
		has(
			mcp_with("set_todo_list_visibility", pair("list_id", list_id, "hidden", j_boolean(1)), access(guest)),
			add(json("{\"hidden\":true,\"role\":\"viewer\"}"), "id", list_id)
		);
		matches(
			mcp_with("list_todo_lists", obj("hidden", j_boolean(1)), access(guest)), "todo_lists",
			one(pair("id", list_id, "hidden", j_boolean(1)))
		);
		expect(mcp_with("list_todo_lists", obj("hidden", j_boolean(0)), access(guest)), "todo_lists", j_array());
		expect(mcp_with("get_todo_list", obj("list_id", list_id), access(guest)), "hidden", j_boolean(1));
		expect(mcp_with("get_todo_list", obj("list_id", list_id), grant), "hidden", j_boolean(0));
		expect(http("GET", m_cat("/api/todo-lists/", as_text(list_id)), 0, cookie_header(guest_session), 200), "hidden", j_boolean(1));
		expect(mcp_with("get_todo", obj("todo_id", todo_id), access(guest)), "title", j_text("Milk"));
		expect(mcp_with("set_todo_list_visibility", pair("list_id", list_id, "hidden", j_boolean(1)), grant), "hidden", j_boolean(1));
		expect(mcp_with("set_todo_list_visibility", pair("list_id", archive_id, "hidden", j_boolean(1)), grant), "hidden", j_boolean(1));
		equal(
			project_values(j_get(mcp_with("list_todo_lists", obj("hidden", j_boolean(0)), grant), "todo_lists"), "id"),
			one(visible_id)
		);
		let first_page = mcp_with("list_todo_lists", json("{\"hidden\":true,\"limit\":1}"), grant);
		equal(project_values(j_get(first_page, "todo_lists"), "id"), one(archive_id));
		expect(first_page, "next_before_id", archive_id);
		let second_page = mcp_with(
			"list_todo_lists",
			add(json("{\"hidden\":true,\"limit\":1}"), "before_id", j_get(first_page, "next_before_id")),
			grant
		);
		equal(project_values(j_get(second_page, "todo_lists"), "id"), one(list_id));
		expect(second_page, "next_before_id", j_nothing());
		expect(
			mcp_with("set_todo_list_visibility", pair("list_id", list_id, "hidden", j_boolean(0)), access(guest)),
			"hidden", j_boolean(0)
		);
		expect(mcp_with("get_todo_list", obj("list_id", list_id), grant), "hidden", j_boolean(1));
		private_visibility(grant, "get_todo_list", list_id);
		finish_case();
	}
	return 0;
}
