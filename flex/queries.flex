import "changes.flex";
import "transport.flex";
import "paging.flex";

fn number_param(name, fallback, maximum) {
	let value = web_get(name);
	if !m_len(value) { return fallback; }
	let n = m_number(value);
	if n < 0 || n > maximum { return field_error(name); }
	return n;
}

fn raw_field(name, raw, col) {
	let index = flexdb_column_index(table(name), col);
	if index < 0 || !raw { return 0; }
	return word(raw, index);
}

fn main_field(name) {
	if m_eq(name, "time_entries") { return "description"; }
	if m_eq(name, "todos") { return "title"; }
	if m_eq(name, "receipts") { return "store_name"; }
	if m_eq(name, "product_links") { return "label"; }
	if m_eq(name, "meal_plan_items") { return "meal_type"; }
	return "name";
}

fn date_column(name) {
	if m_eq(name, "time_entries") { return "started_at"; }
	if m_eq(name, "receipts") { return "purchased_at"; }
	if m_eq(name, "meal_plan_items") { return "planned_date"; }
	if m_eq(name, "location_points") { return "recorded_at"; }
	return "created_at";
}

// Do not allow querying or ordering by secrets omitted by exposed().
fn queryable(name, col) {
	if !j_get(columns(name), col) || !may_reference(col) { return 0; }
	return !contains_word("password_hash key_hash credential_id public_key counter config_json credentials_encrypted_json cursor_json params_json result_json error_json error_message", col);
}

fn check_collection_params(name) {
	let i = 0;
	while i < web_field_count {
		let col = web_field_name(i);
		let val = web_field_value(i);
		let allowed = contains_word("q page limit offset before from to", col);
		if m_eq(col, "order") { allowed = contains_word("asc desc", val); }
		if m_eq(col, "sort") { allowed = queryable(name, val); }
		if m_eq(col, "name_contains") { allowed = queryable(name, "name"); }
		if m_eq(col, "removed") && m_eq(name, "shopping_list_items") { allowed = contains_word("true false all", val); }
		if m_eq(col, "running") && m_eq(name, "time_entries") { allowed = contains_word("true false", val); }
		if m_eq(col, "kind") && m_eq(name, "location_points") { allowed = contains_word("all places tracks", val); }
		if !allowed {
			if !queryable(name, col) { return field_error(col); }
			let type = type_for(name, col);
			if !m_eq(val, "null") {
				if starts(type, "int") && m_number(val) < 0 { return field_error(col); }
				if inventory_date(name, col) && !valid_instant(instant(val)) { return field_error(col); }
				if starts(type, "bool") && !contains_word("true false 1 0 yes no", val) { return field_error(col); }
			}
		}
		i = i + 1;
	}
	return 1;
}

fn matches_filter(name, raw) {
	if m_eq(name, "shopping_list_items") && !m_eq(web_get("removed"), "all") {
		if !!raw_field(name, raw, "removed_at") != m_eq(web_get("removed"), "true") { return 0; }
	}
	let i = 0;
	while i < web_field_count {
		let col = web_field_name(i);
		let val = web_field_value(i);
		i = i + 1;
		if m_len(val) && !contains_word("page limit offset order sort view removed cursor", col) && !(m_eq(col, "year") && m_eq(web_path, "/time-entries")) {
			if m_eq(col, "q") {
				let value = raw_field(name, raw, main_field(name));
				let id = val;
				if load8(id) == 35 { id = id + 1; }
				if !text_matches(value, val, 1) && (!m_eq(type_for(name, "id"), "int") || !m_eq(m_int(word(raw, 0)), id)) { return 0; }
			} else if m_eq(col, "name_contains") {
				if !text_matches(raw_field(name, raw, "name"), val, 1) { return 0; }
			} else if m_eq(col, "before") || m_eq(col, "from") || m_eq(col, "to") {
				let date = raw_field(name, raw, date_column(name));
				if !date { return 0; }
				if m_eq(col, "from") {
					if m_eq(name, "time_entries") { date = word(raw, 5); }
					if date && compare(date, val) < 0 { return 0; }
				} else if compare(date, val) >= 0 { return 0; }
			} else if m_eq(col, "running") && m_eq(name, "time_entries") {
				if !word(raw, 5) != m_eq(val, "true") { return 0; }
			} else if m_eq(col, "kind") && m_eq(name, "location_points") {
				if (m_eq(val, "places") && raw_field(name, raw, "track_id")) || (m_eq(val, "tracks") && !raw_field(name, raw, "track_id")) { return 0; }
			} else {
				let index = flexdb_column_index(table(name), col);
				if index < 0 || !queryable(name, col) { return field_error(col); }
				let cell = flexdb_cell(raw, index);
				if m_eq(val, "null") {
					if flexdb_kind(cell) { return 0; }
				} else if !flexdb_kind(cell) { return 0; }
				else if flexdb_kind(cell) == flexdb_int_type() {
					if starts(type_for(name, col), "bool") {
						if flexdb_word(cell) != contains_word("true 1 yes", val) { return 0; }
					} else if flexdb_word(cell) != m_number(val) { return 0; }
				} else if m_eq(col, "name") || (m_eq(name, "users") && contains_word("username email", col)) ||
					(m_eq(name, "todos") && m_eq(col, "title")) || (m_eq(name, "time_entries") && m_eq(col, "description")) {
					if !text_matches(flexdb_word(cell), val, !contains_word("products ingredients groups", name)) { return 0; }
				} else if inventory_date(name, col) {
					if cell_compare(flexdb_word(cell), val, 3) { return 0; }
				} else if !m_eq(flexdb_word(cell), val) { return 0; }
			}
		}
	}
	return 1;
}

// A page keeps handles to immutable FlexDB rows. Only the displayed records
// need JSON objects or UI nodes. Stable mergesort also handles large imports.
fn size_of(rows) { return load64(rows); }
fn item_at(rows, index) {
	if index < 0 || index >= size_of(rows) { return 0; }
	return load64(rows + 8 + index * 8);
}

fn cell_compare(x, y, kind) {
	if x == y { return 0; }
	if !x { return -1; }
	if !y { return 1; }
	if !kind { return compare(x, y); }
	if kind == 2 { return scaled(x, 6) - scaled(y, 6); }
	if kind == 3 {
		let mark = m_mark();
		let diff = instant(x) - instant(y);
		m_reset(mark);
		return diff;
	}
	return x - y;
}

fn row_compare(a, b, index, kind, primary, primary_kind) {
	// Time reports retain the row and its parsed start/end milliseconds.
	if kind == 4 {
		let diff = load64(a + 8) - load64(b + 8);
		if diff { return diff; }
		return word(load64(a), 0) - word(load64(b), 0);
	}
	if primary >= 0 {
		let first = cell_compare(word(a, primary), word(b, primary), primary_kind);
		if first { return first; }
	}
	let diff = cell_compare(word(a, index), word(b, index), kind);
	if diff { return diff; }
	return flexdb_rowid(a) - flexdb_rowid(b);
}

fn sort_rows(list, index, kind, sign) { return order_rows(list, index, kind, sign, -1, 0); }

fn order_rows(list, index, kind, sign, primary, primary_kind) {
	let n = size_of(list);
	let scratch = m_take(n * 8);
	let width = 1;
	while width < n {
		let start = 0;
		while start < n {
			let a = start;
			let b = start + width;
			let mid = b;
			let end = start + width * 2;
			if mid > n { mid = n; }
			if end > n { end = n; }
			let k = start;
			while k < end {
				if a < mid && (b >= end || sign * row_compare(item_at(list, a), item_at(list, b), index, kind, primary, primary_kind) <= 0) {
					store64(scratch + k * 8, item_at(list, a));
					a = a + 1;
				} else {
					store64(scratch + k * 8, item_at(list, b));
					b = b + 1;
				}
				k = k + 1;
			}
			start = start + width * 2;
		}
		m_copy(list + 8, scratch, n * 8);
		width = width * 2;
	}
	return list;
}

// Normalize bounds once. Stored instants are UTC, while browser and CLI
// callers can send offsets or omit the milliseconds.
fn normalize_filters(name) {
	let date = date_column(name);
	let i = 0;
	while i < web_field_count {
		let col = web_field_name(i);
		let value = web_field_value(i);
		if m_eq(col, "q") {
			value = trim(value);
			if m_eq(name, "receipts") && utf8_length(value) > 200 { return field_error(col); }
			web_field_set(i, value);
		}
		if contains_word("from to before", col) && starts(type_for(name, date), "timestamp") {
			let ms = instant(value);
			if !valid_instant(ms) { return field_error(col); }
			web_field_set(i, iso(ms));
		}
		if m_eq(name, "receipts") && m_eq(col, "group_id") && !m_eq(value, "null") && (m_number(value) <= 0 || m_number(value) > 9007199254740991) {
			return field_error(col);
		}
		i = i + 1;
	}
	return 1;
}

fn select_rows(name, filtered) { return ordered_selection(name, filtered, 0); }

// Keep REST collection ordering separate from the newest-first report,
// receipt cursor and history views.
fn ordered_selection(name, filtered, collection_order) {
	if filtered { normalize_filters(name); }
	let rows = scan(name);
	let n = count(rows);
	if n > 1000000 { fail(413, "Too many rows to display."); n = 0; }
	let result = m_take(8 + n * 8);
	let i = 0;
	let used = 0;
	while i < n && !problem {
		let raw = at(rows, i);
		if raw_visible(name, raw) && (!filtered || matches_filter(name, raw)) {
			store64(result + 8 + used * 8, raw);
			used = used + 1;
		}
		i = i + 1;
	}
	store64(result, used);
	let supplied = filtered && m_len(web_get("sort"));
	if m_eq(name, "location_points") && !supplied { return order_rows(result, 7, 1, 1, 6, 1); }
	let sort = date_column(name);
	let sign = -1;
	if !j_get(columns(name), sort) { sort = "id"; }
	if supplied {
		sort = web_get("sort");
		sign = 1;
	} else if collection_order {
		if contains_word("clients projects", name) {
			return order_rows(result, flexdb_column_index(table(name), "name"), 0, 1, flexdb_column_index(table(name), "archived_at"), 0);
		}
		if contains_word("groups ingredients inventory_containers products users external_integrations", name) { sort = "name"; sign = 1; }
		if contains_word("inventory_items meal_plan_items product_links receipt_items receipts recipe_ingredients recipes shoppinglists todo_lists import_schedules", name) { sort = "id"; sign = 1; }
	}
	if filtered && m_eq(web_get("order"), "asc") { sign = 1; }
	if filtered && m_eq(web_get("order"), "desc") { sign = -1; }
	let index = flexdb_column_index(table(name), sort);
	if index < 0 || !queryable(name, sort) { field_error("sort"); return result; }
	let type = type_for(name, sort);
	let kind = is_int(type);
	if starts(type, "decimal") { kind = 2; }
	if inventory_date(name, sort) { kind = 3; }
	// History cursors use the public ID as their tie breaker, including
	// when the physical row IDs differ after an import.
	if !collection_order && !supplied && contains_word("receipts time_entries", name) {
		return order_rows(result, 0, 1, sign, index, kind);
	}
	return sort_rows(result, index, kind, sign);
}

fn with_references(name, row) {
	let data = exposed(name, row);
	if !data { return 0; }
	if has_picture(name) { j_add(data, "picture_file", file_info(j_integer(row, "picture_file_id"))); }
	if has_gallery(name) { j_add(data, gallery_table(name), gallery(name, ident(row))); }
	if m_eq(name, "tracks") {
		let counts = j_add(data, "_count", j_object());
		let rows = scan("location_points");
		let i = 0;
		let n = 0;
		while i < count(rows) {
			let raw = at(rows, i);
			if word(raw, 6) == ident(row) && raw_visible("location_points", raw) { n = n + 1; }
			i = i + 1;
		}
		j_add(counts, "points", j_number(n));
	}
	if m_eq(name, "users") || m_eq(name, "jobs") || m_eq(name, "import_schedules") || m_eq(name, "external_integrations") { return data; }
	let col = first(columns(name));
	while col {
		let linked = reference(key(col));
		if linked && !is_list(linked) && !m_eq(linked, "recipes") && expand_link(linked) {
			let id = j_integer(row, key(col));
			let ref = get(linked, id);
			let prop = m_slice(key(col), m_len(key(col)) - 3);
			if m_eq(key(col), "added_by") { prop = "added_by_user"; }
			if !ref || (m_eq(linked, "tracks") && !visible(linked, ref)) { ref = nothing(); }
			else if m_eq(linked, "users") && m_eq(name, "time_entries") { ref = project_fields(ref, "id name email"); }
			else if contains_word("users tracks groups", linked) { ref = project_fields(ref, "id name"); }
			else if m_eq(linked, "ingredients") { ref = project_fields(ref, "id name default_unit"); }
			else if m_eq(linked, "products") && contains_word("inventory_items recipe_ingredients shopping_list_items", name) {
				ref = project_fields(ref, "id name default_unit ingredient_id picture_file_id");
				j_add(ref, "picture_file", file_info(j_integer(ref, "picture_file_id")));
			}
			else if m_eq(linked, "projects") { ref = with_references(linked, ref); }
			else { ref = redact_links(ref); }
			j_add(data, prop, ref);
		}
		col = next(col);
	}
	return data;
}

fn recipe_detail(recipe) {
	let rows = select_rows("recipe_ingredients", 0);
	let ingredients = j_add(recipe, "ingredients", j_array());
	let i = size_of(rows);
	while i && !problem {
		i = i - 1;
		let raw = item_at(rows, i);
		if word(raw, 1) == ident(recipe) {
			j_add(ingredients, 0, with_references("recipe_ingredients", record("recipe_ingredients", raw)));
		}
	}
	return with_references("recipes", recipe);
}

fn collection(name) {
	if m_eq(resource_info(name, "guard"), "admin-browser") && !admin_session() { return denied(); }
	if !check_collection_params(name) { return 0; }
	if m_eq(name, "time_entries") && !admin() && m_len(web_get("user_id")) && m_number(web_get("user_id")) != user_id() { return denied(); }
	if m_eq(name, "location_points") {
		let kind = web_get("kind");
		if m_len(kind) && !contains_word("all places tracks", kind) { return field_error("kind"); }
		let track = web_get("track_id");
		if m_len(track) && (m_number(track) <= 0 || m_eq(kind, "places")) { return field_error("track_id"); }
	}
	let limit = number_param("limit", 200, 500);
	let offset = number_param("offset", 0, 1000000);
	if !limit { return field_error("limit"); }
	let result = j_array();
	let selected = ordered_selection(name, 1, 1);
	let i = offset;
	let stop = page_stop(size_of(selected), offset, limit);
	while i < stop && !problem {
		let row = record(name, item_at(selected, i));
		j_add(result, 0, with_references(name, row));
		i = i + 1;
	}
	return result;
}
