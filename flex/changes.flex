import "lists.flex";
import "time.flex";
import "pictures.flex";

fn check_user(before, row, body) {
	let username = field(row, "username");
	if m_len(username) {
		let match = by_value("users", "username", username, 1);
		if match && match != before { return fail(409, "Username is already taken."); }
	}
	if !before { set_default(row, "is_admin", boolean(0)); }
	if before && ident(row) == user_id() && (!truth(row, "is_admin") || !m_len(username)) {
		return fail(400, "Keep your administrator access and username.");
	}
	if j_get(body, "password_hash") && j_get(body, "password") { return fail(400, "Supply one password field."); }
	let password = j_get(body, "password");
	if password {
		if j_kind(password) != 0 && j_kind(password) != 2 { return field_error("password"); }
		if !m_len(j_string(body, "password")) { put(row, "password_hash", nothing()); }
		else {
			// Match the existing admin API for creating accounts. Setup and
			// subsequent password changes always require eight characters.
			let minimum = 8;
			if !before && admin() { minimum = 1; }
			let hash = password_hash(j_string(body, "password"), minimum);
			if !hash { return 0; }
			put(row, "password_hash", j_text(hash));
		}
	}
	if before && ident(row) == user_id() && !m_len(field(row, "password_hash")) && !by_value("passkeys", "user_id", ident(row), 0) {
		return fail(400, "Add a passkey before removing your password.");
	}
	if before && (j_get(body, "password") || j_get(body, "password_hash")) { expire_sessions(ident(row), 0); }
	return 1;
}

fn setup(body) {
	if count(scan("users")) { return fail(409, "An account already exists."); }
	if !only_fields(body, "username name password") { return 0; }
	if !m_len(trim(j_string(body, "username"))) || !m_len(j_string(body, "password")) { return fail(400, "Username and password are required."); }
	let user = j_object();
	if !apply_body("users", user, body) { return 0; }
	set_default(user, "name", j_text(field(user, "username")));
	put(user, "is_admin", boolean(1));
	if !check_user(0, user, body) || !save("users", 0, user) { return 0; }
	viewer = user;
	if !save_access(user, 0, body) { return 0; }
	load_access();
	if !default_list("shoppinglists", "Shopping") || !default_list("todo_lists", "General") { return 0; }
	status = 201;
	return sign_in(user);
}

fn check_references(name, row) {
	let col = first(row);
	while col {
		let linked = reference(key(col));
		if linked && j_kind(col) > 0 {
			let raw = raw_by_id(linked, j_value(col));
			if m_eq(linked, "tracks") && !raw_visible(linked, raw) { return missing(); }
			if !raw {
				if m_eq(linked, "products") { return fail(400, "Reference to a missing product."); }
				if m_eq(linked, "inventory_containers") { return fail(400, "Inventory container not found"); }
				if m_eq(linked, "receipt_items") { return fail(400, "Receipt line not found"); }
				return fail(400, m_cat("Missing reference: ", key(col)));
			}
		}
		col = next(col);
	}
	let product_id = j_integer(row, "product_id");
	let ingredient_id = j_integer(row, "ingredient_id");
	if product_id && ingredient_id {
		let linked = j_integer(get("products", product_id), "ingredient_id");
		if linked && linked != ingredient_id { return fail(400, "Product belongs to a different ingredient."); }
	}
	if m_eq(name, "inventory_containers") {
		let parent = j_integer(row, "parent_container_id");
		let left = count(scan(name));
		while parent {
			if parent == ident(row) || left <= 0 { return fail(400, "This would create a container cycle."); }
			parent = j_integer(get(name, parent), "parent_container_id");
			left = left - 1;
		}
	}
	return 1;
}

fn check_location(before, row) {
	let lat = scaled(field(row, "latitude"), 8);
	let lon = scaled(field(row, "longitude"), 8);
	if lat < -9000000000 || lat > 9000000000 { return field_error("latitude"); }
	if lon < -18000000000 || lon > 18000000000 { return field_error("longitude"); }
	if m_len(field(row, "accuracy")) && scaled(field(row, "accuracy"), 4) < 0 { return field_error("accuracy"); }
	let track = j_integer(row, "track_id");
	if track {
		if j_kind(j_get(row, "sequence")) != 1 { return field_error("sequence"); }
		if !may_edit("tracks", get("tracks", track)) { return denied(); }
		let rows = scan("location_points");
		let i = 0;
		while i < count(rows) {
			let raw = at(rows, i);
			if raw != before && word(raw, 6) == track && word(raw, 7) == j_integer(row, "sequence") {
				return fail(409, "That sequence number is already in this track.");
			}
			i = i + 1;
		}
	}
	return !problem;
}

// Use the same deterministic client/project palette as the existing API.
// JavaScript iterates by code point and charCodeAt(0) uses its first UTF-16 unit.
fn default_color(name) {
	let n = m_len(name);
	let wide = m_take((n + 1) * 4);
	let length = ffi_call(ffi_symbol(libc, "mbstowcs"), wide, name, n + 1, 0, 0, 0);
	let total = 0;
	let i = 0;
	while i < length {
		let code = load64(wide + i * 4) & 0xffffffff;
		if code >= 65536 { code = 55296 + (code - 65536) / 1024; }
		total = total + code;
		i = i + 1;
	}
	let index = total % 5;
	if index == 0 { return "#ba5a31"; }
	if index == 1 { return "#2d7c6f"; }
	if index == 2 { return "#6f5aa8"; }
	if index == 3 { return "#b7791f"; }
	return "#3f6f9f";
}

fn defaults(name, row) {
	if m_eq(name, "projects") || m_eq(name, "clients") { set_default(row, "color", j_text(default_color(field(row, "name")))); }
	if m_eq(name, "todos") { set_default(row, "todo_list_id", j_number(1)); }
	if m_eq(name, "shopping_list_items") { set_default(row, "shopping_list_id", j_number(1)); }
	if m_eq(name, "location_points") || m_eq(name, "tracks") { put(row, "added_by", j_number(user_id())); }
	return row;
}

fn validate(name, before, row, body) {
	if !check_references(name, row) { return 0; }
	if m_eq(name, "users") { return check_user(before, row, body); }
	if m_eq(name, "time_entries") { return validate_time(before, row, body); }
	if m_eq(name, "location_points") { return check_location(before, row); }
	if m_eq(name, "groups") || m_eq(name, "products") {
		let col = "barcode";
		if m_eq(name, "groups") { col = "name"; }
		if m_len(field(row, col)) {
			let other = by_value(name, col, field(row, col), 1);
			if m_eq(name, "groups") && !other {
				let groups = scan(name);
				let i = 0;
				while i < count(groups) && !other {
					if text_matches(word(at(groups, i), 1), field(row, col), 0) { other = at(groups, i); }
					i = i + 1;
				}
			}
			if other && other != before { return fail(409, m_cat("Already in use: ", col)); }
		}
	}
	if m_eq(name, "product_links") {
		let url = field(row, "url");
		if !starts(url, "https://") && !starts(url, "http://") { return field_error("url"); }
	}
	if m_eq(name, "meal_plan_items") {
		let date = field(row, "planned_date");
		if !dt_valid_day(dt_day_number(date)) { return field_error("planned_date"); }
	}
	if j_kind(j_get(row, "servings")) == 1 && j_integer(row, "servings") <= 0 { return field_error("servings"); }
	if m_eq(name, "receipts") {
		let currency = field(row, "currency");
		if m_len(currency) != 3 { return field_error("currency"); }
		let code = m_slice(currency, 3);
		let i = 0;
		while i < 3 {
			let c = load8(code + i);
			if c >= 97 && c <= 122 { c = c - 32; }
			if c < 65 || c > 90 { return field_error("currency"); }
			store8(code + i, c);
			i = i + 1;
		}
		put(row, "currency", j_text(code));
	}
	if is_list_item(name) { return validate_item(name, before, row, body); }
	return !problem;
}

// PUT replaces writable values only. Keep the application ID, attachments,
// original list, creation timestamp and server-owned fields. Omitted nullable
// values are cleared, unlike PATCH. Handle credentials only by explicit input.
fn replacement(name, body) {
	if is_list(name) { return method_error(); }
	if is_list_item(name) && j_get(body, list_key(name)) { return field_error(list_key(name)); }
	let item = first(split(resource_info(name, "writable"), 32));
	while item {
		let col = j_value(item);
		let keep = contains_word("password is_admin removed shopping_list_id todo_list_id", col);
		if !keep && may_reference(col) && !j_get(body, col) {
			if m_eq(col, "color") { put(body, col, j_text(default_color(trim(j_string(body, "name"))))); }
			else if m_eq(col, "user_id") && !admin() { put(body, col, j_number(user_id())); }
			else if optional(type_for(name, col)) { put(body, col, nothing()); }
			else { return field_error(col); }
		}
		item = next(item);
	}
	return 1;
}

fn change(name, id, body) { return write_resource(name, id, body, 0); }

fn write_resource(name, id, body, replace) {
	if m_eq(name, "jobs") { return fail(405, "Jobs are read-only."); }
	if !resource_allowed(name, 1) { return denied(); }
	let raw = 0;
	let row = j_object();
	if id {
		raw = raw_by_id(name, id);
		row = record(name, raw);
		if !visible(name, row) { return missing(); }
		if !may_edit(name, row) && !is_list(name) && (replace || !tick_only(name, row, body)) { return denied(); }
		if !first(body) { return fail(400, "Provide at least one change."); }
	}
	if m_eq(name, "time_entries") && !admin() && j_get(body, "user_id") && j_integer(body, "user_id") != user_id() { return denied(); }
	if replace && !replacement(name, body) { return 0; }
	if !apply_body(name, row, body) { return 0; }
	if !raw { defaults(name, row); }
	if !validate(name, raw, row, body) { return 0; }
	if !raw { status = 201; }
	if is_list(name) { return change_list(name, raw, row, body); }
	if !save(name, raw, row) { return 0; }
	if m_eq(name, "users") {
		if !save_access(row, raw, body) || !share_on_invite(ident(row), j_get(body, "shared_lists")) { return 0; }
	}
	if id && m_eq(name, "recipes") { return recipe_detail(get(name, id)); }
	return with_references(name, get(name, ident(row)));
}

// Enforce restrict, cascade and set-null semantics inside the same transaction.
fn dependents(name, column, id, mode) {
	let rows = scan(name);
	let index = flexdb_column_index(table(name), column);
	m_assert(index >= 0, "Invalid relation");
	let i = 0;
	while i < count(rows) && !problem {
		let raw = at(rows, i);
		if word(raw, index) == id {
			if m_eq(mode, "restrict") { return fail(409, m_cat("Still referenced by ", name)); }
			if m_eq(mode, "detach") && !may_edit(name, record(name, raw)) { return denied(); }
			if m_eq(name, "time_quick_actions") && !policy_project_move(user_id(), word(raw, 1), admin(), can("time:write")) { return denied(); }
			if m_eq(name, "clockify_project_links") && !admin() { return denied(); }
			if m_eq(mode, "delete") { remove_row(name, raw); }
			else {
				let row = record(name, raw);
				put(row, column, nothing());
				save(name, raw, row);
			}
		}
		i = i + 1;
	}
	return !problem;
}

fn delete_resource(name, id) {
	let raw = raw_by_id(name, id);
	let row = record(name, raw);
	if !visible(name, row) { return missing(); }
	if !may_edit(name, row) { return denied(); }
	if m_eq(name, "shopping_list_items") {
		if !change(name, id, j_parse("{\"removed\":true}")) { return 0; }
		status = 204;
		return nothing();
	}
	if is_list(name) {
		dependents(item_table(name), list_key(name), id, "delete");
		dependents(member_table(name), list_key(name), id, "delete");
	} else if m_eq(name, "clients") { dependents("projects", "client_id", id, "detach"); }
	else if m_eq(name, "groups") { dependents("receipts", "group_id", id, "detach"); }
	else if m_eq(name, "tracks") { dependents("location_points", "track_id", id, "detach"); }
	else if m_eq(name, "projects") {
		dependents("time_entries", "project_id", id, "restrict");
		dependents("clockify_project_links", "project_id", id, "delete");
		dependents("time_quick_actions", "project_id", id, "delete");
	} else if m_eq(name, "time_entries") { dependents("clockify_time_entry_links", "time_entry_id", id, "delete"); }
	else if m_eq(name, "receipts") {
		let lines = scan("receipt_items");
		let i = 0;
		while i < count(lines) && !problem {
			let line = at(lines, i);
			if word(line, 1) == id {
				dependents("inventory_items", "receipt_item_id", word(line, 0), "detach");
				remove_row("receipt_items", line);
			}
			i = i + 1;
		}
	}
	else if m_eq(name, "receipt_items") { dependents("inventory_items", "receipt_item_id", id, "detach"); }
	else if m_eq(name, "ingredients") || m_eq(name, "products") {
		let col = "ingredient_id";
		if m_eq(name, "products") {
			col = "product_id";
			dependents("product_links", col, id, "restrict");
			dependents("receipt_items", col, id, "restrict");
		} else { dependents("products", col, id, "restrict"); }
		dependents("inventory_items", col, id, "restrict");
		dependents("recipe_ingredients", col, id, "restrict");
		dependents("shopping_list_items", col, id, "restrict");
	} else if m_eq(name, "inventory_containers") {
		dependents("inventory_containers", "parent_container_id", id, "detach");
		dependents("inventory_items", "container_id", id, "detach");
	} else if m_eq(name, "recipes") {
		dependents("recipe_ingredients", "recipe_id", id, "restrict");
		dependents("meal_plan_items", "recipe_id", id, "restrict");
		dependents("shopping_list_items", "source_recipe_id", id, "restrict");
		remove_gallery(name, id);
	} else if m_eq(name, "inventory_items") { remove_gallery(name, id); }
	else if m_eq(name, "users") {
		if id == user_id() { return fail(400, "You cannot delete your own account."); }
		let access = by_value("account_access", "user_id", id, 0);
		if access && !remove_row("account_access", access) { return 0; }
		dependents("location_points", "added_by", id, "restrict");
		dependents("tracks", "added_by", id, "restrict");
		dependents("oauth_authorizations", "user_id", id, "delete");
		erase_user_grants(id);
		dependents("shopping_list_members", "user_id", id, "delete");
		dependents("todo_list_members", "user_id", id, "delete");
		dependents("time_entries", "user_id", id, "detach");
		dependents("time_quick_actions", "user_id", id, "delete");
		dependents("user_sessions", "user_id", id, "delete");
		dependents("passkeys", "user_id", id, "delete");
		dependents("user_invites", "user_id", id, "delete");
		dependents("user_api_keys", "user_id", id, "delete");
	} else if m_eq(name, "external_integrations") || m_eq(name, "import_schedules") { return fail(405, "Deletion unavailable."); }
	if !remove_row(name, raw) { return 0; }
	if has_picture(name) { remove_file(j_integer(row, "picture_file_id")); }
	status = 204;
	return nothing();
}
