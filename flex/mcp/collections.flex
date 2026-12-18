import "catalog.flex";

fn mcp_success(result) {
	if !result { return 0; }
	return j_parse("{\"success\":true}");
}

fn mcp_match(name, raw, args) {
	let id = word(raw, 0);
	let before = j_integer(args, "before_id");
	if (before && id >= before) || !raw_visible(name, raw) { return 0; }
	let query = field(args, "query");
	if m_eq(name, "receipts") {
		query = field(args, "store_name");
		if j_get(args, "from") && timestamp(word(raw, 3)) < timestamp(field(args, "from")) { return 0; }
		if j_get(args, "to") && timestamp(word(raw, 3)) > timestamp(field(args, "to")) { return 0; }
	}
	if m_len(query) && !text_matches(raw_field(name, raw, main_field(name)), query, 1) { return 0; }
	if m_eq(name, "products") && m_len(field(args, "barcode")) && !m_eq(word(raw, 4), field(args, "barcode")) { return 0; }
	if m_eq(name, "shoppinglists") && j_get(args, "hidden") && truth(args, "hidden") != word(member_raw(name, id, user_id()), 3) { return 0; }
	if m_eq(name, "shopping_list_items") {
		if word(raw, 1) != j_integer(args, "list_id") { return 0; }
		if j_get(args, "done") && truth(args, "done") != word(raw, 8) { return 0; }
		let filter = field(args, "removed");
		if !m_eq(filter, "all") && m_eq(filter, "removed") != !!word(raw, 7) { return 0; }
	}
	if m_eq(name, "inventory_items") {
		let filter = field(args, "status");
		if !m_eq(filter, "all") && m_eq(filter, "consumed") != !!word(raw, 10) { return 0; }
	}
	let col = first(args);
	while col {
		if contains_word("group_id container_id parent_container_id ingredient_id product_id", key(col)) {
			if raw_field(name, raw, key(col)) != j_value(col) { return 0; }
		}
		col = next(col);
	}
	return 1;
}

fn container_info(row, detail) {
	if !row { return missing(); }
	let id = ident(row);
	let rows = scan("inventory_containers");
	let children = j_array();
	let total = 0;
	let i = 0;
	while i < count(rows) {
		let child = at(rows, i);
		if word(child, 2) == id {
			total = total + 1;
			if detail { j_add(children, 0, record("inventory_containers", child)); }
		}
		i = i + 1;
	}
	if detail { j_add(row, "child_containers", children); return row; }
	j_add(row, "child_container_count", j_number(total));
	rows = scan("inventory_items");
	i = 0;
	total = 0;
	while i < count(rows) {
		let item = at(rows, i);
		if word(item, 5) == id && !word(item, 10) { total = total + 1; }
		i = i + 1;
	}
	j_add(row, "available_item_count", j_number(total));
	return row;
}

fn mcp_page(name, label, args) {
	if m_eq(name, "shopping_list_items") && !member_raw(name, j_integer(args, "list_id"), user_id()) { return missing(); }
	let rows = scan(name);
	let out = j_object();
	let values = j_add(out, label, j_array());
	let n = 0;
	let last = 0;
	let i = count(rows);
	while i && !problem {
		i = i - 1;
		let raw = at(rows, i);
		if mcp_match(name, raw, args) {
			if n >= j_integer(args, "limit") {
				j_add(out, "next_before_id", j_number(last));
				return out;
			}
			let row = record(name, raw);
			if m_eq(name, "inventory_containers") { row = container_info(row, 0); }
			else { row = with_references(name, row); }
			j_add(values, 0, row);
			n = n + 1;
			last = word(raw, 0);
		}
	}
	j_add(out, "next_before_id", nothing());
	return out;
}

fn mcp_shopping(tool, args) {
	let lists = "shoppinglists";
	let items = "shopping_list_items";
	let id = j_integer(args, "list_id");
	let item = j_integer(args, "item_id");
	let user = j_integer(args, "user_id");
	if m_eq(tool, "list_shopping_lists") { return mcp_page(lists, "shopping_lists", args); }
	if m_eq(tool, "list_shopping_list_items") { return mcp_page(items, "items", args); }
	if m_eq(tool, "get_shopping_list") { return list_detail(lists, id); }
	if m_eq(tool, "get_shopping_list_item") {
		let row = get(items, item);
		if !visible(items, row) { return missing(); }
		return with_references(items, row);
	}
	if m_eq(tool, "create_shopping_list") { return change(lists, 0, args); }
	if m_eq(tool, "rename_shopping_list") || m_eq(tool, "set_shopping_list_visibility") {
		if !change(lists, id, project_fields(args, "name hidden")) { return 0; }
		return list_detail(lists, id);
	}
	if m_eq(tool, "delete_shopping_list") { return mcp_success(delete_resource(lists, id)); }
	if m_eq(tool, "create_shopping_list_item") {
		let body = project_fields(args, resource_info(items, "writable"));
		j_add(body, "shopping_list_id", j_number(id));
		return change(items, 0, body);
	}
	if m_eq(tool, "update_shopping_list_item") { return change(items, item, j_get(args, "changes")); }
	if m_eq(tool, "remove_shopping_list_item") || m_eq(tool, "restore_shopping_list_item") {
		let body = j_object();
		j_add(body, "removed", boolean(starts(tool, "remove_")));
		return change(items, item, body);
	}
	if m_eq(tool, "list_shopping_list_members") {
		let row = list_detail(lists, id);
		if !row { return 0; }
		let out = j_object();
		j_add(out, "members", j_get(row, "members"));
		return out;
	}
	if m_eq(tool, "share_shopping_list") { return membership(lists, id, 0, "POST", project_fields(args, "username role")); }
	if m_eq(tool, "set_shopping_list_member_role") { return membership(lists, id, user, "PATCH", project_fields(args, "role")); }
	if m_eq(tool, "remove_shopping_list_member") { return mcp_success(membership(lists, id, user, "DELETE", j_object())); }
	return missing();
}

fn consume_item(id, args) {
	let row = get("inventory_items", id);
	if !row { return missing(); }
	if m_len(field(row, "consumed_at")) { return fail(409, "Inventory item is already consumed"); }
	let body = j_object();
	let amount = 0;
	if j_get(args, "quantity") { amount = scaled(field(args, "quantity"), 6); }
	let remaining = scaled(field(row, "quantity"), 6) - amount;
	if amount && remaining > 0 { j_add(body, "quantity", j_new(6, fixed_text(remaining, 1000000, 6))); }
	else { j_add(body, "consumed_at", j_text(now_iso())); }
	return change("inventory_items", id, body);
}

fn mcp_inventory(tool, args) {
	let items = "inventory_items";
	let boxes = "inventory_containers";
	let id = j_integer(args, "item_id");
	let box = j_integer(args, "container_id");
	if m_eq(tool, "list_inventory_items") { return mcp_page(items, "items", args); }
	if m_eq(tool, "get_inventory_item") {
		let row = get(items, id);
		if !row { return missing(); }
		return with_references(items, row);
	}
	if m_eq(tool, "create_inventory_item") { return change(items, 0, args); }
	if m_eq(tool, "update_inventory_item") { return change(items, id, j_get(args, "changes")); }
	if m_eq(tool, "consume_inventory_item") { return consume_item(id, args); }
	if m_eq(tool, "delete_inventory_item") { return mcp_success(delete_resource(items, id)); }
	if m_eq(tool, "list_inventory_containers") { return mcp_page(boxes, "containers", args); }
	if m_eq(tool, "get_inventory_container") { return container_info(get(boxes, box), 1); }
	if m_eq(tool, "create_inventory_container") { return change(boxes, 0, args); }
	if m_eq(tool, "update_inventory_container") { return change(boxes, box, j_get(args, "changes")); }
	if m_eq(tool, "delete_inventory_container") { return mcp_success(delete_resource(boxes, box)); }
	return missing();
}
