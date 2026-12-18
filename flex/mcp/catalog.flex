import "../oauth.flex";

global mcp_catalog = 0;
global mcp_definitions = 0;
global mcp_grant = 0;

fn mcp_scope(tool) {
	let scheme = first(j_get(j_get(tool, "_meta"), "securitySchemes"));
	return scalar_text(first(j_get(scheme, "scopes")));
}

fn init_mcp() {
	let file = pupler_resource("flex/mcp/tools.json", "application/json");
	m_assert(file, "Cannot read MCP tool catalog");
	mcp_catalog = j_parse(mono_resource_data(file));
	mono_resource_release(file);
	m_assert(j_kind(mcp_catalog) == 3 && first(mcp_catalog), "Invalid MCP catalog");
	mcp_definitions = j_object();
	let tool = first(mcp_catalog);
	while tool {
		let name = j_string(tool, "name");
		m_assert(m_len(name) && !j_get(mcp_definitions, name), "Duplicate or missing tool name");
		m_assert(contains_word(oauth_scopes(), mcp_scope(tool)) || m_eq(name, "get_account"), "Missing MCP scope");
		j_add(mcp_definitions, name, j_new(7, tool));
		tool = next(tool);
	}
	return 1;
}

fn array_includes(list, value) {
	let entry = first(list);
	while entry {
		if j_kind(entry) == 2 && m_eq(j_value(entry), value) { return 1; }
		entry = next(entry);
	}
	return 0;
}

// This is the subset of JSON Schema used by Pupler's 43 tool definitions.
// Rebuild arguments in schema order and apply defaults before idempotency
// hashing. Cross-field constraints are checked by the operation itself.
fn mcp_argument(name, spec, value) {
	let kind = j_kind(value);
	let alternatives = j_get(spec, "anyOf");
	if alternatives {
		if kind == 0 && m_eq(j_string(next(first(alternatives)), "type"), "null") { return nothing(); }
		spec = first(alternatives);
	}
	let type = j_string(spec, "type");
	if m_eq(type, "object") {
		if kind != 4 || (m_eq(name, "changes") && !first(value)) { return field_error(name); }
		let properties = j_get(spec, "properties");
		let item = first(value);
		while item {
			if !j_get(properties, key(item)) { return field_error(key(item)); }
			item = next(item);
		}
		let out = j_object();
		let col = first(properties);
		while col && !problem {
			let child = j_get(value, key(col));
			if !child { child = j_get(col, "default"); }
			if child { j_add(out, key(col), mcp_argument(key(col), col, child)); }
			else if array_includes(j_get(spec, "required"), key(col)) { return field_error(key(col)); }
			col = next(col);
		}
		return out;
	}
	if m_eq(type, "array") {
		if kind != 3 { return field_error(name); }
		let out = j_array();
		let item = first(value);
		let n = 0;
		while item && !problem {
			n = n + 1;
			if n > j_integer(spec, "maxItems") { return field_error(name); }
			j_add(out, 0, mcp_argument(name, j_get(spec, "items"), item));
			item = next(item);
		}
		if n < j_integer(spec, "minItems") { return field_error(name); }
		return out;
	}
	if m_eq(type, "string") {
		if kind != 2 { return field_error(name); }
		let text = j_value(value);
		if contains_word("store_name name category barcode unit default_unit username", name) { text = trim(text); }
		let length = utf8_length(text);
		if length < j_integer(spec, "minLength") || (j_get(spec, "maxLength") && length > j_integer(spec, "maxLength")) { return field_error(name); }
		if j_get(spec, "enum") && !array_includes(j_get(spec, "enum"), text) { return field_error(name); }
		if m_eq(j_string(spec, "format"), "date-time") && timestamp(text) < 0 { return field_error(name); }
		if m_eq(name, "currency") {
			if m_len(text) != 3 { return field_error(name); }
			let i = 0;
			while i < 3 { if load8(text + i) < 65 || load8(text + i) > 90 { return field_error(name); } i = i + 1; }
		}
		return j_text(text);
	}
	if m_eq(type, "boolean") && kind == 5 { return boolean(j_value(value)); }
	if m_eq(type, "integer") && kind == 1 && j_value(value) > 0 && j_value(value) <= j_integer(spec, "maximum") { return j_number(j_value(value)); }
	if m_eq(type, "number") && (kind == 1 || kind == 6) {
		let n = scaled(scalar_text(value), 6);
		if n > j_integer(spec, "maximum") * 1000000 || n < j_integer(spec, "minimum") * 1000000 || (j_get(spec, "exclusiveMinimum") && n <= 0) { return field_error(name); }
		return j_new(6, fixed_text(n, 1000000, 6));
	}
	return field_error(name);
}
