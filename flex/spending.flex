import "reporting.flex";
import "costs.flex";

fn currency_code(currency) {
	let code = trim(currency);
	let i = 0;
	while load8(code + i) {
		let c = load8(code + i);
		if c >= 97 && c <= 122 { store8(code + i, c - 32); }
		i = i + 1;
	}
	return code;
}

fn display_currency(code) { if m_eq(code, "USD") { return "EUR"; } return code; }
fn money(cents) { return j_new(6, cents_text(cents)); }
fn quantity(n) { return j_new(6, fixed_text(n, 1000, 3)); }

// Keep the full product until rounding to the requested currency unit.
fn line_units(raw, digits, divisor) {
	if word(raw, 6) { return scaled(word(raw, 6), digits); }
	if !word(raw, 5) { return 0; }
	let qty = scaled(word(raw, 3), 6);
	let price = scaled(word(raw, 5), 6);
	if problem { return 0; }
	let units = money_product(qty, price, divisor);
	if units == j_invalid_decimal() { return fail(400, "Line amount out of range."); }
	return units;
}

// Keep the full product until each report total is ready to display.
fn line_amount(raw, currency) {
	let quantity = 1000000;
	let price = 0;
	if word(raw, 6) { price = scaled(word(raw, 6), 6); }
	else if word(raw, 5) {
		quantity = scaled(word(raw, 3), 6);
		price = scaled(word(raw, 5), 6);
	}
	if problem { return 0; }
	let rate = 100000;
	if m_eq(currency, "USD") { rate = 87727; }
	let amount = cost_product(m_take(16), quantity, price, rate);
	if !amount { return fail(400, "Line amount out of range."); }
	return amount;
}

// The aggregate is private to the report. Replace it with a JSON number
// before exposing a bucket or a product cost.
fn add_cost(row, key, amount) {
	if !amount { return 0; }
	let total = j_value(j_get(row, key));
	if !total {
		total = cost_write(m_take(16), 0, 0);
		j_add(row, key, j_new(7, total));
	}
	if !cost_add(total, load64(amount), load64(amount + 8)) { return fail(400, "Report value out of range."); }
	return 1;
}

fn cost_cents(amount) {
	if !amount { return 0; }
	return cost_round(load64(amount), load64(amount + 8), 1, 10000);
}

fn local_day(ms) {
	return dt_local_day(ms);
}

fn money_total(array, code, cents) {
	let row = j_add(array, 0, j_object());
	j_add(row, "currency", j_text(code));
	j_add(row, "total", money(cents));
	return row;
}

fn add_average(array, code, amount, days, factor) {
	let row = money_total(array, code, cost_round(load64(amount), load64(amount + 8), factor, days * 1000000));
	j_add(row, "day_count", j_number(days));
	return row;
}

fn spending_totals(report, currencies, end_day) {
	let totals = j_add(report, "currency_totals", j_array());
	let daily = j_add(report, "daily_average_totals", j_array());
	let weekly = j_add(report, "weekly_average_totals", j_array());
	let monthly = j_add(report, "monthly_average_totals", j_array());
	let current = j_add(report, "current_month_totals", j_array());
	let row = first(sort_groups(currencies, 0, "currency"));
	while row && !problem {
		let code = field(row, "currency");
		money_total(totals, code, j_integer(row, "cents"));
		if j_get(row, "current") { money_total(current, code, cost_cents(j_value(j_get(row, "current")))); }
		if j_get(row, "first") {
			let days = end_day - j_integer(row, "first") + 1;
			if days < 1 { days = 1; }
			let amount = j_value(j_get(row, "amount"));
			add_average(daily, code, amount, days, 100);
			add_average(weekly, code, amount, days, 700);
			add_average(monthly, code, amount, days, 3044);
		}
		row = next(row);
	}
	return report;
}

fn spending_item(bucket, raw, receipt, product, amount, known) {
	let item = exposed("receipt_items", record("receipt_items", raw));
	j_add(item, "store_name", j_text(word(receipt, 2)));
	j_add(item, "purchased_at", j_text(word(receipt, 3)));
	j_add(item, "product_name", maybe_text(word(product, 2)));
	if known { j_add(item, "amount", money(cost_cents(amount))); }
	else { j_add(item, "amount", nothing()); }
	j_add(j_get(bucket, "items"), 0, item);
	return item;
}

// A single pass indexes receipt lines in ID order. Walking their parents by
// purchase date keeps the detailed report ordered even after backdated edits.
fn receipt_lines() {
	let rows = scan("receipt_items");
	let index = buckets(0, count(rows));
	let i = 0;
	while i < count(rows) {
		let raw = at(rows, i);
		j_add(group_by(index, m_int(word(raw, 1))), 0, j_new(7, raw));
		i = i + 1;
	}
	return index;
}

fn spending_report(details, by_month) {
	let to = report_end();
	let from = report_start(to, 30);
	if problem { return 0; }
	let range = "days";
	if from == dt_invalid() { range = "all"; }
	let out = j_object();
	let period = j_add(out, "period", report_period(from, to, range));
	if from == dt_invalid() { j_add(period, "days", nothing()); }
	else { j_add(period, "days", j_number((to - from + 86399999) / 86400000)); }
	j_add(out, "item_count", j_number(0));
	j_add(out, "missing_total_count", j_number(0));
	let categories = j_add(out, "categories", j_array());
	let currencies = j_array();
	let by_code = buckets(currencies, 16);
	let groups = buckets(categories, 256);
	let month = date_part(to, "%Y-%m", 1);
	let receipts = select_rows("receipts", 0);
	let lines = receipt_lines();
	let i = 0;
	while i < size_of(receipts) && !problem {
		let receipt = item_at(receipts, i);
		let purchased = instant(word(receipt, 3));
		if valid_instant(purchased) && purchased >= from && purchased <= to {
			let src = currency_code(word(receipt, 4));
			let code = display_currency(src);
			let stamp = date_part(purchased, "%Y-%m", 1);
			let day = local_day(purchased);
			let line = first(group_by(lines, m_int(word(receipt, 0))));
			while line && !problem {
				let raw = j_value(line);
				let product = 0;
				if can("products:read") { product = raw_by_id("products", word(raw, 2)); }
				let category = trim(word(product, 3));
				if !m_len(category) { category = "Uncategorized"; }
				if by_month { category = stamp; }
				let bucket = group_by(groups, m_cat(code, m_cat("/", category)));
				let currency = group_by(by_code, code);
				if !first(currency) { j_add(currency, "currency", j_text(code)); }
				if !first(bucket) {
					j_add(bucket, "category", j_text(category));
					j_add(bucket, "currency", j_text(code));
					j_add(bucket, "missing_total_count", j_number(0));
					if details { j_add(bucket, "items", j_array()); }
				}
				let known = word(raw, 5) || word(raw, 6);
				let amount = line_amount(raw, src);
				add_total(out, "item_count", 1);
				add_total(bucket, "item_count", 1);
				if details { spending_item(bucket, raw, receipt, product, amount, known); }
				if known {
					add_cost(bucket, "total", amount);
					add_cost(currency, "amount", amount);
					if !j_get(currency, "first") || day < j_integer(currency, "first") { put(currency, "first", j_number(day)); }
					if m_eq(stamp, month) { add_cost(currency, "current", amount); }
				} else {
					add_total(out, "missing_total_count", 1);
					add_total(bucket, "missing_total_count", 1);
				}
				line = next(line);
			}
		}
		i = i + 1;
	}
	let bucket = first(categories);
	while bucket && !problem {
		let cents = cost_cents(j_value(j_get(bucket, "total")));
		put(bucket, "total", j_number(cents));
		add_total(group_by(by_code, field(bucket, "currency")), "cents", cents);
		bucket = next(bucket);
	}
	if by_month { sort_groups(categories, 0, "category"); }
	else { sort_groups(categories, "total", "category"); }
	bucket = first(categories);
	while bucket && !problem {
		put(bucket, "total", money(j_integer(bucket, "total")));
		bucket = next(bucket);
	}
	return spending_totals(out, currencies, local_day(to));
}

fn add_quantity(row, name, unit, value) {
	let array = j_get(row, name);
	let entry = first(array);
	while entry && !m_eq(field(entry, "unit"), unit) { entry = next(entry); }
	if !entry {
		entry = j_add(array, 0, j_object());
		j_add(entry, "unit", j_text(unit));
	}
	add_total(entry, "quantity", scaled(value, 6));
	return entry;
}

fn quantity_totals(array) {
	let entry = first(sort_groups(array, 0, "unit"));
	let total = j_object();
	while entry {
		let n = round_div(j_integer(entry, "quantity"), 1000);
		add_total(total, "sum", n);
		put(entry, "quantity", quantity(n));
		entry = next(entry);
	}
	return quantity(j_integer(total, "sum"));
}

fn product_stats() {
	let products = select_rows("products", 0);
	let result = j_array();
	let stats = buckets(result, size_of(products));
	let costs = buckets(0, size_of(products));
	let i = 0;
	while i < size_of(products) {
		let raw = item_at(products, i);
		let row = group_by(stats, m_int(word(raw, 0)));
		j_add(row, "product_id", j_number(word(raw, 0)));
		j_add(row, "product_name", j_text(word(raw, 2)));
		j_add(row, "category", j_text(word(raw, 3)));
		j_add(row, "default_unit", maybe_text(word(raw, 5)));
		j_add(row, "bought_count", j_number(0));
		j_add(row, "bought_quantities", j_array());
		j_add(row, "total_costs", j_array());
		j_add(row, "used_count", j_number(0));
		j_add(row, "used_quantities", j_array());
		i = i + 1;
	}
	let lines = scan("receipt_items");
	i = 0;
	while i < count(lines) && !problem {
		let raw = at(lines, i);
		let product = m_int(word(raw, 2));
		let row = group_by(stats, product);
		add_total(row, "bought_count", 1);
		add_quantity(row, "bought_quantities", word(raw, 4), word(raw, 3));
		if word(raw, 5) || word(raw, 6) {
			let receipt = raw_by_id("receipts", word(raw, 1));
			let src = currency_code(word(receipt, 4));
			let code = display_currency(src);
			let cost = group_by(costs, m_cat(product, m_cat("/", code)));
			if !first(cost) {
				j_add(j_get(row, "total_costs"), 0, cost);
				j_add(cost, "currency", j_text(code));
			}
			add_cost(cost, "total", line_amount(raw, src));
		}
		i = i + 1;
	}
	let inventory = scan("inventory_items");
	i = 0;
	while i < count(inventory) && !problem {
		let raw = at(inventory, i);
		if word(raw, 3) && word(raw, 10) {
			let row = group_by(stats, m_int(word(raw, 3)));
			add_total(row, "used_count", 1);
			add_quantity(row, "used_quantities", word(raw, 7), word(raw, 6));
		}
		i = i + 1;
	}
	let row = first(result);
	while row && !problem {
		let cost = first(sort_groups(j_get(row, "total_costs"), 0, "currency"));
		let sum = j_object();
		while cost {
			let cents = cost_cents(j_value(j_get(cost, "total")));
			put(cost, "total", money(cents));
			add_total(sum, "cents", cents);
			cost = next(cost);
		}
		j_add(row, "total_cost_sort", money(j_integer(sum, "cents")));
		quantity_totals(j_get(row, "bought_quantities"));
		j_add(row, "used_sort_quantity", quantity_totals(j_get(row, "used_quantities")));
		row = next(row);
	}
	return sort_groups(result, 0, "product_name");
}
