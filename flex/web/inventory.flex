import "receipts.flex";

fn inventory_path(id, mode) {
	let path = m_cat("/inventory?mode=", mode);
	if id { path = m_cat(path, m_cat("&container_id=", m_int(id))); }
	if m_len(web_get("q")) { path = m_cat(path, m_cat("&q=", enc_url_component(web_get("q")))); }
	return path;
}

fn inventory_item_line(parent, raw) {
	let row = record("inventory_items", raw);
	let path = detail_route("inventory_items", ident(row));
	let line = box(parent, "record stock-item");
	let main = link(line, 0, path, "row-main");
	move_handle(main, "inventory-items", ident(row));
	node(main, "strong", "row-title", field(row, "name"));
	let detail = box(main, "actions");
	node(detail, "small", "quantity", item_quantity(row));
	if word(raw, 10) {
		label(detail, "Consumed");
		moment(detail, word(raw, 10), "date");
		if can("inventory:write") { toggle_action(line, m_cat("/api", path), "consumed_at", "", "Restore"); }
	} else {
		if word(raw, 9) {
			label(detail, "Expires");
			let day = moment(detail, word(raw, 9), "date");
			if timestamp(word(raw, 9)) < wall_ms() { ui_class(day, "overdue"); }
		}
		if can("inventory:write") { toggle_action(line, m_cat("/api", path), "consumed_at", now_iso(), "Consume"); }
	}
	return line;
}

fn inventory_count(parent, branch) {
	let text = m_cat(field(branch, "item_count"), " items");
	if j_integer(branch, "item_count") == 1 { text = "1 item"; }
	return node(parent, "span", "pill", text);
}

fn inventory_tools(parent, branch) {
	let id = field(branch, "id");
	let links = box(parent, "actions stock-tools");
	if !can("inventory:write") { return link(links, "Details", m_cat("/inventory-containers/", id), "text-link"); }
	link(links, "Edit", m_cat("/inventory-containers/", id), "text-link");
	link(links, "+ Item", m_cat("/inventory-items/new?container_id=", id), "text-link");
	link(links, "+ Container", m_cat("/inventory-containers/new?parent_container_id=", id), "text-link");
	return links;
}

fn inventory_details(parent, branch, depth) {
	let id = ident(branch);
	let path = inventory_path(id, inventory_mode());
	let details = node(parent, "details", "stock-branch", 0);
	attr(details, "data-branch", m_int(id));
	if depth <= 1 || m_len(web_get("q")) { attr(details, "open", ""); }
	let row = node(details, "summary", "stock-folder", 0);
	move_handle(row, "inventory-containers", id);
	drop_area(row, "container", id);
	icon(row, "folder");
	node(row, "strong", "row-title", field(branch, "name"));
	inventory_count(row, branch);
	let body = box(details, "stock-body");
	let links = inventory_tools(body, branch);
	link(links, "Browse →", path, "text-link");
	if m_len(field(branch, "notes")) { note(body, field(branch, "notes")); }
	if depth < 4 && ui_count < 1300 { inventory_content(body, branch, depth); }
	else if first(j_get(branch, "children")) || first(j_get(branch, "items")) { link(body, "Show contents →", path, "text-link"); }
	return details;
}

// The root is paged. Inline subtrees have a node budget and a link that
// opens the same branch as a paged root, independent of the stored depth.
fn inventory_content(parent, branch, depth) {
	let child = first(j_get(branch, "children"));
	let items = first(j_get(branch, "items"));
	let query = m_len(trim(web_get("q")));
	let total = j_integer(branch, "direct_count");
	let current = child;
	while current {
		if !query || j_integer(j_value(current), "item_count") { total = total + 1; }
		current = next(current);
	}
	let page = 1;
	let limit = 5;
	if !depth {
		limit = 12;
		page = page_number(total, limit);
	}
	let start = (page - 1) * limit;
	let end = start + limit;
	let index = 0;
	while child && index < end && (!depth || ui_count < 1300) && !problem {
		let row = j_value(child);
		if !query || j_integer(row, "item_count") {
			if index >= start { inventory_details(parent, row, depth + 1); }
			index = index + 1;
		}
		child = next(child);
	}
	while items && index < end && (!depth || ui_count < 1300) && !problem {
		if index >= start { inventory_item_line(parent, j_value(items)); }
		index = index + 1;
		items = next(items);
	}
	if !depth {
		if !total { empty_state(parent, "No items or containers match this view."); }
		pager(parent, total, page, limit);
	} else if index < total {
		link(parent, "View all →", inventory_path(ident(branch), inventory_mode()), "text-link");
	}
	return parent;
}

fn inventory_page(parent) {
	let branch = inventory_tree();
	if !branch { return 0; }
	let mode = inventory_mode();
	let id = 0;
	if m_len(web_get("container_id")) {
		id = m_number(web_get("container_id"));
		if id <= 0 { return field_error("container_id"); }
		while branch && ident(branch) != id { branch = next(branch); }
		if !branch { return missing(); }
	}
	let head = heading(parent, "Inventory");
	let tools = box(head, "actions");
	if id { inventory_tools(tools, branch); }
	else if can("inventory:write") {
		link(tools, "+ Container", "/inventory-containers/new", "button quiet");
		add_link(tools, "inventory_items");
	}
	section_tabs(parent, "inventory_items");
	let filters = box(parent, "stock-filters");
	let modes = box(filters, "actions");
	let choice = first(split("active consumed all", 32));
	while choice {
		let value = j_value(choice);
		let class = "button quiet small";
		if m_eq(value, mode) { class = "button primary small"; }
		link(modes, field_label(value), inventory_path(id, value), class);
		choice = next(choice);
	}
	search_box(filters, "Search inventory items");
	let card = box(parent, "card stock");
	let target = box(card, "card-heading stock-folder");
	drop_area(target, "container", id);
	if id {
		let up = j_integer(branch, "parent_container_id");
		link(target, "← Up", inventory_path(up, mode), "text-link");
		title(target, field(branch, "name"));
	} else { title(target, "All locations"); }
	inventory_count(target, branch);
	if id && m_len(field(branch, "notes")) { note(card, field(branch, "notes")); }
	return inventory_content(card, branch, 0);
}
