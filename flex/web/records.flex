import "inventory.flex";

fn section_tabs(parent, name) {
	if contains_word("products ingredients product_links product_stats", name) {
		let paths = "/products|Products|/ingredients|Ingredients|/product-links|Links";
		if api_visible("GET", "/api/product-stats") { paths = m_cat(paths, "|/products/stats|Statistics"); }
		return tabs(parent, paths);
	}
	if contains_word("inventory_items inventory_containers expirations", name) {
		return tabs(parent, "/inventory|Tree|/inventory-items|Items|/inventory-containers|Containers|/inventory/expirations|Expirations");
	}
	if contains_word("receipts groups receipt_items", name) {
		return tabs(parent, "/receipts|Receipts|/groups|Groups|/receipt-items|Items");
	}
	if contains_word("recipes recipe_ingredients meal_plan_items", name) {
		return tabs(parent, "/recipes|Recipes|/meal-plan-items|Meal plan|/recipe-ingredients|Ingredients");
	}
	if contains_word("location_points tracks", name) { return tabs(parent, "/locations|Places|/tracks|Tracks"); }
	if contains_word("external_integrations import_schedules jobs", name) {
		return tabs(parent, "/integrations|Integrations|/import-schedules|Schedules|/jobs|Jobs");
	}
	if contains_word("clients projects", name) && can("clients:read") && can("projects:read") { return tabs(parent, "/projects|Projects|/clients|Clients"); }
	if contains_word("time_entries", name) { return tabs(parent, "/time|Timer|/time-entries|History|/time/overview|Reports"); }
	if is_list_item(name) || is_list(name) {
		if shopping(name) { return tabs(parent, "/shoppinglist|Board|/shopping-list-items|Items|/shopping-lists|Lists"); }
		return tabs(parent, "/todos|Board|/todo-lists|Lists");
	}
	return 0;
}

fn job_status(n) {
	if n == 1 { return "Pending"; }
	if n == 2 { return "Running"; }
	if n == 3 { return "Completed"; }
	return "Failed";
}

fn row_summary(name, row) {
	if m_eq(name, "products") { return field(row, "category"); }
	if m_eq(name, "ingredients") { return field(row, "default_unit"); }
	if m_eq(name, "product_links") { return field(row, "url"); }
	if m_eq(name, "users") { return field(row, "username"); }
	if m_eq(name, "projects") && can("clients:read") { return field(get("clients", j_integer(row, "client_id")), "name"); }
	if m_eq(name, "inventory_items") { return field(get("inventory_containers", j_integer(row, "container_id")), "name"); }
	if m_eq(name, "receipts") { return field(get("groups", j_integer(row, "group_id")), "name"); }
	if m_eq(name, "recipes") { return field(row, "description"); }
	if m_eq(name, "location_points") { return m_cat(field(row, "latitude"), m_cat(", ", field(row, "longitude"))); }
	if m_eq(name, "tracks") { return field(row, "activity_type"); }
	if m_eq(name, "jobs") { return job_status(j_integer(row, "status")); }
	if m_eq(name, "meal_plan_items") { return field(row, "status"); }
	if m_eq(name, "external_integrations") || m_eq(name, "import_schedules") {
		if j_integer(row, "status") == 1 { return "Active"; }
		return "Paused";
	}
	return field(row, "notes");
}

fn record_line(parent, name, row) {
	if is_list_item(name) { return list_item(parent, name, row); }
	if m_eq(name, "time_entries") { return time_row(parent, row); }
	let line = link(parent, 0, detail_route(name, ident(row)), "record");
	let main = box(line, "row-main");
	node(main, "strong", "row-title", record_title(name, row));
	let sub = row_summary(name, row);
	if m_len(sub) { node(main, "small", "muted ellipsis", sub); }
	if m_len(field(row, "quantity")) { node(line, "span", "quantity", item_quantity(row)); }
	if m_len(field(row, "archived_at")) { node(line, "span", "pill", "Archived"); }
	if m_len(field(row, "consumed_at")) { node(line, "span", "pill", "Consumed"); }
	else if m_len(field(row, "expires_at")) {
		let el = moment(line, field(row, "expires_at"), "date");
		if timestamp(field(row, "expires_at")) < wall_ms() { ui_class(el, "overdue"); }
	}
	if m_eq(name, "receipts") {
		moment(line, field(row, "purchased_at"), "date");
		node(line, "strong", "number", receipt_amount(row));
	}
	if m_eq(name, "receipt_items") && m_len(field(row, "line_total")) { node(line, "strong", "number", cents_text(scaled(field(row, "line_total"), 2))); }
	if m_eq(name, "users") { node(line, "span", "pill", profile_label(field(user_access_details(row), "access_profile"))); }
	if m_eq(name, "meal_plan_items") { moment(line, field(row, "planned_date"), "day"); }
	if m_eq(name, "jobs") { moment(line, field(row, "created_at"), "datetime"); }
	if m_eq(name, "recipes") && j_integer(row, "servings") { node(line, "small", "muted", m_cat(field(row, "servings"), " servings")); }
	icon(line, "arrow");
	return line;
}

fn map_card(parent, track) {
	let card = box(parent, "card map");
	let top = card_heading(card, "Map", 0);
	let canvas = node(card, "canvas", 0, 0);
	attr(canvas, "aria-label", "Saved places and tracks");
	attr(canvas, "tabindex", "0");
	let api = "/api/location-points?limit=500";
	let add = "/location-points/new";
	if track {
		api = m_cat("/api/tracks/", m_int(ident(track)));
		add = m_cat(add, m_cat("?track_id=", field(track, "id")));
		if !may_edit("tracks", track) { add = ""; }
	} else {
		if m_eq(web_get("kind"), "places") { api = m_cat(api, "&kind=places"); }
		if m_eq(web_get("kind"), "tracks") { api = m_cat(api, "&kind=tracks"); }
	}
	if !can("locations:write") { add = ""; }
	attr(canvas, "data-map", api);
	attr(canvas, "data-add", add);
	attr(node(top, "button", "quiet small", "Fit"), "data-map-action", "fit");
	attr(node(top, "button", "quiet small", "−"), "data-map-action", "out");
	attr(node(top, "button", "quiet small", "+"), "data-map-action", "in");
	let controls = box(card, "actions");
	attr(node(controls, "button", "quiet small", "Show street map"), "data-map-action", "tiles");
	let hint = "Select a point to view its details.";
	if m_len(add) { hint = "Select a point or click the map to add a place."; }
	attr(node(controls, "span", "muted", hint), "data-map-note", "");
	let attribution = link(controls, "© OpenStreetMap contributors", "https://www.openstreetmap.org/copyright", "muted");
	attr(attribution, "rel", "noopener noreferrer");
	attr(attribution, "target", "_blank");
	attr(attribution, "hidden", "");
	return card;
}

fn related(parent, name, col, id) {
	if !resource_allowed(name, 0) { return 0; }
	let card = box(parent, "card");
	let path = route(name);
	let filter = m_cat("?", m_cat(col, m_cat("=", m_int(id))));
	let head = card_heading(card, resource_info(name, "title"), m_cat(path, filter));
	let writable = can_add(name);
	if is_list_item(name) { writable = list_access(name, id, user_id(), member_raw(name, id, user_id()), 3); }
	if m_eq(name, "location_points") { writable = may_edit("tracks", get("tracks", id)); }
	if writable && !m_eq(name, "time_entries") {
		link(head, "+ Add", m_cat(path, m_cat("/new", filter)), "text-link");
	}
	if m_eq(name, "todos") { return todo_feed(card, get("todo_lists", id), select_rows(name, 0), 0); }
	if m_eq(name, "receipts") { return related_receipts(card, id, m_cat(path, filter)); }
	let rows = scan(name);
	let n = count(rows);
	let i = 0;
	let index = flexdb_column_index(table(name), col);
	while n && i < 6 {
		n = n - 1;
		let raw = at(rows, n);
		if word(raw, index) == id && raw_visible(name, raw) {
			record_line(card, name, record(name, raw));
			i = i + 1;
		}
	}
	if !i { empty_state(card, "No linked records."); }
	return card;
}

fn picture_tile(parent, path, caption, editable) {
	let tile = box(parent, "picture-tile");
	let full = link(tile, 0, path, "open-picture");
	attr(full, "target", "_blank");
	attr(full, "rel", "noopener");
	let image = node(full, "img", 0, 0);
	attr(image, "src", path);
	attr(image, "alt", caption);
	attr(image, "loading", "lazy");
	if editable {
		let del = action(tile, path, "DELETE", "Remove", "danger small");
		attr(del, "data-confirm", "Remove this picture?");
	}
	return tile;
}

fn picture_card(parent, name, row) {
	let editable = may_edit(name, row);
	let caption = record_title(name, row);
	let many = has_gallery(name);
	let path = m_cat("/api", m_cat(detail_route(name, ident(row)), "/picture"));
	if many { path = m_cat(path, "s"); }
	let card = box(parent, "card");
	let title = "Picture";
	if many { title = "Pictures"; }
	card_heading(card, title, 0);
	let btn = "Upload";
	if many {
		let images = gallery(name, ident(row));
		let count = array_len(images);
		let page = page_number(count, 12);
		let image = first(images);
		let i = 0;
		let grid = 0;
		if count { grid = box(card, "gallery"); }
		while image && i < page * 12 {
			if i >= (page - 1) * 12 { picture_tile(grid, m_cat(path, m_cat("/", field(image, "id"))), caption, editable); }
			i = i + 1;
			image = next(image);
		}
		pager(card, count, page, 12);
	} else if j_integer(row, "picture_file_id") {
		picture_tile(box(card, "gallery"), path, caption, editable);
		btn = "Replace";
	}
	if editable {
		let upload = form(card, path, "POST", "inline upload");
		attr(upload, "data-upload", "");
		let pick = required(input(upload, "file", "file", 0, 0));
		attr(pick, "aria-label", title);
		attr(pick, "accept", "image/png,image/jpeg,image/gif,image/webp,image/avif");
		if many { attr(pick, "multiple", ""); }
		submit(upload, btn, "quiet");
	}
	return card;
}

fn passkey_card(parent, id, own) {
	let card = box(parent, "card");
	let top = card_heading(card, "Passkeys", 0);
	let path = m_cat("/api/users/", m_int(id));
	if own {
		path = "/api/auth/passkeys";
		if fido { attr(node(top, "button", "quiet small", "Add passkey"), "data-passkey", "add"); }
	} else {
		if fido && id != user_id() {
			let invite = form(card, m_cat(path, "/invite"), "POST", "stack");
			share_choices(invite, id);
			submit(invite, "Create invite", "quiet small");
		}
		path = m_cat(path, "/passkeys");
	}
	let keys = manage_passkeys(id, 0, "GET", 0);
	let total = array_len(keys);
	let page = named_page("passkeys_page", total, 15);
	let key = page_first(keys, page, 15);
	let i = 0;
	while key && i < 15 {
		let line = box(card, "list-item");
		let main = box(line, "row-main");
		node(main, "strong", "row-title", m_cat("Passkey #", field(key, "id")));
		moment(main, field(key, "created_at"), "datetime");
		let url = m_cat(path, m_cat("/", field(key, "id")));
		attr(action(line, url, "DELETE", "Revoke", "danger small"), "data-confirm", "Revoke this passkey and sign out its sessions?");
		key = next(key);
		i = i + 1;
	}
	if !i { empty_state(card, "No passkeys registered."); }
	named_pager(card, "passkeys_page", total, page, 15);
	return card;
}

fn related_sections(parent, name, row) {
	if m_eq(name, "users") { passkey_card(parent, ident(row), 0); }
	if has_gallery(name) || has_picture(name) { picture_card(parent, name, row); }
	let id = ident(row);
	if m_eq(name, "receipts") { related(parent, "receipt_items", "receipt_id", id); }
	if m_eq(name, "groups") { related(parent, "receipts", "group_id", id); }
	if m_eq(name, "receipt_items") { related(parent, "inventory_items", "receipt_item_id", id); }
	if m_eq(name, "ingredients") { related(parent, "products", "ingredient_id", id); }
	if m_eq(name, "products") {
		related(parent, "product_links", "product_id", id);
		related(parent, "inventory_items", "product_id", id);
		related(parent, "receipt_items", "product_id", id);
	}
	if m_eq(name, "inventory_containers") {
		related(parent, "inventory_containers", "parent_container_id", id);
		related(parent, "inventory_items", "container_id", id);
	}
	if m_eq(name, "recipes") {
		related(parent, "recipe_ingredients", "recipe_id", id);
		related(parent, "meal_plan_items", "recipe_id", id);
	}
	if m_eq(name, "clients") { related(parent, "projects", "client_id", id); }
	if m_eq(name, "projects") { related(parent, "time_entries", "project_id", id); }
	if m_eq(name, "tracks") { map_card(parent, row); related(parent, "location_points", "track_id", id); }
	if m_eq(name, "import_schedules") { related(parent, "jobs", "schedule_id", id); }
	if is_list(name) {
		manage_list(parent, name, row);
		related(parent, item_table(name), list_key(name), id);
	}
	return 0;
}

fn can_add(name) {
	if m_eq(name, "receipt_items") && !can("products:read") { return 0; }
	if is_list_item(name) {
		let rows = scan(member_table(name));
		let i = 0;
		while i < count(rows) {
			let member = at(rows, i);
			if list_access(name, word(member, 0), user_id(), member, 3) { return 1; }
			i = i + 1;
		}
		return 0;
	}
	if m_eq(name, "external_integrations") { return api_visible("POST", "/api/external-integrations/clockify"); }
	return api_visible("POST", m_cat("/api", route(name)));
}

fn record_actions(parent, name, row) {
	let path = m_cat("/api", detail_route(name, ident(row)));
	let controls = box(parent, "actions");
	if m_eq(name, "time_entries") {
		if !m_len(field(row, "ended_at")) { action(controls, m_cat(path, "/stop"), "POST", "Stop timer", "primary"); }
		let pin = action(controls, "/api/time-quick-actions", "PUT", "Pin quick action", "quiet");
		hidden(pin, "project_id", field(row, "project_id"));
		hidden(pin, "description", field(row, "description"));
	}
	if m_eq(name, "clients") || m_eq(name, "projects") {
		if m_len(field(row, "archived_at")) { toggle_action(controls, path, "archived_at", "", "Restore"); }
		else { toggle_action(controls, path, "archived_at", now_iso(), "Archive"); }
	}
	if m_eq(name, "inventory_items") {
		if m_len(field(row, "consumed_at")) { toggle_action(controls, path, "consumed_at", "", "Restore"); }
		else { toggle_action(controls, path, "consumed_at", now_iso(), "Mark consumed"); }
	}
	if m_eq(name, "projects") && can("time:write") && count(scan(name)) > 1 {
		let merge = form(controls, m_cat(path, "/merge"), "POST", "inline");
		attr(merge, "data-confirm", "Move all time entries here and archive the source project?");
		let sel = ref_select(merge, "project_id", "", 1);
		attr(sel, "name", "source_id");
		attr(sel, "data-merge-target", field(row, "id"));
		attr(sel, "aria-label", "Source project");
		submit(merge, "Merge into this project", "quiet");
	}
	if api_visible("DELETE", path) && (!m_eq(name, "users") || ident(row) != user_id()) {
		let dest = route(name);
		if m_eq(name, "time_entries") && m_len(web_get("week")) { dest = calendar_return(); }
		remove_action(controls, path, dest);
	}
	return controls;
}

fn record_page(parent, name, part) {
	if !api_visible("GET", m_cat("/api", route(name))) { return denied(); }
	let text = resource_info(name, "title");
	if part {
		if next(part) { return missing(); }
		if m_eq(name, "time_entries") && m_len(web_get("week")) {
			let back = calendar_return();
			if !back { return 0; }
			link(parent, "← Week calendar", back, "text-link");
		} else { link(parent, m_cat("← ", text), route(name), "text-link"); }
		if m_eq(j_value(part), "new") && can_add(name) {
			heading(parent, m_cat("New ", resource_info(name, "singular")));
			if m_eq(name, "external_integrations") { return integration_form(parent, 0); }
			if m_eq(name, "import_schedules") { return schedule_form(parent, 0); }
			return edit_form(box(parent, "card"), name, 0);
		}
		let id = m_number(j_value(part));
		let row = get(name, id);
		if !visible(name, row) { return missing(); }
		heading(parent, record_title(name, row));
		if m_eq(name, "external_integrations") { return integration_form(parent, row); }
		if m_eq(name, "import_schedules") { return schedule_form(parent, row); }
		if m_eq(name, "jobs") { return job_card(parent, row); }
		if may_edit(name, row) {
			let card = box(parent, "card");
			edit_form(card, name, row);
			record_actions(card, name, row);
		} else {
			let data = exposed(name, row);
			let card = box(parent, "card");
			let col = first(data);
			while col {
				if j_kind(col) > 0 {
					let line = box(card, "record");
					label(line, field_label(key(col)));
					if starts(type_for(name, key(col)), "timestamp") { moment(line, j_value(col), "datetime"); }
					else { node(line, "strong", 0, scalar_text(col)); }
				}
				col = next(col);
			}
		}
		return related_sections(parent, name, row);
	}
	if m_eq(name, "todos") && m_len(web_get("todo_list_id")) {
		return todo_group_page(parent, m_number(web_get("todo_list_id")));
	}
	let top = heading(parent, text);
	if can_add(name) { add_link(top, name); }
	section_tabs(parent, name);
	if m_eq(name, "location_points") {
		let filter = box(parent, "actions");
		link(filter, "All", "/locations", "button quiet small");
		link(filter, "Places", "/locations?kind=places", "button quiet small");
		link(filter, "Track points", "/locations?kind=tracks", "button quiet small");
		map_card(parent, 0);
	}
	if contains_word("external_integrations import_schedules jobs", name) { provider_note(parent); }
	if m_eq(name, "time_entries") { return time_history(parent, select_rows(name, 1)); }
	if m_eq(name, "receipts") { receipt_filters(parent); }
	else if j_get(columns(name), main_field(name)) { search_box(parent, m_cat("Search ", text)); }
	let selected = select_rows(name, 1);
	if problem { return 0; }
	if m_eq(name, "receipts") { return receipt_board(parent, selected); }
	let page = page_number(size_of(selected), 20);
	let i = (page - 1) * 20;
	let card = box(parent, "card records");
	while i < page * 20 && i < size_of(selected) {
		record_line(card, name, record(name, item_at(selected, i)));
		i = i + 1;
	}
	if !size_of(selected) { empty_state(card, "No records to show."); }
	pager(parent, size_of(selected), page, 20);
	return card;
}

fn overview_list(parent, name) {
	let path = "/shoppinglist";
	if !shopping(name) { path = "/todos"; }
	let card = node(parent, "section", "card overview-list", 0);
	card_heading(card, resource_info(name, "title"), path);
	let lists = scan(name);
	let i = 0;
	let editable = 0;
	while i < count(lists) && !editable {
		let id = word(at(lists, i), 0);
		let member = member_raw(name, id, user_id());
		if list_access(name, id, user_id(), member, 3) && !word(member, 3) { editable = id; }
		i = i + 1;
	}
	let items = item_table(name);
	if editable {
		let f = quick_add(card, items, editable);
		attr(f, "title", m_cat("Add to ", field(get(name, editable), "name")));
	}
	let rows = scan(items);
	i = count(rows);
	let shown = 0;
	while i > 0 && shown < 5 {
		i = i - 1;
		let raw = at(rows, i);
		let member = member_raw(name, word(raw, 1), user_id());
		if list_access(name, word(raw, 1), user_id(), member, 1) && !word(member, 3) {
			let pending = raw_field(items, raw, "status") == 1;
			if shopping(name) { pending = !raw_field(items, raw, "done") && !raw_field(items, raw, "removed_at"); }
			if pending { list_item(card, items, record(items, raw)); shown = shown + 1; }
		}
	}
	if !shown {
		if !editable { link(card, "View lists", path, "text-link"); }
		else if shopping(name) { empty_state(card, "Nothing left to buy."); }
		else { empty_state(card, "No open tasks."); }
	}
	return card;
}

fn overview(parent) {
	let head = heading(parent, "Overview");
	moment(head, now_iso(), "date");
	let board = box(parent, "board");
	if can("time:read") { timer_panel(board); }
	if can("shopping_lists:read") { overview_list(board, "shoppinglists"); }
	if can("todos:read") { overview_list(board, "todo_lists"); }
	if !can("receipts:read") {
		if !(can("time:read") || can("shopping_lists:read") || can("todos:read")) {
			let intro = box(board, "card");
			title(intro, field(viewer, "name"));
			if actor_access { note(intro, "Choose an area from the menu to get started."); }
			else { note(intro, "Ask an administrator for access to an area."); }
			link(intro, "Account settings", "/settings", "text-link");
		}
		return board;
	}
	let card = node(board, "section", "card", 0);
	card_heading(card, "Recent receipts", "/receipts");
	let rows = select_rows("receipts", 0);
	let i = 0;
	while i < size_of(rows) && i < 5 {
		record_line(card, "receipts", record("receipts", item_at(rows, i)));
		i = i + 1;
	}
	if !i { empty_state(card, "No purchases recorded."); }
	if can("receipts:write") { link(card, "+ Add receipt", "/receipts/new", "text-link"); }
	return board;
}
