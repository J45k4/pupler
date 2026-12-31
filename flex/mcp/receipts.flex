import "images.flex";

fn currency_digits(code) {
	if contains_word("BIF CLP DJF GNF ISK JPY KMF KRW PYG RWF UGX VND VUV XAF XOF XPF", code) { return 0; }
	if contains_word("BHD IQD JOD KWD LYD OMR TND", code) { return 3; }
	if contains_word("CLF UYW", code) { return 4; }
	return 2;
}

fn amount_in_units(units, digits) {
	if !digits { return j_number(units); }
	let factor = 1;
	let i = 0;
	while i < digits { factor = factor * 10; i = i + 1; }
	return j_new(6, fixed_text(units, factor, digits));
}

fn receipt_result(id) {
	let receipt = get("receipts", id);
	if !receipt { return missing(); }
	let out = with_references("receipts", receipt);
	j_add(out, "url", j_text(m_cat(local_origin(), detail_route("receipts", id))));
	let lines = j_add(out, "receipt_items", j_array());
	let rows = scan("receipt_items");
	let digits = currency_digits(field(receipt, "currency"));
	let divisor = 1000000;
	let i = 0;
	while i < digits { divisor = divisor / 10; i = i + 1; }
	let total = 0;
	let complete = 1;
	i = 0;
	while i < count(rows) && !problem {
		let raw = at(rows, i);
		if word(raw, 1) == id {
			let line = exposed("receipt_items", record("receipt_items", raw));
			if mcp_can("products:read") {
				let product = get("products", word(raw, 2));
				j_add(line, "product", project_fields(product, "id name category barcode"));
			}
			j_add(lines, 0, line);
			if !word(raw, 5) && !word(raw, 6) { complete = 0; }
			else {
				// Round each printed line in its original currency.
				total = total + line_units(raw, digits, divisor);
				if total < -9007199254740991 || total > 9007199254740991 { return fail(400, "Receipt amount out of range."); }
			}
		}
		i = i + 1;
	}
	let totals = j_add(out, "totals", j_object());
	let warnings = j_add(totals, "warnings", j_array());
	let printed = field(receipt, "total_amount");
	let difference = nothing();
	if !complete {
		j_add(totals, "calculated_total", nothing());
		j_add(warnings, 0, j_text("Some lines have no price. The total cannot be checked."));
	} else {
		j_add(totals, "calculated_total", amount_in_units(total, digits));
		if m_len(printed) {
			let delta = scaled(printed, digits) - total;
			difference = amount_in_units(delta, digits);
			if delta { j_add(warnings, 0, j_text("The printed total differs from the sum of the lines. Check discounts, taxes or unreadable amounts.")); }
		}
	}
	j_add(totals, "difference", difference);
	if m_len(printed) { j_add(totals, "reported_total", j_new(6, printed)); }
	else { j_add(totals, "reported_total", nothing()); }
	return out;
}

fn mcp_create_product(input) {
	if !mcp_require("products:write") { return 0; }
	let barcode = field(input, "barcode");
	if m_len(barcode) && by_value("products", "barcode", barcode, 1) {
		return fail(409, "A product with this barcode already exists. Search products and use its product_id.");
	}
	return change("products", 0, input);
}

fn add_mcp_line(id, line) {
	let product = j_integer(line, "product_id");
	let create = j_get(line, "new_product");
	if !!product == !!create { return fail(400, "Provide either product_id or new_product."); }
	if create {
		let row = mcp_create_product(create);
		if !row { return 0; }
		product = ident(row);
	}
	let data = project_fields(line, "quantity unit unit_price line_total");
	j_add(data, "receipt_id", j_number(id));
	j_add(data, "product_id", j_number(product));
	return change("receipt_items", 0, data);
}

fn import_receipt(tool, args) {
	let key = field(args, "idempotency_key");
	let grant = field(mcp_grant, "id");
	let payload = bounded_json(args);
	if !payload { return 0; }
	let hash = digest(m_cat(tool, payload));
	let rows = scan("mcp_imports");
	let i = 0;
	while i < count(rows) {
		let raw = at(rows, i);
		if m_eq(word(raw, 0), grant) && m_eq(word(raw, 1), key) {
			if !m_eq(word(raw, 2), hash) { return fail(409, "Idempotency key already used with different input."); }
			let saved = j_parse(word(raw, 3));
			let line = first(j_get(saved, "receipt_items"));
			while line {
				redact_links(line);
				line = next(line);
			}
			return saved;
		}
		i = i + 1;
	}
	let id = j_integer(args, "receipt_id");
	if m_eq(tool, "create_receipt") {
		let receipt = change("receipts", 0, project_fields(args, resource_info("receipts", "writable")));
		if !receipt { return 0; }
		id = ident(receipt);
		if j_get(args, "image_id") && !attach_image(id, field(args, "image_id")) { return 0; }
	} else {
		let raw = raw_by_id("receipts", id);
		if !raw { return missing(); }
		if !save("receipts", raw, record("receipts", raw)) { return 0; }
	}
	let line = first(j_get(args, "lines"));
	while line && !problem {
		if !add_mcp_line(id, line) { return 0; }
		line = next(line);
	}
	let result = receipt_result(id);
	if !result || problem { return 0; }
	let record = j_object();
	j_add(record, "grant_id", j_text(grant));
	j_add(record, "key", j_text(key));
	j_add(record, "payload_hash", j_text(hash));
	j_add(record, "result_json", j_text(bounded_json(result)));
	if !save("mcp_imports", 0, record) { return 0; }
	return result;
}

fn mcp_receipts(tool, args) {
	let id = j_integer(args, "receipt_id");
	let line = j_integer(args, "line_id");
	if m_eq(tool, "list_receipts") { return mcp_page("receipts", "receipts", args); }
	if m_eq(tool, "get_receipt") { return receipt_result(id); }
	if m_eq(tool, "search_products") { return mcp_page("products", "products", args); }
	if m_eq(tool, "create_product") { return mcp_create_product(args); }
	if m_eq(tool, "list_receipt_groups") { return mcp_page("groups", "groups", args); }
	if m_eq(tool, "create_receipt") || m_eq(tool, "add_receipt_lines") { return import_receipt(tool, args); }
	if m_eq(tool, "update_receipt") {
		if !change("receipts", id, j_get(args, "changes")) { return 0; }
		return receipt_result(id);
	}
	if m_eq(tool, "update_receipt_line") { return change("receipt_items", line, j_get(args, "changes")); }
	if m_eq(tool, "delete_receipt_line") { return mcp_success(delete_resource("receipt_items", line)); }
	if m_eq(tool, "delete_receipt") { return mcp_success(delete_resource("receipts", id)); }
	if m_eq(tool, "prepare_receipt_image_upload") { return prepare_image(args); }
	if m_eq(tool, "get_uploaded_receipt_image") { return mcp_image(pending_image(field(args, "image_id"), 0)); }
	if m_eq(tool, "get_receipt_image") {
		let row = get("receipts", id);
		return mcp_image(get("files", j_integer(row, "picture_file_id")));
	}
	if m_eq(tool, "replace_receipt_image") { return attach_image(id, field(args, "image_id")); }
	if m_eq(tool, "remove_receipt_image") { return mcp_success(pictures("receipts", id, "picture", 0, "DELETE")); }
	return missing();
}
