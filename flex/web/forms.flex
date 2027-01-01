import "access.flex";

fn field_label(col) {
	if m_eq(col, "is_admin") { return "Administrator"; }
	if m_eq(col, "is_perishable") { return "Perishable"; }
	if m_eq(col, "is_optional") { return "Optional"; }
	if m_eq(col, "is_active") { return "Active"; }
	if m_eq(col, "parent_container_id") { return "Parent container"; }
	if m_eq(col, "source_recipe_id") { return "Source recipe"; }
	if m_eq(col, "url") { return "URL"; }
	let n = m_len(col);
	if n > 3 && m_eq(col + n - 3, "_id") { n = n - 3; }
	let label = m_slice(col, n);
	if load8(label) >= 97 && load8(label) <= 122 { store8(label, load8(label) - 32); }
	let i = 0;
	while i < n {
		if load8(label + i) == 95 { store8(label + i, 32); }
		i = i + 1;
	}
	return label;
}

fn record_title(name, row) {
	let value = field(row, main_field(name));
	if m_eq(name, "receipt_items") {
		if !can("products:read") { return m_cat("Receipt #", field(row, "receipt_id")); }
		value = field(get("products", j_integer(row, "product_id")), "name");
		return m_cat(value, m_cat(" · Receipt #", field(row, "receipt_id")));
	}
	if m_eq(name, "meal_plan_items") {
		value = field(get("recipes", j_integer(row, "recipe_id")), "name");
		return m_cat(value, m_cat(" · ", field(row, "meal_type")));
	}
	if m_eq(name, "time_entries") && can("projects:read") && !m_len(value) { value = field(get("projects", j_integer(row, "project_id")), "name"); }
	if m_eq(name, "location_points") && !m_len(value) { value = m_cat(field(row, "latitude"), m_cat(", ", field(row, "longitude"))); }
	if m_eq(name, "jobs") { value = m_cat("Clockify import #", field(row, "id")); }
	if !m_len(value) { return m_cat("#", field(row, "id")); }
	return value;
}

fn ref_select(parent, col, value, needed) {
	let name = reference(col);
	let rows = scan(name);
	let select = attr(node(parent, "select", 0, 0), "name", col);
	attr(select, "aria-label", field_label(col));
	if needed { required(select); }
	let caption = "None";
	if needed { caption = m_cat("Choose ", resource_info(name, "singular")); }
	if m_eq(col, "project_id") && !needed { caption = "No project"; }
	if m_eq(col, "user_id") && !needed { caption = "Unassigned"; }
	option(select, "", caption, !m_len(value));
	let n = 0;
	let i = count(rows);
	while i > 0 {
		i = i - 1;
		let raw = at(rows, i);
		let selected = word(raw, 0) == m_number(value);
		if raw_visible(name, raw) && (!is_list(name) || list_access(name, word(raw, 0), user_id(), member_raw(name, word(raw, 0), user_id()), 3)) && (!m_eq(name, "tracks") || admin() || word(raw, 4) == user_id()) && (selected || (n < 65 && !raw_field(name, raw, "archived_at"))) {
			let row = record(name, raw);
			let text = record_title(name, row);
			if m_eq(name, "projects") && can("clients:read") && j_integer(row, "client_id") {
				text = m_cat(text, m_cat(" · ", field(get("clients", j_integer(row, "client_id")), "name")));
			}
			option(select, field(row, "id"), text, selected);
			n = n + 1;
		}
	}
	if n >= 65 {
		let lookup = input(parent, "_lookup", "search", 0, m_cat("Find ", resource_info(name, "singular")));
		attr(lookup, "data-lookup", m_cat("/api", route(name)));
	}
	return select;
}

fn default_input(name, col) {
	if m_eq(name, "time_entries") {
		if m_eq(col, "user_id") && !m_len(web_get(col)) { return m_int(user_id()); }
		if contains_word("started_at ended_at", col) && m_len(web_get(col)) {
			let value = instant(web_get(col));
			if !valid_instant(value) { field_error(col); return ""; }
			return iso(value);
		}
	}
	if m_eq(name, "location_points") {
		if (m_eq(col, "latitude") || m_eq(col, "longitude")) && m_len(web_get(col)) { return web_get(col); }
		if m_eq(col, "sequence") && m_number(web_get("track_id")) > 0 {
			let id = m_number(web_get("track_id"));
			let rows = scan(name);
			let last = -1;
			let i = 0;
			while i < count(rows) {
				let raw = at(rows, i);
				if raw_visible(name, raw) && word(raw, 6) == id && word(raw, 7) > last { last = word(raw, 7); }
				i = i + 1;
			}
			return m_int(last + 1);
		}
	}
	if reference(col) && m_number(web_get(col)) > 0 { return web_get(col); }
	if m_eq(col, "quantity") || m_eq(col, "servings") { return "1"; }
	if m_eq(col, "unit") { return "pcs"; }
	if m_eq(col, "color") { return "#2d7c6f"; }
	if m_eq(col, "currency") { return "EUR"; }
	if m_eq(col, "status") {
		if m_eq(name, "meal_plan_items") { return "planned"; }
		return "1";
	}
	if m_eq(col, "meal_type") { return "dinner"; }
	if m_eq(col, "planned_date") { return date_part(wall_ms(), "%Y-%m-%d", 1); }
	if m_eq(col, "is_active") { return "true"; }
	if m_eq(col, "purchased_at") && m_eq(name, "receipts") { return now_iso(); }
	if m_eq(col, "started_at") { return now_iso(); }
	return "";
}

fn timer_input(parent, description) {
	attr(parent, "data-timer-picker", "");
	return input(parent, "description", "text", description, "Client, project or description");
}

fn entry_picker(parent, row) {
	let project = field(row, "project_id");
	if !row { project = default_input("time_entries", "project_id"); }
	let field = box(parent, "field wide");
	attr(node(field, "label", 0, "Description and project"), "for", "entry-description");
	let picker = box(field, "entry-picker");
	attr(timer_input(picker, field(row, "description")), "id", "entry-description");
	// Keep the native project selector usable until the picker loads.
	return ref_select(box(picker, "timer-controls"), "project_id", project, 0);
}

fn shift_control(parent, field, minutes, caption) {
	let button = attr(node(parent, "button", "quiet small", caption), "type", "button");
	attr(button, "data-shift", field);
	return attr(button, "data-minutes", j_signed(minutes));
}

fn entry_controls(parent, row) {
	let block = box(parent, "stack wide time-adjust");
	if row && !m_len(field(row, "ended_at")) {
		let rows = scan("time_entries");
		let latest = 0;
		let i = 0;
		while i < count(rows) {
			let raw = at(rows, i);
			if word(raw, 1) == j_integer(row, "user_id") && word(raw, 5) && (!latest || compare(word(raw, 5), latest) > 0) { latest = word(raw, 5); }
			i = i + 1;
		}
		if latest {
			let button = attr(node(box(block, "actions"), "button", "quiet small", "Set start to previous end"), "type", "button");
			attr(button, "data-previous", latest);
		}
	}
	let controls = box(block, "actions");
	node(controls, "strong", "muted", "Duration");
	let quick = attr(node(controls, "button", "quiet small", "30 s"), "type", "button");
	attr(quick, "data-seconds", "30");
	let custom = attr(node(controls, "input", 0, "Seconds"), "type", "number");
	attr(custom, "min", "1");
	attr(custom, "aria-label", "Duration in seconds");
	attr(custom, "data-duration", "");
	attr(custom, "inputmode", "numeric");
	let apply = attr(node(controls, "button", "quiet small", "Set end"), "type", "button");
	attr(apply, "data-seconds", "");
	return block;
}

fn time_adjustments(parent, col) {
	let controls = box(parent, "actions adjustments");
	shift_control(controls, col, -5, "−5 min");
	shift_control(controls, col, -1, "−1");
	shift_control(controls, col, 1, "+1");
	shift_control(controls, col, 5, "+5 min");
	return controls;
}

fn edit_field(parent, name, row, col) {
	let type = type_for(name, col);
	let value = field(row, col);
	if !row { value = default_input(name, col); }
	let needed = !optional(type);
	if m_eq(col, "password") && m_eq(name, "users") { needed = 0; }
	let caption = field_label(col);
	if m_eq(col, "password") { caption = "Password (optional)"; if row { caption = "New password"; } }
	let wrap = field_box(parent, caption);
	if reference(col) { return ref_select(wrap, col, value, needed); }
	if starts(type, "bool") {
		let select = attr(node(wrap, "select", 0, 0), "name", col);
		option(select, "false", "No", !m_eq(value, "true"));
		option(select, "true", "Yes", m_eq(value, "true"));
		return select;
	}
	if m_eq(type, "int") && m_eq(col, "status") {
		let select = attr(node(wrap, "select", 0, 0), "name", col);
		if m_eq(name, "todos") {
			option(select, "1", "Open", m_eq(value, "1"));
			option(select, "2", "Done", m_eq(value, "2"));
			option(select, "3", "Archived", m_eq(value, "3"));
		} else {
			option(select, "1", "Active", m_eq(value, "1"));
			option(select, "2", "Paused", m_eq(value, "2"));
		}
		return select;
	}
	if m_eq(col, "notes") || m_eq(col, "instructions") || (m_eq(col, "description") && m_eq(name, "recipes")) {
		ui_class(wrap, "field wide");
		let area = attr(node(wrap, "textarea", 0, value), "name", col);
		attr(area, "rows", "4");
		return area;
	}
	let kind = "text";
	if m_eq(col, "email") || m_eq(col, "url") || m_eq(col, "password") || m_eq(col, "color") { kind = col; }
	if starts(type, "int") { kind = "number"; }
	let el = input(wrap, col, kind, value, 0);
	if m_eq(name, "users") && m_eq(col, "username") { attr(el, "autocomplete", "username"); }
	if m_eq(name, "users") && m_eq(col, "password") { attr(el, "autocomplete", "new-password"); }
	if needed { required(el); }
	if starts(type, "decimal") { attr(el, "inputmode", "decimal"); attr(el, "data-decimal", ""); }
	if starts(type, "timestamp") { attr(el, "data-date", "datetime"); attr(el, "placeholder", "d.m.yyyy hh:mm"); }
	if m_eq(name, "time_entries") && starts(type, "timestamp") { time_adjustments(wrap, col); }
	if m_eq(col, "planned_date") { attr(el, "data-date", "day"); attr(el, "placeholder", "d.m.yyyy"); }
	if m_eq(col, "password") {
		if row { attr(el, "minlength", "8"); }
		attr(el, "autocomplete", "new-password");
	}
	return el;
}

fn edit_form(parent, name, row) {
	let path = route(name);
	let method = "POST";
	let text = m_cat("Add ", resource_info(name, "singular"));
	if row {
		method = "PATCH";
		path = detail_route(name, ident(row));
		text = "Save changes";
	}
	let f = form(parent, m_cat("/api", path), method, "fields");
	if row && m_eq(name, "time_entries") && j_integer(row, "user_id") == user_id() { attr(f, "data-keep-entry", field(row, "id")); }
	if row && m_eq(name, "shopping_list_items") && m_len(field(row, "removed_at")) { attr(f, "data-keep-item", field(row, "id")); }
	let back = 0;
	if m_eq(name, "time_entries") { back = calendar_return(); }
	if back { attr(f, "data-next", back); }
	else if !row { attr(f, "data-next", m_cat(path, "/@id")); }
	let picker = m_eq(name, "time_entries") && may_reference("project_id");
	if picker { entry_picker(f, row); }
	let p = first(split(resource_info(name, "writable"), 32));
	while p {
		let col = j_value(p);
		let omit = contains_word("hidden removed completed_at user_id archived_at is_admin", col) || !may_reference(col);
		if picker && contains_word("description project_id", col) { omit = 1; }
		if m_eq(name, "time_entries") && m_eq(col, "user_id") && admin() { omit = 0; }
		if row && is_list_item(name) && m_eq(col, list_key(name)) { omit = 1; }
		if !omit { edit_field(f, name, row, col); }
		p = next(p);
	}
	if m_eq(name, "users") { access_settings(f, row); }
	if m_eq(name, "time_entries") { entry_controls(f, row); }
	let foot = box(f, "actions wide");
	if m_eq(name, "location_points") { attr(node(foot, "button", "quiet", "Use current location"), "data-locate", ""); }
	submit(foot, text, "primary");
	if back { link(foot, "Cancel", back, "button quiet"); }
	else if !row { link(foot, "Cancel", route(name), "button quiet"); }
	return f;
}

fn add_link(parent, name) {
	return link(parent, m_cat("+ Add ", resource_info(name, "singular")), m_cat(route(name), "/new"), "button primary");
}

fn page_link(parent, text, param, page) {
	let value = m_int(page);
	let path = m_cat("?", m_cat(param, m_cat("=", value)));
	let a = link(parent, text, path, "button quiet");
	attr(a, "data-page-name", param);
	return attr(a, "data-page", value);
}

fn named_pager(parent, param, total, page, per_page) {
	if total <= per_page { return 0; }
	let nav = box(parent, "pagination");
	if page > 1 { page_link(nav, "Previous", param, page - 1); }
	let count = (total + per_page - 1) / per_page;
	label(nav, m_cat(m_int(page), m_cat(" / ", m_int(count))));
	if page < count { page_link(nav, "Next", param, page + 1); }
	return nav;
}

fn pager(parent, total, page, per_page) { return named_pager(parent, "page", total, page, per_page); }

fn named_page(param, total, per_page) {
	let n = number_param(param, 1, 1000000);
	if !total { return 1; }
	if (n - 1) * per_page >= total { n = (total - 1) / per_page + 1; }
	if n < 1 { return 1; }
	return n;
}

fn page_number(total, per_page) { return named_page("page", total, per_page); }

fn page_first(array, page, per_page) {
	let item = first(array);
	let skip = (page - 1) * per_page;
	while item && skip { item = next(item); skip = skip - 1; }
	return item;
}

// The base URL fixes the list or view. Keep the remaining filters and
// sort order across batches, replacing the containing page's own number.
fn feed_url(base, omit) {
	let out = m_buffer();
	m_text(out, base);
	let i = 0;
	while i < web_field_count {
		let col = web_field_name(i);
		if !m_eq(col, "page") && !contains_word(omit, col) {
			m_text(out, "&");
			m_text(out, enc_url_component(col));
			m_text(out, "=");
			m_text(out, enc_url_component(web_field_value(i)));
		}
		i = i + 1;
	}
	return m_data(out);
}

// Each scrollable list has its own identity, even when several share a page.
// The next batch is also a regular, filtered page for keyboard and link users.
fn feed_batch(feed, key, page, style) {
	attr(feed, "data-feed", key);
	return attr(box(feed, style), "data-feed-page", m_int(page));
}

fn feed_more(feed, url, page, limit, total, what) {
	if page * limit >= total { return 0; }
	attr(feed, "data-feed-pages", m_int((total + limit - 1) / limit));
	let next_page = m_int(page + 1);
	let more = link(feed, m_cat("Load more ", what), m_cat(url, m_cat("&page=", next_page)), "text-link feed-more");
	return attr(more, "data-feed-more", next_page);
}

fn search_box(parent, placeholder) { return search_form(parent, placeholder, web_path); }

fn search_form(parent, placeholder, clear) {
	let f = form(parent, "/filter", "GET", "search");
	input(f, "q", "search", web_get("q"), placeholder);
	submit(f, "Search", "quiet");
	if m_len(web_get("q")) { link(f, "Clear", clear, "muted"); }
	return f;
}
