import "support/mcp.flex";
import "support/openssl.flex";

fn check_scopes(tools, advertised) {
	let seen = j_array();
	let descriptor = j_first(tools);
	while descriptor {
		let scheme = j_first(at(descriptor, "_meta.securitySchemes"));
		while scheme {
			let scope = j_first(j_get(scheme, "scopes"));
			while scope {
				includes_row(advertised, scope);
				if !member_of(seen, "", scope) { add(seen, 0, scope); }
				scope = j_next(scope);
			}
			scheme = j_next(scheme);
		}
		descriptor = j_next(descriptor);
	}
	count_is(seen, j_count(advertised));
	return 1;
}
fn market_purchase() {
	let data = json("{\"store_name\":\"Market\",\"purchased_at\":\"2026-09-26T12:30:00+03:00\",\"currency\":\"EUR\",\"total_amount\":5.2}");
	let product = json("{\"name\":\"Milk\",\"category\":\"Dairy\",\"is_perishable\":true,\"barcode\":\"123\"}");
	let line = json("{\"quantity\":2,\"unit\":\"L\",\"unit_price\":2.5}");
	add(data, "lines", one(add(line, "new_product", product)));
	return add(data, "idempotency_key", j_text(new_key()));
}
fn backwards_fields(input) {
	let keys = h_vec();
	let field = j_first(input);
	while field { h_add(keys, field); field = j_next(field); }
	let out = j_object();
	let i = h_count(keys);
	while i {
		i = i - 1;
		field = h_at(keys, i);
		add(out, j_key(field), field);
	}
	return out;
}
fn put_image(upload, body, status) {
	return http("PUT", text_at(upload, "upload_url"), body, anonymous(), status);
}
// A 10 MiB image expands beyond the JSON reader's 8 MiB string limit.
// Verify the entire encoded value in place and parse the smaller envelope.
fn check_image(token, name, args, image) {
	let msg = tool_message(name, args);
	let r = start_request("POST", "/mcp", msg, rpc_headers(token));
	if wait_local(r) < 0 { check(0, http_client_error(r)); }
	check(http_client_status(r) == 200, "Image download failed");
	let n = http_client_size(r);
	let data = h_slice(http_client_data(r), n);
	http_client_free(r);
	let prefix = "\"data\":\"";
	let pos = h_find(data, prefix);
	check(pos >= 0, "Missing image data");
	let start = pos + m_len(prefix);
	let expected = standard_base64(image);
	let length = m_len(expected);
	let end = start + length;
	check(end < n && load8(data + end) == 34 && h_bytes(data + start, expected, length), "Image data differs");
	let envelope = json(h_cat(h_slice(data, start), data + end));
	expect(envelope, "jsonrpc", j_text("2.0"));
	expect(envelope, "id", j_number(1));
	matches(envelope, "result.content.0", json("{\"type\":\"image\",\"data\":\"\",\"mimeType\":\"image/png\"}"));
	return 1;
}

fn run_mcp_integration() {
	if begin_case("native / MCP initialization, full tool catalog, authentication and live scope changes") {
		setup();
		let challenge = request("GET", "/mcp", 0, 0);
		require_status(challenge, 401);
		check(h_has(header_of(challenge, "www-authenticate"), "oauth-protected-resource/mcp"), "Missing resource discovery");
		let key = create("/api/auth/api-keys", obj("name", j_text("test")));
		ping(text_at(key, "key"), 401);
		// Two connections with the same client name must track activity independently.
		authorize("receipts:read", cookie);
		let unused = item(grants(cookie), 0);
		check(valid_time(text_at(unused, "created_at")), "Missing connection time");
		expect(unused, "last_used_at", j_nothing());
		let auth = connect_mcp("receipts:read");
		ping(text_at(auth, "refresh_token"), 401);
		let tools = list_tools(mcp_token);
		count_is(tools, 98);
		equal(tools, json(h_read("flex/mcp/tools.json")));
		let metadata = http("GET", "/.well-known/oauth-protected-resource/mcp", 0, anonymous(), 200);
		check_scopes(tools, j_get(metadata, "scopes_supported"));
		expect(member_of(tools, "name", j_text("delete_receipt")), "annotations.destructiveHint", j_boolean(1));
		let account = mcp("get_account", 0);
		expect(account, "user.username", j_get(credentials(), "username"));
		expect(account, "scopes", one(j_text("receipts:read")));
		forbidden(mcp_token, "list_inventory_items", 0, "inventory:read");
		let connections = grants(cookie);
		count_is(connections, 2);
		equal(item(connections, 1), unused);
		let grant = item(connections, 0);
		check(valid_time(text_at(grant, "last_used_at")), "Missing grant usage time");
		patch(connection_path(grant), obj("scope", j_text("inventory:read")));
		expect(mcp("list_inventory_items", 0), "items", j_array());
		forbidden(mcp_token, "list_receipts", 0, "receipts:read");
		rejected("list_inventory_items", obj("limit", j_number(101)));
		remove(connection_path(grant));
		ping(mcp_token, 401);
		finish_case();
	}
	if begin_case("native / MCP list roles, per-member hiding, paging, soft removal and sharing lifecycle") {
		setup();
		let second = other_member();
		let permissions = "shopping_lists:read shopping_lists:write";
		let a = access(authorize(permissions, cookie));
		let b = access(authorize(permissions, second));
		let list_id = j_get(mcp_with("create_shopping_list", obj("name", j_text("Private")), a), "id");
		expect(mcp_with("list_shopping_lists", 0, b), "shopping_lists", j_array());
		rejected_with("get_shopping_list", obj("list_id", list_id), b);
		let item_id = j_get(mcp_with("create_shopping_list_item", pair("list_id", list_id, "name", j_text("Apple")), a), "id");
		mcp_with("share_shopping_list", add(json("{\"username\":\"other\",\"role\":\"viewer\"}"), "list_id", list_id), a);
		expect(mcp_with("get_shopping_list", obj("list_id", list_id), b), "role", j_text("viewer"));
		count_is(j_get(mcp_with("list_shopping_list_members", obj("list_id", list_id), b), "members"), 2);
		rejected_with("rename_shopping_list", pair("list_id", list_id, "name", j_text("Forbidden")), b);
		rejected_with("update_shopping_list_item", pair("item_id", item_id, "changes", obj("done", j_boolean(1))), b);
		expect(mcp_with("set_shopping_list_visibility", pair("list_id", list_id, "hidden", j_boolean(1)), b), "hidden", j_boolean(1));
		expect(mcp_with("get_shopping_list", obj("list_id", list_id), a), "hidden", j_boolean(0));
		mcp_with("set_shopping_list_member_role", add(json("{\"user_id\":2,\"role\":\"manager\"}"), "list_id", list_id), a);
		expect(mcp_with("rename_shopping_list", pair("list_id", list_id, "name", j_text("Shared")), b), "name", j_text("Shared"));
		expect(
			mcp_with("update_shopping_list_item", pair("item_id", item_id, "changes", obj("done", j_boolean(1))), b),
			"done", j_boolean(1)
		);
		expect(mcp_with("remove_shopping_list_item", obj("item_id", item_id), b), "done", j_boolean(0));
		expect(mcp_with("list_shopping_list_items", obj("list_id", list_id), a), "items", j_array());
		count_is(j_get(mcp_with("list_shopping_list_items", pair("list_id", list_id, "removed", j_text("removed")), a), "items"), 1);
		mcp_with("restore_shopping_list_item", obj("item_id", item_id), a);
		expect(mcp_with("get_shopping_list_item", obj("item_id", item_id), b), "removed_at", j_nothing());
		let newer = mcp_with("create_shopping_list_item", pair("list_id", list_id, "name", j_text("Pear")), b);
		let page = mcp_with("list_shopping_list_items", pair("list_id", list_id, "limit", j_number(1)), a);
		expect(page, "next_before_id", j_get(newer, "id"));
		expect(
			mcp_with("list_shopping_list_items", pair("list_id", list_id, "before_id", j_get(page, "next_before_id")), a),
			"items.0.id", item_id
		);
		mcp_with("remove_shopping_list_member", pair("list_id", list_id, "user_id", j_number(2)), a);
		rejected_with("get_shopping_list_item", obj("item_id", item_id), b);
		expect(mcp_with("delete_shopping_list", obj("list_id", list_id), a), "success", j_boolean(1));
		finish_case();
	}
	if begin_case("native / MCP inventory, partial and full consumption, nested containers, cycle prevention and detachment") {
		setup();
		let token = access(authorize("inventory:read inventory:write", cookie));
		let container_id = j_get(mcp_with("create_inventory_container", obj("name", j_text("Kitchen")), token), "id");
		let child = mcp_with("create_inventory_container", pair("name", j_text("Box"), "parent_container_id", container_id), token);
		rejected_with(
			"update_inventory_container",
			pair("container_id", container_id, "changes", obj("parent_container_id", j_get(child, "id"))),
			token
		);
		let item_id = j_get(
			mcp_with("create_inventory_item", add(json("{\"name\":\"Apples\",\"quantity\":3}"), "container_id", container_id), token),
			"id"
		);
		expect(
			mcp_with("get_inventory_container", obj("container_id", container_id), token),
			"child_containers.0.id", j_get(child, "id")
		);
		matches(
			mcp_with("list_inventory_containers", obj("parent_container_id", j_nothing()), token),
			"containers", json("[{\"available_item_count\":1,\"child_container_count\":1}]")
		);
		expect(
			mcp_with("update_inventory_item", pair("item_id", item_id, "changes", obj("notes", j_text("green"))), token),
			"notes", j_text("green")
		);
		rejected_with("consume_inventory_item", pair("item_id", item_id, "quantity", j_number(-1)), token);
		expect(mcp_with("consume_inventory_item", pair("item_id", item_id, "quantity", json("1.25")), token), "quantity", json("1.75"));
		check(
			m_len(text_at(mcp_with("consume_inventory_item", obj("item_id", item_id), token), "consumed_at")) > 0,
			"Expected a non-empty value"
		);
		rejected_with("consume_inventory_item", obj("item_id", item_id), token);
		expect(mcp_with("list_inventory_items", 0, token), "items", j_array());
		expect(mcp_with("list_inventory_items", obj("status", j_text("consumed")), token), "items.0.id", item_id);
		mcp_with("delete_inventory_container", obj("container_id", container_id), token);
		expect(mcp_with("get_inventory_item", obj("item_id", item_id), token), "container_id", j_nothing());
		expect(mcp_with("get_inventory_container", obj("container_id", j_get(child, "id")), token), "parent_container_id", j_nothing());
		expect(mcp_with("delete_inventory_item", obj("item_id", item_id), token), "success", j_boolean(1));
		finish_case();
	}
	if begin_case("native / MCP receipt imports bind images to a grant, roll back and replay, and preserve inventory when deleted") {
		setup();
		connect_mcp(0);
		let limited = access(authorize("receipts:write receipts:read", cookie));
		let upload = prepare_image(mcp_token);
		let png = favicon();
		put_image(upload, raw("invalid bytes"), 400);
		put_image(upload, png, 200);
		put_image(upload, png, 401);
		let image = obj("image_id", j_get(upload, "image_id"));
		rejected_with("get_uploaded_receipt_image", image, limited);
		rejected_with("create_receipt", market_purchase(), limited);
		let input = merge(market_purchase(), image);
		let bad = json("{\"product_id\":999,\"quantity\":1,\"unit\":\"kg\"}");
		rejected("create_receipt", replace(input, "lines", two(at(input, "lines.0"), bad)));
		equal(get("/api/products"), j_array());
		equal(get("/api/receipts"), j_array());
		check_image(mcp_token, "get_uploaded_receipt_image", image, png);
		let receipt = mcp("create_receipt", input);
		matches(receipt, "totals", json("{\"calculated_total\":5,\"reported_total\":5.2,\"difference\":0.2}"));
		expect(receipt, "receipt_items.0.product.name", j_text("Milk"));
		let ref = obj("receipt_id", j_get(receipt, "id"));
		equal(mcp("create_receipt", backwards_fields(input)), receipt);
		rejected("create_receipt", replace(input, "currency", j_text("USD")));
		rejected("get_uploaded_receipt_image", image);
		let product_id = at(receipt, "receipt_items.0.product.id");
		let query = json("{\"query\":\"milk\",\"barcode\":\"123\"}");
		count_is(j_get(mcp("search_products", query), "products"), 1);
		count_is(j_get(mcp("list_receipts", obj("store_name", j_text("mark"))), "receipts"), 1);
		expect(mcp("list_receipt_groups", 0), "groups", j_array());
		count_is(j_get(mcp("get_receipt", ref), "receipt_items"), 1);
		check_image(mcp_token, "get_receipt_image", ref, png);
		let update = mcp("update_receipt", replace(ref, "changes", obj("total_amount", j_number(5))));
		expect(update, "totals.warnings", j_array());
		let extra = replace(ref, "idempotency_key", j_text(new_key()));
		let line = json("{\"quantity\":0.5,\"unit\":\"kg\",\"line_total\":-0.5}");
		add(extra, "lines", one(add(line, "product_id", product_id)));
		let full = mcp_with("add_receipt_lines", extra, limited);
		expect(full, "totals.calculated_total", json("4.5"));
		equal(mcp_with("add_receipt_lines", extra, limited), full);
		let line_id = at(full, "receipt_items.1.id");
		mcp("update_receipt_line", pair("line_id", line_id, "changes", obj("line_total", j_nothing())));
		expect(mcp("get_receipt", ref), "totals.calculated_total", j_nothing());
		let stock = pair("name", j_text("Milk"), "product_id", product_id);
		let item = mcp("create_inventory_item", add(stock, "receipt_item_id", line_id));
		let item_ref = obj("item_id", j_get(item, "id"));
		mcp("delete_receipt_line", obj("line_id", line_id));
		expect(mcp("get_inventory_item", item_ref), "receipt_item_id", j_nothing());
		let changes = obj("receipt_item_id", at(receipt, "receipt_items.0.id"));
		mcp("update_inventory_item", replace(item_ref, "changes", changes));
		let next = prepare_image(mcp_token);
		put_image(next, png, 200);
		expect(mcp("replace_receipt_image", replace(ref, "image_id", j_get(next, "image_id"))), "image_attached", j_boolean(1));
		expect(mcp("remove_receipt_image", ref), "success", j_boolean(1));
		expect(mcp("delete_receipt", ref), "success", j_boolean(1));
		expect(mcp("get_inventory_item", item_ref), "receipt_item_id", j_nothing());
		equal(get("/api/receipt-items"), j_array());
		finish_case();
	}
	if begin_case("native / MCP image transport handles the full 10 MiB without exceeding the JSON buffer and revocation invalidates links") {
		setup();
		let auth = connect_mcp(0);
		let upload = prepare_image(mcp_token);
		let limit = 10485760;
		let bytes = h_take(limit + 1);
		let i = 0;
		while i < limit {
			store64(bytes + i, 0x2a2a2a2a2a2a2a2a);
			i = i + 8;
		}
		let png = favicon();
		h_copy(bytes, j_value(png), j_first(png));
		put_image(upload, binary(bytes, limit + 1), 413);
		let full = binary(bytes, limit);
		put_image(upload, full, 200);
		check_image(mcp_token, "get_uploaded_receipt_image", obj("image_id", j_get(upload, "image_id")), full);
		let pending = prepare_image(mcp_token);
		let revoke = pair("client_id", j_get(auth, "client_id"), "token", j_text(mcp_token));
		require_status(form("/oauth/revoke", revoke, 0), 200);
		put_image(pending, binary(bytes, 40), 401);
		finish_case();
	}
	if begin_case("native / user removal cascades to memberships, sessions, API keys, OAuth grants and pending upload links") {
		setup();
		let other = other_member();
		let key = http("POST", "/api/auth/api-keys", obj("name", j_text("test")), cookie_header(other), 201);
		create("/api/shopping-lists/1/members", json("{\"username\":\"other\",\"role\":\"editor\"}"));
		create("/api/todo-lists/1/members", json("{\"username\":\"other\",\"role\":2}"));
		let token = access(authorize(0, other));
		let pending = prepare_image(token);
		let saved = prepare_image(token);
		let png = favicon();
		put_image(saved, png, 200);
		api("DELETE", "/api/users/1", 0, 400);
		remove("/api/users/2");
		http("GET", "/api/auth/session", 0, cookie_header(other), 401);
		http("GET", "/api/groups", 0, bearer(text_at(key, "key")), 401);
		put_image(pending, png, 401);
		require_status(rpc(token, "tools/list", j_object()), 401);
		count_is(j_get(get("/api/shopping-lists/1"), "members"), 1);
		count_is(j_get(get("/api/todo-lists/1"), "members"), 1);
		finish_case();
	}
	return 0;
}
