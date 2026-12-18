import "calendar.flex";

fn meter(parent, caption, value, max, text, dest) {
	let row = box(parent, "meter-row");
	if dest { link(row, caption, dest, "row-title"); }
	else { node(row, "span", "row-title", caption); }
	let bar = node(row, "progress", 0, 0);
	if value < 0 { value = 0; ui_class(row, "meter-row credit"); }
	if max <= 0 { max = 1; }
	attr(bar, "aria-label", caption);
	attr(bar, "max", m_int(max));
	attr(bar, "value", m_int(value));
	node(row, "strong", "number", text);
	return row;
}

fn time_breakdown(parent, report, project) {
	let key = "client";
	let name = "clients";
	if project { key = "project"; name = "projects"; }
	let card = box(parent, "card");
	card_heading(card, resource_info(name, "title"), route(name));
	let rows = j_get(report, m_cat(key, "_totals"));
	let page = page_number(array_len(rows), 20);
	let i = 0;
	let row = first(rows);
	while row && i < page * 20 {
		if i >= (page - 1) * 20 {
			let value = j_integer(row, "total_seconds");
			let id = j_integer(row, m_cat(key, "_id"));
			let path = 0;
			if id { path = detail_route(name, id); }
			meter(card, field(row, m_cat(key, "_name")), value, j_integer(report, "total_seconds"), duration(value * 1000), path);
		}
		i = i + 1;
		row = next(row);
	}
	if !i { empty_state(card, "No time recorded in this period."); }
	pager(card, array_len(rows), page, 20);
	return card;
}

// Day indexes represent calendar dates. Ask libc for each local midnight
// independently instead of adding 24 hours across daylight saving changes.
fn civil_hour(day, hour) {
	let date = m_cat(date_key(day), m_cat(" ", pad(hour, 2)));
	let parts = m_take(64);
	let i = 0;
	while i < 64 { store64(parts + i, 0); i = i + 8; }
	ffi_call(ffi_symbol(libc, "strptime"), date, "%Y-%m-%d %H", parts, 0, 0, 0);
	store64(parts + 32, -1);
	return ffi_call(ffi_symbol(libc, "mktime"), parts, 0, 0, 0, 0, 0) * 1000;
}

fn midnight(day) { return civil_hour(day, 0); }

fn choose_day() {
	let date = web_get("date");
	if !m_len(date) { return local_day(wall_ms()); }
	let ms = timestamp(m_cat(date, "T00:00:00Z"));
	if ms < 2678400000 || ms > 253367654400000 { field_error("date"); return local_day(wall_ms()); }
	return ms / 86400000;
}

fn periods(parent, time) {
	let choices = box(parent, "actions");
	link(choices, "7 days", "?days=7", "button quiet small");
	link(choices, "30 days", "?days=30", "button quiet small");
	link(choices, "12 months", "?days=365", "button quiet small");
	link(choices, "All time", "?range=all", "button quiet small");
	if time && admin() { link(choices, "My time", m_cat("?user_id=", m_int(user_id())), "button quiet small"); }
	return choices;
}

fn show_period(parent, from, to) {
	let line = box(parent, "inline");
	if from < 0 { label(line, "All time"); }
	else { moment(line, iso(from), "date"); label(line, "–"); moment(line, iso(to), "date"); }
	return line;
}

fn time_page_report(parent) {
	let head = heading(parent, "Time reports");
	let owner = report_owner();
	if problem { return 0; }
	let now = wall_ms();
	let end = report_end();
	let start = report_start(end, 30);
	if problem { return 0; }
	let entries = report_entries();
	let overview = m_eq(web_path, "/time/overview");
	let weekly = m_eq(web_path, "/time/weekly");
	let calendar = weekly && m_eq(web_get("view"), "calendar");
	tabs(parent, "/time/overview|Overview|/time/weekly|Weekly|/time/monthly|Monthly|/time-entries|History");
	if admin() {
		let choice = form(head, "/report", "GET", "inline");
		let person = ref_select(choice, "user_id", j_signed(owner), 0);
		ui_text(load64(person + 40), "Everyone");
		option(person, "null", "Unassigned", owner == 0);
		submit(choice, "Apply", "quiet");
	}
	let begin = 0;
	let until = 0;
	if overview { periods(parent, 1); }
	else {
		let day = choose_day();
		if weekly {
			begin = day - (day + 3) % 7;
			until = begin + 7;
		} else {
			begin = day - m_number(date_part(day * 86400000, "%d", 0)) + 1;
			until = begin + 28;
			while m_number(date_part(until * 86400000, "%d", 0)) != 1 { until = until + 1; }
		}
		start = midnight(begin);
		end = midnight(until);
		let controls = box(parent, "actions");
		let mode = "";
		if calendar { mode = "&view=calendar"; }
		link(controls, "← Previous", m_cat(period_link(begin - 1, owner), mode), "button quiet small");
		link(controls, "Today", m_cat(period_link(local_day(now), owner), mode), "text-link");
		link(controls, "Next →", m_cat(period_link(until, owner), mode), "button quiet small");
		if calendar { link(controls, "Daily totals", period_link(day, owner), "button quiet small"); }
		else if weekly { link(controls, "Week calendar", calendar_link(day, owner), "button quiet small"); }
	}
	if problem { return 0; }
	let cap = end;
	if cap > now { cap = now; }
	let report = time_summary(start, cap, "custom", owner, entries);
	parent = box(parent, "report-view");
	attr(parent, "data-report-owner", j_signed(owner));
	attr(parent, "data-report-from", j_signed(start));
	attr(parent, "data-report-to", j_signed(end));
	let stats = box(parent, "card stats");
	let summary = box(stats, "stack");
	stat(summary, "Time tracked", duration(j_integer(report, "total_seconds") * 1000));
	show_period(summary, start, end - 1);
	stat(stats, "Projects", m_int(array_len(j_get(report, "project_totals"))));
	stat(stats, "Clients", m_int(array_len(j_get(report, "client_totals"))));
	if !overview {
		let day = begin;
		let days = j_array();
		let max = 0;
		while day < until {
			let from = midnight(day);
			let to = midnight(day + 1);
			if to > now { to = now; }
			let value = 0;
			if from < to { value = j_integer(time_summary(from, to, "custom", owner, entries), "total_seconds"); }
			if value > max { max = value; }
			j_add(days, 0, j_number(value));
			day = day + 1;
		}
		if calendar { calendar_week(parent, begin, days, owner, entries); }
		else if !weekly { calendar_month(parent, begin, days, max, owner); }
		else {
			let chart = box(parent, "card daily");
			title(chart, "Daily hours");
			let value = first(days);
			day = begin;
			while value {
				let label = date_part(day * 86400000, "%a %-d.%-m.", 0);
				meter(chart, label, j_value(value), max, duration(j_value(value) * 1000), day_history(day, owner));
				day = day + 1;
				value = next(value);
			}
		}
	}
	let board = box(parent, "board");
	time_breakdown(board, report, 0);
	time_breakdown(board, report, 1);
	return board;
}

fn stat_values(array, amount, unit) {
	let row = first(array);
	if !row { return "—"; }
	let out = m_buffer();
	while row {
		if row != first(array) { m_text(out, " · "); }
		let value = field(row, amount);
		if m_eq(amount, "quantity") {
			let n = m_len(value);
			while n && load8(value + n - 1) == 48 { n = n - 1; }
			if n && load8(value + n - 1) == 46 { n = n - 1; }
			value = m_slice(value, n);
		}
		m_text(out, value);
		m_text(out, " ");
		m_text(out, field(row, unit));
		row = next(row);
	}
	return m_data(out);
}

fn product_stats_page(parent) {
	heading(parent, "Product statistics");
	section_tabs(parent, "product_stats");
	search_box(parent, "Search products");
	let all = product_stats();
	let rows = j_array();
	let p = first(all);
	while p {
		let after = next(p);
		if !m_len(web_get("q")) || ffi_call(ffi_symbol(libc, "strcasestr"), field(p, "product_name"), web_get("q"), 0, 0, 0, 0) {
			j_add(rows, 0, p);
		}
		p = after;
	}
	let total = array_len(rows);
	let page = page_number(total, 20);
	let i = 0;
	let card = box(parent, "card");
	p = first(rows);
	while p && i < page * 20 {
		if i >= (page - 1) * 20 {
			let line = link(card, 0, detail_route("products", j_integer(p, "product_id")), "product-stat");
			let main = box(line, "row-main");
			node(main, "strong", 0, field(p, "product_name"));
			node(main, "small", "muted", field(p, "category"));
			stat(line, "Bought", stat_values(j_get(p, "bought_quantities"), "quantity", "unit"));
			stat(line, "Consumed", stat_values(j_get(p, "used_quantities"), "quantity", "unit"));
			stat(line, "Cost", stat_values(j_get(p, "total_costs"), "total", "currency"));
		}
		p = next(p);
		i = i + 1;
	}
	if !total { empty_state(card, "No products to show."); }
	pager(parent, total, page, 20);
	return card;
}

fn expenses_page(parent) {
	heading(parent, "Spending");
	tabs(parent, "/spending|Categories|/spending/overview|Overview|/spending/monthly|Monthly|/spending/items|Items");
	let items = m_eq(web_path, "/spending/items");
	let monthly = m_eq(web_path, "/spending/monthly");
	let overview = m_eq(web_path, "/spending/overview");
	let report = spending_report(items, monthly);
	if !report || problem { return 0; }
	periods(parent, 0);
	let period = j_get(report, "period");
	let stats = box(parent, "card stats");
	let summary = box(stats, "stack");
	stat(summary, "Total spending", stat_values(j_get(report, "currency_totals"), "total", "currency"));
	show_period(summary, timestamp(field(period, "from")), timestamp(field(period, "to")));
	stat(stats, "Receipt items", field(report, "item_count"));
	stat(stats, "Missing price", field(report, "missing_total_count"));
	let rows = j_get(report, "categories");
	if !first(rows) { return empty_state(parent, "No receipt items for this period."); }
	if overview {
		let averages = box(parent, "card stats");
		stat(averages, "Daily average", stat_values(j_get(report, "daily_average_totals"), "total", "currency"));
		stat(averages, "Weekly average", stat_values(j_get(report, "weekly_average_totals"), "total", "currency"));
		stat(averages, "Monthly average", stat_values(j_get(report, "monthly_average_totals"), "total", "currency"));
		let current = box(parent, "card");
		stat(current, "This month", stat_values(j_get(report, "current_month_totals"), "total", "currency"));
		note(current, "Averages start at the first priced purchase for each currency. USD amounts use Pupler’s fixed EUR rate.");
		return current;
	}
	if items { search_box(parent, "Product, store or category"); }
	let card = box(parent, "card");
	let total = array_len(rows);
	let i = 0;
	if items {
		let results = j_array();
		let category = first(rows);
		while category {
			let line = first(j_get(category, "items"));
			while line {
				let after = next(line);
				let q = web_get("q");
				let matches = !m_len(q);
				if !matches {
					let find = ffi_symbol(libc, "strcasestr");
					matches = ffi_call(find, field(line, "product_name"), q, 0, 0, 0, 0) || ffi_call(find, field(line, "store_name"), q, 0, 0, 0, 0) || ffi_call(find, field(category, "category"), q, 0, 0, 0, 0);
				}
				if matches {
					j_add(line, "amount_code", j_text(field(category, "currency")));
					j_add(line, "order", j_number(timestamp(field(line, "purchased_at"))));
					j_add(results, 0, line);
				}
				line = after;
			}
			category = next(category);
		}
		// Rows from different categories should be ordered by purchase time.
		rows = sort_groups(results, "order", "product_name");
		total = array_len(rows);
		if !total { empty_state(card, "No matching purchases."); }
	}
	let page = page_number(total, 25);
	let row = first(rows);
	let max = 0;
	if !items {
		while row {
			let cents = scaled(field(row, "total"), 2);
			if cents > max { max = cents; }
			row = next(row);
		}
	}
	row = first(rows);
	while row && i < page * 25 {
		if i >= (page - 1) * 25 {
			if items {
				let line = link(card, 0, detail_route("receipts", j_integer(row, "receipt_id")), "record");
				let main = box(line, "row-main");
				node(main, "strong", "row-title", field(row, "product_name"));
				node(main, "small", "muted", m_cat(field(row, "store_name"), m_cat(" · ", item_quantity(row))));
				moment(line, field(row, "purchased_at"), "date");
				let value = "—";
				if m_len(field(row, "amount")) { value = m_cat(field(row, "amount"), m_cat(" ", field(row, "amount_code"))); }
				node(line, "strong", "number", value);
			} else {
				let text = field(row, "category");
				if monthly { text = m_cat(text + 5, m_cat("/", m_slice(text, 4))); }
				let value = m_cat(field(row, "total"), m_cat(" ", field(row, "currency")));
				meter(card, text, scaled(field(row, "total"), 2), max, value, 0);
			}
		}
		i = i + 1;
		row = next(row);
	}
	pager(parent, total, page, 25);
	return card;
}

fn expirations_page(parent) {
	heading(parent, "Expirations");
	section_tabs(parent, "expirations");
	let stock = scan("inventory_items");
	let n = count(stock);
	if n > 1000000 { return fail(413, "Too many rows."); }
	let dated = m_take(8 + n * 8);
	let other = m_take(8 + n * 8);
	store64(dated, 0);
	store64(other, 0);
	let i = 0;
	while i < n {
		let raw = at(stock, i);
		if !word(raw, 10) {
			let dest = dated;
			if !word(raw, 9) { dest = other; }
			store64(dest + 8 + size_of(dest) * 8, raw);
			store64(dest, size_of(dest) + 1);
		}
		i = i + 1;
	}
	sort_rows(dated, 9, 3, 1);
	n = size_of(dated) + size_of(other);
	let page = page_number(n, 20);
	let card = box(parent, "card");
	i = (page - 1) * 20;
	while i < n && i < page * 20 {
		let raw = item_at(dated, i);
		if !raw { raw = item_at(other, i - size_of(dated)); }
		let row = record("inventory_items", raw);
		let path = detail_route("inventory_items", ident(row));
		let line = box(card, "record");
		let main = link(line, 0, path, "row-main");
		node(main, "strong", "row-title", field(row, "name"));
		node(main, "small", "muted", m_cat(item_quantity(row), m_cat(" · ", row_summary("inventory_items", row))));
		if word(raw, 9) {
			let date = moment(line, word(raw, 9), "date");
			if timestamp(word(raw, 9)) < wall_ms() { ui_class(date, "overdue"); }
		} else { node(line, "small", "muted", "No expiry date"); }
		toggle_action(line, m_cat("/api", path), "consumed_at", now_iso(), "Consume");
		i = i + 1;
	}
	if !n { empty_state(card, "No active inventory items."); }
	pager(parent, n, page, 20);
	return card;
}
