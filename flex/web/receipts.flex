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
		j_add(value, "count", j_number(0));
	}
	return value;
}

fn receipt_path(view) {
	return feed_url(m_cat("/receipts?", view), "view group_id");
}

fn receipt_amount(row) {
	if !m_len(field(row, "total_amount")) { return "—"; }
	return m_cat(cents_text(scaled(field(row, "total_amount"), 2)), m_cat(" ", field(row, "currency")));
}

fn receipt_header(parent, group, target) {
	let name = field(group, "name");
	let n = j_integer(group, "count");
	let head = box(parent, "receipt-head");
	let top = box(head, "card-heading");
	if target { link(top, name, target, "row-title"); }
	else { title(top, name); }
	node(top, "small", "pill", m_int(n));
	let total = first(j_get(group, "totals"));
	if !can("spending:read") { total = 0; }
	let shown = 0;
	while total && (!target || shown < 4) && !problem {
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
	return head;
}

fn receipt_card(parent, row) {
	let line = link(parent, 0, detail_route("receipts", ident(row)), "record");
	move_handle(line, "receipts", ident(row));
	let main = box(line, "row-main");
	node(main, "strong", "row-title", field(row, "store_name"));
	moment(main, field(row, "purchased_at"), "date");
	node(line, "strong", "number", receipt_amount(row));
	return line;
}

fn receipt_limit(compact) {
	if compact { return 10; }
	return 20;
}

// A column follows the same filtered group URL as "View all", with compact
// rows and its own page number independent of the board's group pages.
fn receipt_feed(parent, group, target, page, compact) {
	let feed = box(parent, "receipt-feed");
	let key = m_cat("receipts-", m_int(ident(group)));
	if compact {
		key = m_cat("column-", m_int(ident(group)));
		target = m_cat(target, "&view=column");
	} else if !ident(group) && !m_len(web_get("group_id")) { key = "receipts-all"; }
	let batch = feed_batch(feed, key, page, "receipt-batch");
	let raw = first(j_get(group, "items"));
	while raw && !problem {
		let row = record("receipts", j_value(raw));
		if compact { receipt_card(batch, row); }
		else { record_line(batch, "receipts", row); }
		raw = next(raw);
	}
	let n = j_integer(group, "count");
	if !n { empty_state(batch, "No receipts match this search."); }
	feed_more(feed, target, page, receipt_limit(compact), n, "receipts");
	return feed;
}

fn receipt_column(parent, group) {
	let id = ident(group);
	let value = "null";
	if id { value = m_int(id); }
	let target = receipt_path(m_cat("group_id=", value));
	receipt_header(parent, group, target);
	drop_area(parent, "group", id);
	let n = j_integer(group, "count");
	if n {
		let feed = receipt_feed(parent, group, target, 1, 1);
		attr(feed, "role", "region");
		attr(feed, "aria-label", field(group, "name"));
		attr(feed, "tabindex", "0");
	}
	let foot = box(parent, "card-heading");
	if can("receipts:write") { link(foot, "+ Receipt", m_cat("/receipts/new?group_id=", value), "text-link"); }
	if n { link(foot, "View all →", target, "text-link"); }
	return parent;
}

fn receipt_list(parent, group, rows) {
	receipt_header(box(parent, "card receipt-summary"), group, 0);
	let filter = web_get("group_id");
	let target = receipt_path("view=list");
	if m_len(filter) { target = receipt_path(m_cat("group_id=", enc_url_component(filter))); }
	let compact = m_len(filter) && m_eq(web_get("view"), "column");
	let limit = receipt_limit(compact);
	let page = page_number(size_of(rows), limit);
	if page > 1 { link(parent, "Back to first receipt", target, "text-link"); }
	let items = j_add(group, "items", j_array());
	let i = (page - 1) * limit;
	while i < page * limit && i < size_of(rows) {
		j_add(items, 0, j_new(7, item_at(rows, i)));
		i = i + 1;
	}
	return receipt_feed(box(parent, "card records"), group, target, page, compact);
}

// Group details start at the newest purchase. Later pages use the same
// date and ID ordering on the filtered receipts page.
fn related_receipts(card, id, target) {
	let group = j_object();
	j_add(group, "id", j_number(id));
	let items = j_add(group, "items", j_array());
	let rows = select_rows("receipts", 0);
	let limit = receipt_limit(0);
	let n = 0;
	let i = 0;
	while i < size_of(rows) {
		let raw = item_at(rows, i);
		if word(raw, 1) == id {
			if n < limit { j_add(items, 0, j_new(7, raw)); }
			n = n + 1;
		}
		i = i + 1;
	}
	j_add(group, "count", j_number(n));
	return receipt_feed(card, group, target, 1, 0);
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
	if !board { return receipt_list(parent, group, rows); }
	let limit = receipt_limit(1);
	let n = array_len(groups);
	let page = page_number(n, 6);
	let url = receipt_path("view=board");
	if page > 1 { link(parent, "Back to first group", url, "text-link"); }
	let feed = box(parent, "receipt-groups");
	let grid = feed_batch(feed, "receipt-groups", page, "receipt-board");
	let start = page_first(groups, page, 6);
	group = start;
	let i = 0;
	while group && i < 6 {
		j_add(group, "items", j_array());
		group = next(group);
		i = i + 1;
	}
	i = 0;
	while i < size_of(rows) && !problem {
		let raw = item_at(rows, i);
		let bucket = group_bucket(index, word(raw, 1));
		let items = j_get(bucket, "items");
		if items && array_len(items) < limit { j_add(items, 0, j_new(7, raw)); }
		i = i + 1;
	}
	group = start;
	i = 0;
	while group && i < 6 && !problem {
		receipt_column(box(grid, "card receipt-column"), group);
		i = i + 1;
		group = next(group);
	}
	if !n { empty_state(grid, "No receipts match this search."); }
	feed_more(feed, url, page, 6, n, "groups");
	return feed;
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
