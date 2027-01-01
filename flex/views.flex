import "inventory.flex";
import "paging.flex";

// Keep the stable (julianday(timestamp), id) cursor shape used by Pupler.
// Nanodays are sufficient to round-trip millisecond timestamps.
fn history_cursor(ms, id) {
	let day = page_day(ms);
	let cursor = j_object();
	j_add(cursor, "at", j_new(6, fixed_text(day, 1000000000, 9)));
	j_add(cursor, "id", j_number(id));
	let text = j_encode(cursor);
	return j_text(enc_base64url(text, m_len(text)));
}

fn parse_cursor() {
	let text = web_get("cursor");
	if !m_len(text) { return 0; }
	if m_len(text) > 256 { return field_error("cursor"); }
	let raw = enc_base64url_decode(text);
	if !raw || m_len(raw) != enc_base64url_size(text) { return field_error("cursor"); }
	let cursor = j_parse(raw);
	let at = j_get(cursor, "at");
	if !only_fields(cursor, "at id") || ident(cursor) <= 0 || (j_kind(at) != 6 && j_kind(at) != 1) { return field_error("cursor"); }
	let ms = page_time(scaled(scalar_text(at), 9));
	if problem || !valid_instant(ms) { return field_error("cursor"); }
	put(cursor, "ms", j_number(ms));
	return cursor;
}

fn history_page(name, rows, offset, limit) {
	let cursor = parse_cursor();
	if problem { return 0; }
	let result = j_object();
	let field = "entries";
	if m_eq(name, "receipts") { field = "receipts"; }
	let records = j_add(result, field, j_array());
	let date = date_column(name);
	let page = page_init(m_take(32), offset, limit);
	let before = j_integer(cursor, "ms");
	let before_id = ident(cursor);
	let i = 0;
	let more = 0;
	while i < size_of(rows) && !more {
		let raw = item_at(rows, i);
		let ms = instant(raw_field(name, raw, date));
		let id = word(raw, 0);
		if page_older(ms, id, before, before_id) && (!m_eq(name, "time_entries") || word(raw, 5)) {
			let action = page_offer(page, ms, id);
			if action < 0 { more = 1; }
			if action > 0 { j_add(records, 0, with_references(name, record(name, raw))); }
		}
		i = i + 1;
	}
	if more { j_add(result, "next_cursor", history_cursor(page_last_time(page), page_last_id(page))); }
	else { j_add(result, "next_cursor", nothing()); }
	return result;
}

fn receipt_view(totals) {
	if totals {
		if !can("spending:read") { return denied(); }
		if !check_params("view group_id q before") { return 0; }
	} else if !check_params("view group_id q before cursor limit") { return 0; }
	if !totals && web_has("cursor") && !m_len(web_get("cursor")) { return field_error("cursor"); }
	let rows = select_rows("receipts", 1);
	if !totals {
		let limit = number_param("limit", 40, 100);
		if limit < 1 { return field_error("limit"); }
		return history_page("receipts", rows, 0, limit);
	}
	return receipt_totals(rows, 1);
}

fn receipt_totals(rows, grouped) {
	let result = j_array();
	let groups = buckets(result, 64);
	let i = 0;
	while i < size_of(rows) && !problem {
		let raw = item_at(rows, i);
		let group = 0;
		if grouped { group = word(raw, 1); }
		let key = m_cat(m_int(group), m_cat("/", word(raw, 4)));
		let row = group_by(groups, key);
		if !first(row) {
			j_add(row, "group_id", nullable_id(group));
			j_add(row, "currency", j_text(word(raw, 4)));
			j_add(row, "total_amount", nothing());
			j_add(row, "unknown_count", j_number(0));
		}
		add_total(row, "receipt_count", 1);
		if !word(raw, 5) { add_total(row, "unknown_count", 1); }
		else {
			if !j_kind(j_get(row, "total_amount")) { put(row, "total_amount", j_number(0)); }
			add_total(row, "total_amount", scaled(word(raw, 5), 6));
		}
		i = i + 1;
	}
	let row = first(result);
	while row {
		if j_kind(j_get(row, "total_amount")) == 1 { put(row, "total_amount", j_new(6, fixed_text(j_integer(row, "total_amount"), 1000000, 6))); }
		row = next(row);
	}
	return sort_groups(result, "group_id", 0);
}

fn shopping_view(overview) {
	if !check_params("view") { return 0; }
	let rows = select_rows("shopping_list_items", 0);
	let out = j_object();
	let items = j_add(out, "items", j_array());
	let counts = j_object();
	let total = 0;
	let i = 0;
	while i < size_of(rows) {
		let index = i;
		if overview { index = size_of(rows) - i - 1; }
		let raw = item_at(rows, index);
		if word(raw, 7) { add_total(counts, m_int(word(raw, 1)), 1); }
		else if !overview { j_add(items, 0, with_references("shopping_list_items", record("shopping_list_items", raw))); }
		else if !word(raw, 8) {
			if total < 8 { j_add(items, 0, project_fields(record("shopping_list_items", raw), "id name quantity unit")); }
			total = total + 1;
		}
		i = i + 1;
	}
	if overview { j_add(out, "total", j_number(total)); }
	else { j_add(out, "removed_counts", counts); }
	return out;
}

fn descriptions() {
	if !can("projects:read") { return denied(); }
	if !check_params("view user_id project_id q") { return 0; }
	let owner = report_owner();
	let project = number_param("project_id", 0, 9007199254740991);
	if project < 1 { return field_error("project_id"); }
	return time_descriptions(owner, project, web_get("q"));
}

// Match each word anywhere in the visible option, in any order. Keep the
// description separate so it can also serve as the per-project deduplication key.
fn timer_option(project, description, terms, seen) {
	if word(project, 4) { return 0; }
	let id = word(project, 0);
	let name = word(project, 2);
	let client = 0;
	if can("clients:read") { client = word(raw_by_id("clients", word(project, 1)), 1); }
	let value = "";
	if seen {
		description = trim(description);
		if !m_len(description) { return 0; }
		value = lowercase(description);
	}
	if terms {
		let label = lowercase(m_cat(name, m_cat(" ", client)));
		let find = ffi_symbol(libc, "strstr");
		while terms {
			let term = j_value(terms);
			if !ffi_call(find, label, term, 0, 0, 0, 0) && !ffi_call(find, value, term, 0, 0, 0, 0) { return 0; }
			terms = next(terms);
		}
	}
	if seen {
		let group = group_by(seen, m_cat(m_int(id), m_cat("/", value)));
		if first(group) { return 0; }
		j_add(group, "seen", boolean(1));
	}
	let row = j_object();
	j_add(row, "project_id", nullable_id(id));
	j_add(row, "project", maybe_text(name));
	j_add(row, "client", maybe_text(client));
	j_add(row, "description", maybe_text(description));
	return row;
}

fn timer_history_option(raw, terms, seen) {
	// Team reports let admins see other users' entries. Suggestions are personal.
	if word(raw, 1) != user_id() || !word(raw, 3) { return 0; }
	let id = word(raw, 2);
	let project = raw_by_id("projects", id);
	if id && !project { return 0; }
	return timer_option(project, word(raw, 3), terms, seen);
}

// Promote exact project names and prefixes before pagination. Otherwise a
// client or many partial matches can push the requested name onto a later page.
fn timer_projects(query) {
	let rows = ordered_selection("projects", 0, 1);
	let n = size_of(rows);
	if !m_len(query) || n < 2 { return rows; }
	let mark = m_mark();
	let ranks = m_take(n);
	let i = 0;
	while i < n {
		let temp = m_mark();
		let name = lowercase(word(item_at(rows, i), 2));
		let rank = 2;
		if m_eq(name, query) { rank = 0; }
		else if starts(name, query) { rank = 1; }
		store8(ranks + i, rank);
		m_reset(temp);
		i = i + 1;
	}
	// Preserve the collection's name and ID order within each rank.
	let ordered = m_take(n * 8);
	let dest = ordered;
	let rank = 0;
	while rank < 3 {
		i = 0;
		while i < n {
			if load8(ranks + i) == rank {
				store64(dest, item_at(rows, i));
				dest = dest + 8;
			}
			i = i + 1;
		}
		rank = rank + 1;
	}
	m_copy(rows + 8, ordered, n * 8);
	m_reset(mark);
	return rows;
}

// Keep projects independently pageable so a busy project cannot hide
// unused projects. Personal pins come before the newest matching entries.
fn timer_option_page(result, terms, offset, limit, rows) {
	let history = !rows;
	let pins = 0;
	let pinned = 0;
	let seen = 0;
	if history {
		pins = select_rows("time_quick_actions", 0);
		pinned = size_of(pins);
		rows = select_rows("time_entries", 0);
		seen = buckets(0, offset + limit);
	}
	let i = 0;
	let found = 0;
	while i < pinned + size_of(rows) {
		let option = 0;
		if i < pinned { option = timer_history_option(item_at(pins, i), terms, seen); }
		else if history { option = timer_history_option(item_at(rows, i - pinned), terms, seen); }
		else { option = timer_option(item_at(rows, i), 0, terms, 0); }
		if option {
			if found == offset + limit { return 1; }
			if found >= offset { j_add(result, 0, option); }
			found = found + 1;
		}
		i = i + 1;
	}
	return 0;
}

fn timer_options() {
	if !can("projects:read") { return denied(); }
	if !check_params("view q offset limit projects_only") { return 0; }
	let offset = number_param("offset", 0, 9007199254740991);
	let limit = number_param("limit", 10, 50);
	let projects_only = number_param("projects_only", 0, 1);
	if problem { return 0; }
	if !limit { return field_error("limit"); }
	let query = lowercase(trim(web_get("q")));
	let terms = first(split(query, 32));
	let out = j_object();
	let projects = j_add(out, "projects", j_array());
	let descriptions = j_add(out, "descriptions", j_array());
	let more = timer_option_page(projects, terms, offset, limit, timer_projects(query));
	if !projects_only && timer_option_page(descriptions, terms, offset, limit, 0) { more = 1; }
	j_add(out, "more", boolean(more));
	return out;
}

fn time_descriptions(owner, project, search) {
	let rows = scan("time_entries");
	let grouped = j_array();
	let names = buckets(grouped, count(rows));
	let i = 0;
	let query = lowercase(trim(search));
	let find = ffi_symbol(libc, "strstr");
	while i < count(rows) {
		let raw = at(rows, i);
		if word(raw, 2) == project && (owner < 0 || word(raw, 1) == owner) && raw_visible("time_entries", raw) {
			let text = trim(word(raw, 3));
			let value = lowercase(text);
			if m_len(text) && ffi_call(find, value, query, 0, 0, 0, 0) {
				let row = group_by(names, value);
				if !first(row) || compare(word(raw, 4), field(row, "latest")) > 0 {
					put(row, "text", j_text(text));
					put(row, "latest", j_text(word(raw, 4)));
				}
				add_total(row, "count", 1);
			}
		}
		i = i + 1;
	}
	return ranked_suggestions(j_array(), first(grouped), 12, 1);
}

fn project_usage(row, project, date, ms) {
	if !j_get(row, "project_id") {
		j_add(row, "project_id", nullable_id(project));
		j_add(row, "entry_count", j_number(0));
		j_add(row, "total_seconds", j_number(0));
		j_add(row, "latest_started_at", j_text(""));
	}
	if date {
		add_total(row, "entry_count", 1);
		add_total(row, "total_seconds", ms);
		if !m_len(j_string(row, "latest_started_at")) { put(row, "latest_started_at", j_text(date)); }
	}
	return row;
}

fn quick_usage(actions, project, description, date, ms, star) {
	let text = trim(description);
	let row = group_by(actions, m_cat(m_int(project), m_cat("/", text)));
	if !first(row) {
		j_add(row, "description", j_text(text));
		j_add(row, "starred", boolean(star));
	}
	return project_usage(row, project, date, ms);
}

// Pinned actions are always personal, even when an admin views team usage.
// Insert them newest first so they retain that order as we accumulate entries.
fn quick_index(actions, capacity) {
	let quick = buckets(actions, capacity);
	if !can("projects:read") { return quick; }
	let stars = select_rows("time_quick_actions", 0);
	let i = 0;
	while i < size_of(stars) {
		let star = item_at(stars, i);
		let id = word(star, 2);
		if !word(raw_by_id("projects", id), 4) { quick_usage(quick, id, word(star, 3), 0, 0, word(star, 0)); }
		i = i + 1;
	}
	return quick;
}

fn suggestion_precedes(a, b, descriptions) {
	if descriptions {
		let recent = compare(field(a, "latest"), field(b, "latest"));
		if recent { return recent > 0; }
		let frequency = j_integer(a, "count") - j_integer(b, "count");
		if frequency { return frequency > 0; }
		return compare(field(a, "text"), field(b, "text")) < 0;
	}
	let diff = j_integer(a, "entry_count") - j_integer(b, "entry_count");
	if diff { return diff > 0; }
	diff = compare(j_string(a, "latest_started_at"), j_string(b, "latest_started_at"));
	if diff { return diff > 0; }
	diff = j_integer(a, "project_id") - j_integer(b, "project_id");
	if diff { return diff < 0; }
	return compare(j_string(a, "description"), j_string(b, "description")) < 0;
}

// Keep only the best eight automatic suggestions instead of sorting every
// distinct description in a long time history. Never drop a pinned action.
fn ranked_actions(actions) {
	let result = j_array();
	let row = first(actions);
	let room = 8;
	while row && truth(row, "starred") {
		let following = next(row);
		j_add(result, 0, row);
		room = room - 1;
		row = following;
	}
	return finish_durations(ranked_suggestions(result, row, room, 0));
}

// Count all occurrences before truncating. A late tie on the newest
// timestamp can still displace a less frequent suggestion.
fn ranked_suggestions(result, row, room, descriptions) {
	if room <= 0 { return result; }
	let best = m_take(8 * room);
	let n = 0;
	while row {
		if descriptions || j_integer(row, "project_id") {
			let i = n;
			while i && suggestion_precedes(row, load64(best + (i - 1) * 8), descriptions) {
				if i < room { store64(best + i * 8, load64(best + (i - 1) * 8)); }
				i = i - 1;
			}
			if i < room {
				store64(best + i * 8, row);
				if n < room { n = n + 1; }
			}
		}
		row = next(row);
	}
	let i = 0;
	while i < n {
		row = load64(best + i * 8);
		j_add(result, 0, row);
		i = i + 1;
	}
	return result;
}

fn timer_view(history) {
	let owner = report_owner();
	if problem { return 0; }
	if history {
		if !check_params("view user_id cursor before") { return 0; }
		return history_page("time_entries", select_rows("time_entries", 1), 0, 50);
	}
	if !check_params("view user_id offset") { return 0; }
	let offset = number_param("offset", 0, 9007199254740991);
	let rows = select_rows("time_entries", 1);
	let running = 0;
	let total = 0;
	let years = j_array();
	let by_year = buckets(years, 8);
	let usage = j_array();
	let projects = buckets(usage, 64);
	let actions = j_array();
	let quick = quick_index(actions, size_of(rows));
	let i = 0;
	let now = wall_ms();
	while i < size_of(rows) && !problem {
		let raw = item_at(rows, i);
		let project = word(raw, 2);
		let date = word(raw, 4);
		let end = now;
		if word(raw, 5) {
			total = total + 1;
			end = instant(word(raw, 5));
			let year = group_by(by_year, m_slice(date, 4));
			if !first(year) { j_add(year, "last", j_text(date)); }
			put(year, "first", j_text(date));
		} else if !running { running = raw; }
		if can("projects:read") && !word(raw_by_id("projects", project), 4) {
			let ms = elapsed_ms(instant(date), end);
			if project { project_usage(group_by(projects, m_int(project)), project, date, ms); }
			quick_usage(quick, project, word(raw, 3), date, ms, 0);
		}
		i = i + 1;
	}
	let previous = 0;
	i = 0;
	while i < size_of(rows) {
		let raw = item_at(rows, i);
		if word(raw, 5) && (!running || word(raw, 1) == word(running, 1)) && (!previous || compare(word(raw, 5), previous) > 0) { previous = word(raw, 5); }
		i = i + 1;
	}
	if offset >= total {
		offset = 0;
		if total { offset = (total - 1) / 50 * 50; }
	}
	let page = history_page("time_entries", rows, offset, 50);
	if !page { return 0; }
	j_add(page, "total", j_number(total));
	j_add(page, "offset", j_number(offset));
	j_add(page, "limit", j_number(50));
	j_add(page, "history_years", years);
	j_add(page, "previous_ended_at", maybe_text(previous));
	j_add(page, "project_usage", finish_durations(usage));
	if running { j_add(page, "running", with_references("time_entries", record("time_entries", running))); }
	else { j_add(page, "running", nothing()); }
	j_add(page, "quick_actions", ranked_actions(actions));
	return page;
}

fn collection_view(name, view) {
	if m_eq(name, "inventory_containers") && m_eq(view, "tree") { return inventory_summary(); }
	if m_eq(name, "shopping_list_items") && contains_word("board overview", view) { return shopping_view(m_eq(view, "overview")); }
	if m_eq(name, "time_entries") {
		if m_eq(view, "timer-options") { return timer_options(); }
		if m_eq(view, "descriptions") { return descriptions(); }
		if contains_word("timer history", view) { return timer_view(m_eq(view, "history")); }
	}
	if m_eq(name, "receipts") && contains_word("page totals", view) { return receipt_view(m_eq(view, "totals")); }
	return field_error("view");
}
