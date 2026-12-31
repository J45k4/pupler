import "integrations.flex";

fn move_handle(el, kind, id) {
	if !resource_allowed(j_string(routes, kind), 1) { return el; }
	attr(el, "draggable", "true");
	attr(el, "data-move", kind);
	return attr(el, "data-record", m_int(id));
}

fn drop_area(el, kind, id) {
	if m_eq(kind, "group") && !can("receipts:write") { return el; }
	if m_eq(kind, "container") && !can("inventory:write") { return el; }
	attr(el, "data-drop", kind);
	return attr(el, "data-dest", m_int(id));
}

fn group_bucket(index, id) {
	let value = group_by(index, m_int(id));
	if !first(value) {
		let name = "Ungrouped";
		if id { name = field(get("groups", id), "name"); }
		j_add(value, "id", j_number(id));
		j_add(value, "name", j_text(name));
		j_add(value, "totals", j_array());
		j_add(value, "items", j_array());
		j_add(value, "count", j_number(0));
	}
	return value;
}

fn receipt_path(view) {
	let path = m_cat("/receipts?", view);
	if m_len(web_get("q")) { path = m_cat(path, m_cat("&q=", enc_url_component(web_get("q")))); }
	if m_len(web_get("before")) { path = m_cat(path, m_cat("&before=", enc_url_component(web_get("before")))); }
	return path;
}

fn receipt_amount(row) {
	if !m_len(field(row, "total_amount")) { return "—"; }
	return m_cat(cents_text(scaled(field(row, "total_amount"), 2)), m_cat(" ", field(row, "currency")));
}

fn receipt_column(parent, group, full) {
	let id = ident(group);
	let name = field(group, "name");
	let value = "null";
	if id { value = m_int(id); }
	let target = receipt_path(m_cat("group_id=", value));
	let n = j_integer(group, "count");
	let head = box(parent, "receipt-head");
	let top = box(head, "card-heading");
	if full { title(top, name); }
	else { link(top, name, target, "row-title"); }
	node(top, "small", "pill", m_int(n));
	let total = first(j_get(group, "totals"));
	if !can("spending:read") { total = 0; }
	let shown = 0;
	while total && (full || shown < 4) && !problem {
		let amount = receipt_amount(total);
		let missing = j_integer(total, "unknown_count");
		if missing {
			if !j_kind(j_get(total, "total_amount")) { amount = field(total, "currency"); }
			amount = m_cat(amount, m_cat(" · ", m_cat(m_int(missing), " unknown")));
		}
		node(head, "strong", "number", amount);
		total = next(total);
		shown = shown + 1;
	}
	if total { link(head, "All currencies", target, "text-link"); }
	if full { return head; }
	drop_area(parent, "group", id);
	let raw = first(j_get(group, "items"));
	while raw {
		let row = record("receipts", j_value(raw));
		let line = link(parent, 0, detail_route("receipts", ident(row)), "record");
		move_handle(line, "receipts", ident(row));
		let main = box(line, "row-main");
		node(main, "strong", "row-title", field(row, "store_name"));
		moment(main, field(row, "purchased_at"), "date");
		node(line, "strong", "number", receipt_amount(row));
		raw = next(raw);
	}
	let foot = box(parent, "card-heading");
	if can("receipts:write") { link(foot, "+ Receipt", m_cat("/receipts/new?group_id=", value), "text-link"); }
	if n { link(foot, "View all →", target, "text-link"); }
	return head;
}

// The filtered totals are the same ones returned by the receipt API.
// Only materialize the latest cards per group, even for long histories.
fn receipt_board(parent, rows) {
	let groups = j_array();
	let index = buckets(groups, count(scan("groups")) + 1);
	let filter = web_get("group_id");
	let board = !m_len(filter) && !m_eq(web_get("view"), "list") && count(scan("groups"));
	let controls = box(parent, "actions");
	if !board && count(scan("groups")) { link(controls, "Group board", receipt_path("view=board"), "button quiet small"); }
	if board || m_len(filter) { link(controls, "All receipts", receipt_path("view=list"), "button quiet small"); }
	if board && !m_len(web_get("q")) && !m_len(web_get("before")) {
		group_bucket(index, 0);
		let all = scan("groups");
		let i = 0;
		while i < count(all) { group_bucket(index, word(at(all, i), 0)); i = i + 1; }
	}
	let totals = first(receipt_totals(rows, board));
	let group = 0;
	if !board {
		let id = m_number(filter);
		if id <= 0 { id = 0; }
		group = group_bucket(index, id);
		if !m_len(filter) { put(group, "name", j_text("All receipts")); }
	}
	while totals && !problem {
		if board { group = group_bucket(index, j_integer(totals, "group_id")); }
		add_total(group, "count", j_integer(totals, "receipt_count"));
		let following = next(totals);
		j_add(j_get(group, "totals"), 0, totals);
		totals = following;
	}
	if !board { receipt_column(box(parent, "card receipt-summary"), first(groups), 1); return 0; }
	let i = 0;
	while i < size_of(rows) && !problem {
		let raw = item_at(rows, i);
		let bucket = group_bucket(index, word(raw, 1));
		let items = j_get(bucket, "items");
		if array_len(items) < 10 { j_add(items, 0, j_new(7, raw)); }
		i = i + 1;
	}
	let n = array_len(groups);
	let page = page_number(n, 6);
	let grid = box(parent, "receipt-board");
	group = first(groups);
	i = 0;
	while group && i < page * 6 && !problem {
		if i >= (page - 1) * 6 { receipt_column(box(grid, "card receipt-column"), group, 0); }
		i = i + 1;
		group = next(group);
	}
	if !n { empty_state(grid, "No receipts match this search."); }
	pager(parent, n, page, 6);
	return grid;
}

fn receipt_filters(parent) {
	let filters = form(parent, "/filter", "GET", "search receipt-filters");
	input(field_box(filters, "Store"), "q", "search", web_get("q"), "Search receipts");
	let group = web_get("group_id");
	let control = ref_select(field_box(filters, "Group"), "group_id", group, 0);
	ui_text(load64(control + 40), "All groups");
	option(control, "null", "Ungrouped", m_eq(group, "null"));
	let newest = "";
	if m_len(web_get("before")) {
		let end = instant(web_get("before"));
		if !valid_instant(end) || !valid_instant(end - 1) { return field_error("before"); }
		newest = date_part(end - 1, "%04Y-%m-%d", 1);
	}
	let date = input(field_box(filters, "Through"), "newest", "text", newest, "d.m.yyyy");
	attr(date, "data-date", "day");
	submit(filters, "Apply", "quiet");
	if m_len(web_get("q")) || m_len(group) || m_len(newest) { link(filters, "Clear", "/receipts", "muted"); }
	return filters;
}
