import "forms.flex";

fn item_quantity(row) { return m_cat(field(row, "quantity"), m_cat(" ", field(row, "unit"))); }

fn list_item(parent, name, row) {
	let id = ident(row);
	let done = truth(row, "done") || j_integer(row, "status") == 2;
	let archived = m_len(field(row, "removed_at")) || j_integer(row, "status") == 3;
	let can_edit = may_edit(name, row);
	let path = m_cat("/api", detail_route(name, id));
	let line = box(parent, "list-item");
	if archived && shopping(name) { attr(line, "data-keep-item", m_int(id)); }
	if done { ui_class(line, "list-item done"); }
	if can_tick(name, row) {
		let f = form(line, path, "PATCH", "inline");
		let label = m_cat("Complete ", record_title(name, row));
		let col = "status";
		if shopping(name) { col = "done"; }
		let check = ui_value(node(f, "check", 0, label), done);
		attr(check, "name", col);
		attr(check, "data-toggle", col);
	}
	let main = box(line, "row-main");
	link(main, record_title(name, row), detail_route(name, id), "row-title");
	if m_len(field(row, "due_at")) { moment(main, field(row, "due_at"), "datetime"); }
	if shopping(name) { node(line, "small", "quantity", item_quantity(row)); }
	else if archived && !can_edit { node(line, "small", "muted", "Archived"); }
	if can_edit {
		if archived {
			if shopping(name) { toggle_action(line, path, "removed", "false", "Restore"); }
			else { toggle_action(line, path, "status", "1", "Restore"); }
		} else if shopping(name) {
			let f = toggle_action(line, path, "removed", "true", "×");
			attr(f, "title", m_cat("Remove ", record_title(name, row)));
		} else if done { toggle_action(line, path, "status", "3", "Archive"); }
	}
	return line;
}

fn quick_add(parent, name, id) {
	let f = form(parent, m_cat("/api", route(name)), "POST", "quick-add");
	hidden(f, list_key(name), m_int(id));
	let hint = "Add a task";
	if shopping(name) { hint = "Add an item"; }
	let el = required(input(f, main_field(name), "text", 0, hint));
	attr(el, "autocomplete", "off");
	attr(el, "data-clear", "");
	if m_eq(name, "todos") { attr(el, "data-keep-focus", ""); }
	if shopping(name) {
		hidden(f, "done", "false");
		let qty = input(f, "quantity", "text", "1", "Quantity");
		attr(qty, "inputmode", "decimal");
		attr(qty, "data-decimal", "");
		input(f, "unit", "text", "pcs", "Unit");
	}
	submit(f, "Add", "primary");
	return f;
}

fn list_details_link(parent, name, list) {
	let text = "Details";
	if may_edit(name, list) { text = "Manage"; }
	return link(parent, text, detail_route(name, ident(list)), "text-link");
}

fn list_items_url(name, id) {
	let key = m_cat(list_key(name), m_cat("=", m_int(id)));
	return m_cat(route(item_table(name)), m_cat("?", key));
}

fn list_footer(card, name, list, pending, complete, removed) {
	let foot = box(card, "list-footer");
	let dest = list_items_url(name, ident(list));
	if shopping(name) {
		link(foot, m_cat(m_int(complete), " bought"), m_cat(dest, "&done=true"), "muted");
		link(foot, m_cat(m_int(removed), " removed"), m_cat(dest, "&removed=true"), "muted");
	} else {
		link(foot, m_cat(m_int(pending), " open"), m_cat(dest, "&status=1"), "muted");
		link(foot, m_cat(m_int(complete), " done"), m_cat(dest, "&status=2"), "muted");
		link(foot, m_cat(m_int(removed), " archived"), m_cat(dest, "&status=3"), "muted");
	}
	list_details_link(foot, name, list);
	return foot;
}

// Keep filters only on the dedicated list page. The board and sharing
// page use their own unrelated "page" for lists and members.
fn filtered_todo_url(id, omit) {
	let out = m_buffer();
	m_text(out, list_items_url("todo_lists", id));
	let i = 0;
	while i < web_field_count {
		let col = web_field_name(i);
		if !contains_word("todo_list_id page", col) && !m_eq(omit, col) {
			m_text(out, "&");
			m_text(out, enc_url_component(col));
			m_text(out, "=");
			m_text(out, enc_url_component(web_field_value(i)));
		}
		i = i + 1;
	}
	return m_data(out);
}

// select_rows checks account and list access before paging. Share one
// window across all three sections, counting matches even after it fills.
fn todo_section(batch, rows, id, state, window) {
	let n = 0;
	let shown = 0;
	let i = 0;
	while i < size_of(rows) {
		let raw = item_at(rows, i);
		if word(raw, 1) == id && word(raw, 4) == state {
			if page_offer(window, 0, word(raw, 0)) > 0 {
				if state > 1 && !shown {
					let caption = "Done";
					if state == 3 { caption = "Archived"; }
					let section = node(batch, "h3", "todo-section", caption);
					if n { attr(section, "data-continued", ""); }
				}
				list_item(batch, "todos", record("todos", raw));
				shown = 1;
			}
			n = n + 1;
		}
		i = i + 1;
	}
	return n;
}

fn todo_feed(card, list, rows, board) {
	let id = ident(list);
	let limit = 16;
	let page = 1;
	let url = list_items_url("todo_lists", id);
	if !board && m_eq(web_path, "/todos") {
		page = page_number(size_of(rows), limit);
		url = filtered_todo_url(id, "page");
	}
	if page > 1 { link(card, "Back to first task", url, "text-link"); }
	let feed = box(card, "todo-feed");
	let batch = box(feed, "todo-batch");
	attr(batch, "data-todo-page", m_int(page));
	let window = page_init(m_take(32), (page - 1) * limit, limit);
	let open = todo_section(batch, rows, id, 1, window);
	let done = todo_section(batch, rows, id, 2, window);
	let archived = todo_section(batch, rows, id, 3, window);
	let total = open + done + archived;
	attr(feed, "data-todo-list", m_int(id));
	attr(feed, "data-todo-pages", m_int((total + limit - 1) / limit));
	if board && total {
		attr(feed, "role", "region");
		attr(feed, "aria-label", field(list, "name"));
		attr(feed, "tabindex", "0");
	}
	if !total { empty_state(batch, "No tasks to show."); }
	if page * limit < total {
		let next_page = m_int(page + 1);
		let more = link(feed, "Load more tasks", m_cat(url, m_cat("&page=", next_page)), "text-link todo-more");
		attr(more, "data-more-todos", next_page);
	}
	if board { list_footer(card, "todo_lists", list, open, done, archived); }
	return feed;
}

fn todo_filter(parent, base, state, text) {
	let url = base;
	if state { url = m_cat(base, m_cat("&status=", m_int(state))); }
	let tab = link(parent, text, url, 0);
	let current = web_get("status");
	if (!state && !m_len(current)) || state == m_number(current) { attr(tab, "aria-current", "page"); }
	return tab;
}

fn todo_group_page(parent, id) {
	let list = get("todo_lists", id);
	if !visible("todo_lists", list) { return missing(); }
	let nav = box(parent, "page-heading");
	link(nav, "← Todo lists", "/todos", "text-link");
	list_details_link(nav, "todo_lists", list);
	let top = heading(parent, field(list, "name"));
	if list_access("todos", id, user_id(), member_for("todo_lists", list), 3) {
		link(top, "+ Add task", m_cat("/todos/new?todo_list_id=", m_int(id)), "button primary");
	}
	let filters = box(parent, "tabs");
	let base = filtered_todo_url(id, "status");
	todo_filter(filters, base, 0, "All tasks");
	todo_filter(filters, base, 1, "Open");
	todo_filter(filters, base, 2, "Done");
	todo_filter(filters, base, 3, "Archived");
	search_form(parent, "Search tasks", filtered_todo_url(id, "q"));
	return todo_feed(box(parent, "card records"), list, select_rows("todos", 1), 0);
}

fn list_panel(parent, name, list, todos) {
	let id = ident(list);
	let items = item_table(name);
	let card = node(parent, "section", "card list-card", 0);
	let path = detail_route(name, id);
	if !shopping(name) { path = list_items_url(name, id); }
	card_heading(card, field(list, "name"), path);
	let member = member_for(name, list);
	if list_access(name, id, user_id(), member, 3) { quick_add(card, items, id); }
	else if list_access(name, id, user_id(), member, 2) { note(card, "Check and uncheck items"); }
	else { note(card, "View only"); }
	if !shopping(name) {
		todo_feed(card, list, todos, 1);
		return card;
	}
	let rows = scan(items);
	let pending = 0;
	let complete = 0;
	let removed = 0;
	let i = count(rows);
	while i > 0 {
		i = i - 1;
		let raw = at(rows, i);
		if word(raw, 1) == id {
			if raw_field(items, raw, "removed_at") { removed = removed + 1; }
			else if raw_field(items, raw, "done") { complete = complete + 1; }
			else {
				pending = pending + 1;
				if pending <= 10 { list_item(card, items, record(items, raw)); }
			}
		}
	}
	if !pending {
		let text = "All caught up.";
		if !complete && !removed { text = "No items yet."; }
		empty_state(card, text);
	}
	if pending > 10 { link(card, m_cat("Show all ", m_int(pending)), list_items_url(name, id), "text-link"); }
	list_footer(card, name, list, pending, complete, removed);
	return card;
}

fn lists_page(parent, name) {
	let head = heading(parent, resource_info(name, "title"));
	if can_add(name) {
		let add = form(head, m_cat("/api", route(name)), "POST", "inline");
		attr(required(input(add, "name", "text", 0, "New list name")), "data-clear", "");
		submit(add, "+ List", "primary");
	}
	let rows = select_rows(name, 0);
	let todos = 0;
	if !shopping(name) { todos = select_rows("todos", 0); }
	let grid = box(parent, "board");
	let total = size_of(rows);
	let page = page_number(total, 6);
	let i = (page - 1) * 6;
	while i < total && i < page * 6 {
		let raw = item_at(rows, i);
		let member = member_raw(name, word(raw, 0), user_id());
		if word(member, 3) && resource_allowed(name, 1) {
			let summary = box(grid, "card card-heading");
			link(summary, word(raw, 1), detail_route(name, word(raw, 0)), "row-title");
			toggle_action(summary, m_cat("/api", detail_route(name, word(raw, 0))), "hidden", "false", "Show list");
		} else { list_panel(grid, name, record(name, raw), todos); }
		i = i + 1;
	}
	if !total {
		if can_add(name) { empty_state(grid, "Create a list to get started."); }
		else { empty_state(grid, "No lists have been shared with you."); }
	}
	pager(parent, total, page, 6);
	return grid;
}

fn manage_list(parent, name, row) {
	let path = m_cat("/api", detail_route(name, ident(row)));
	let card = box(parent, "card");
	let detail = list_detail(name, ident(row));
	let hide = "true";
	let text = "Hide from board";
	if truth(detail, "hidden") { hide = "false"; text = "Show on board"; }
	let top = card_heading(card, "Sharing", 0);
	if resource_allowed(name, 1) { toggle_action(top, path, "hidden", hide, text); }
	let manager = may_edit(name, row);
	role_help(card);
	let members = j_get(detail, "members");
	let total = array_len(members);
	let page = page_number(total, 20);
	let member = page_first(members, page, 20);
	let seen = 0;
	while member && seen < 20 {
		let line = box(card, "list-item list-member");
		let id = j_integer(member, "user_id");
		node(line, "strong", "row-main", field(j_get(member, "user"), "name"));
		let rank = member_rank(name, member_raw(name, ident(row), id));
		if manager && id != user_id() {
			let url = m_cat(path, m_cat("/members/", m_int(id)));
			let change = form(line, url, "PATCH", "inline role-edit");
			role_selector(change, name, "role", rank);
			submit(change, "Save", "quiet small");
			action(line, url, "DELETE", "Remove", "danger small");
		} else { node(line, "small", "muted", role_label(rank)); }
		member = next(member);
		seen = seen + 1;
	}
	pager(card, total, page, 20);
	if manager {
		let f = form(card, m_cat(path, "/members"), "POST", "inline");
		attr(required(input(f, "username", "text", 0, "Username")), "data-clear", "");
		role_selector(f, name, "role", 1);
		submit(f, "Share", "primary");
	}
	return card;
}

fn entry_project(row) {
	if !can("projects:read") { return 0; }
	return get("projects", j_integer(row, "project_id"));
}

fn timer_panel(parent) {
	let row = record("time_entries", running_for(user_id()));
	let card = node(parent, "section", "card timer", 0);
	let top = card_heading(card, "Timer", "/time");
	let current = "Ready";
	if row { current = "Running"; ui_class(card, "card timer running"); }
	node(top, "small", "pill", current);
	let elapsed = node(card, "div", "elapsed", "00:00:00");
	if row {
		let started = field(row, "started_at");
		ui_text(elapsed, duration(wall_ms() - instant(started)));
		attr(elapsed, "data-timer", started);
		let project = entry_project(row);
		let text = "Running timer";
		if can("time:write") { text = "Choose a project to stop"; }
		if project { text = field(project, "name"); }
		link(card, text, detail_route("time_entries", ident(row)), "row-title");
		if m_len(field(row, "description")) { note(card, field(row, "description")); }
		if !can("time:write") { moment(card, started, "datetime"); return card; }
		let controls = box(card, "actions");
		if project {
			let path = m_cat("/api", m_cat(detail_route("time_entries", ident(row)), "/stop"));
			action(controls, path, "POST", "Stop timer", "primary");
		}
		link(controls, "Edit", detail_route("time_entries", ident(row)), "button quiet");
		moment(controls, started, "datetime");
	} else if can("time:write") {
		let f = form(card, "/api/time-entries/start", "POST", "stack");
		attr(f, "data-timer-start", "");
		hidden(f, "user_id", m_int(user_id()));
		hidden(f, "project_id", "");
		input(f, "description", "text", 0, "Client, project or description");
		let controls = box(f, "timer-controls");
		submit(controls, "Start timer", "primary");
	}
	if can("projects:write") && !count(scan("projects")) { link(card, "+ Create your first project", "/projects/new", "text-link"); }
	return card;
}

fn time_row(parent, row) {
	let entry = box(parent, "record");
	if j_integer(row, "user_id") == user_id() { attr(entry, "data-keep-entry", field(row, "id")); }
	let main = link(entry, 0, detail_route("time_entries", ident(row)), "row-main");
	let project = entry_project(row);
	let text = field(project, "name");
	if !m_len(text) { text = "No project"; }
	node(main, "strong", "row-title", text);
	if m_len(field(row, "description")) { node(main, "small", "muted", field(row, "description")); }
	let start = field(row, "started_at");
	let end = field(row, "ended_at");
	if admin() && j_integer(row, "user_id") != user_id() {
		let owner = field(get("users", j_integer(row, "user_id")), "name");
		if !m_len(owner) { owner = "Unassigned"; }
		node(main, "small", "pill", owner);
	}
	if m_eq(web_path, "/time-entries") {
		let range = box(entry, "actions time-range");
		moment(range, start, "clock");
		if m_len(end) {
			label(range, "–");
			let format = "clock";
			if local_day(instant(start)) != local_day(instant(end)) { format = "datetime"; }
			moment(range, end, format);
		}
	} else { moment(entry, start, "datetime"); }
	if m_len(end) { node(entry, "strong", "number", duration(instant(end) - instant(start))); }
	else { attr(node(entry, "strong", "number", duration(wall_ms() - instant(start))), "data-timer", start); }
	if project && !m_len(field(project, "archived_at")) {
		let again = action(entry, "/api/time-entries/start", "POST", "Start again", "quiet small");
		hidden(again, "user_id", m_int(user_id()));
		hidden(again, "project_id", field(project, "id"));
		hidden(again, "description", field(row, "description"));
	}
	return entry;
}

// The year picker follows the browser's local midnight, including entries
// entered near New Year. Filter the row handles before paginating.
fn time_history(parent, rows) {
	let search = search_box(parent, "Search descriptions");
	let select = attr(node(search, "select", 0, 0), "name", "year");
	attr(select, "aria-label", "History year");
	let filter = web_get("year");
	if m_len(filter) && (m_len(filter) != 4 || m_number(filter) < 1) { return field_error("year"); }
	option(select, "", "All years", !m_len(filter));
	let years = j_object();
	let i = 0;
	let used = 0;
	let elapsed = 0;
	let now = wall_ms();
	while i < size_of(rows) {
		let raw = item_at(rows, i);
		let start = instant(word(raw, 4));
		let year = date_part(start, "%04Y", 1);
		if !j_get(years, year) {
			j_add(years, year, boolean(1));
			option(select, year, year, m_eq(year, filter));
		}
		if !m_len(filter) || m_eq(year, filter) {
			let end = now;
			if word(raw, 5) { end = instant(word(raw, 5)); }
			if end > start { elapsed = elapsed + (end - start) / 1000; }
			store64(rows + 8 + used * 8, raw);
			used = used + 1;
		}
		i = i + 1;
	}
	store64(rows, used);
	let page = page_number(used, 30);
	let summary = box(parent, "card-heading");
	title(summary, m_cat(m_int(used), " entries"));
	node(summary, "strong", "number", duration(elapsed * 1000));
	let day = 0;
	let card = 0;
	i = (page - 1) * 30;
	while i < page * 30 && i < used {
		let row = record("time_entries", item_at(rows, i));
		let started = field(row, "started_at");
		let date = date_part(instant(started), "%04Y-%m-%d", 1);
		if !m_eq(day, date) {
			card = box(parent, "card history-day");
			moment(card, started, "date");
			day = date;
		}
		time_row(card, row);
		i = i + 1;
	}
	if !used { empty_state(parent, "No entries in this period."); }
	pager(parent, used, page, 30);
	return parent;
}

fn quick_row(parent, row) {
	let line = box(parent, "list-item");
	let project = entry_project(row);
	let text = field(row, "description");
	let name = field(project, "name");
	if !m_len(name) { name = "No project"; }
	let main = box(line, "row-main");
	if !m_len(text) { node(main, "strong", "row-title", name); }
	else {
		node(main, "strong", "row-title", text);
		node(main, "small", "muted", name);
	}
	let f = action(line, "/api/time-entries/start", "POST", "Start", "quiet small");
	hidden(f, "user_id", m_int(user_id()));
	hidden(f, "project_id", field(row, "project_id"));
	hidden(f, "description", text);
	let method = "PUT";
	let label = "Pin";
	if truth(row, "starred") { method = "DELETE"; label = "Unpin"; }
	let toggle = action(line, "/api/time-quick-actions", method, label, "quiet small");
	hidden(toggle, "project_id", field(row, "project_id"));
	hidden(toggle, "description", text);
	return line;
}

fn timer_actions(top, rows) {
	let actions = box(top, "card");
	card_heading(actions, "Quick actions", "/projects");
	let all = j_array();
	let quick = quick_index(all, size_of(rows));
	let i = 0;
	while i < size_of(rows) {
		let raw = item_at(rows, i);
		let id = word(raw, 2);
		if word(raw, 1) == user_id() && id && !word(raw_by_id("projects", id), 4) {
			quick_usage(quick, id, word(raw, 3), word(raw, 4), 0, 0);
		}
		i = i + 1;
	}
	let suggestions = ranked_actions(all);
	let total = array_len(suggestions);
	let page = page_number(total, 5);
	let row = page_first(suggestions, page, 5);
	if !row { empty_state(actions, "Your frequent timers and pinned entries will appear here."); }
	i = 0;
	while row && i < 5 {
		quick_row(actions, row);
		row = next(row);
		i = i + 1;
	}
	pager(actions, total, page, 5);
	return actions;
}

fn timer_page(parent) {
	let head = heading(parent, "Timer");
	if can("time:write") { link(head, "+ Manual entry", "/time-entries/new", "button primary"); }
	let top = box(parent, "board");
	timer_panel(top);
	let rows = select_rows("time_entries", 0);
	if can("time:write") { timer_actions(top, rows); }
	let card = box(parent, "card");
	card_heading(card, "Recent entries", "/time-entries");
	let shown = 0;
	let i = 0;
	while i < size_of(rows) && shown < 12 {
		let raw = item_at(rows, i);
		if word(raw, 1) == user_id() && word(raw, 5) { time_row(card, record("time_entries", raw)); shown = shown + 1; }
		i = i + 1;
	}
	if !shown { empty_state(card, "Stopped timers and manual entries will appear here."); }
	return card;
}
