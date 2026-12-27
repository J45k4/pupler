import "../oauth.flex";
import "mcp";

global mcp_definitions = 0;
global mcp_grant = 0;
global mcp_required = 0;
global mcp_now = 0;

fn mcp_can(scope) {
	return policy_can(j_integer(mcp_grant, "permissions"), scope_bit(scope), admin());
}

fn mcp_missing_scope(entry, input) {
	let team = policy_team_target(user_id(), j_get(input, "user_id"), j_integer(input, "user_id"), truth(input, "all_users"));
	let grant = j_integer(mcp_grant, "permissions");
	// A team target must use the team alternative. Personal operations
	// accept either complete scheme. Registration checks both against policy.
	let available = policy_audience(grant, admin(), team);
	if team && mcp_scheme_count(entry) == 2 {
		if mcp_authorized_for(entry, available, 1) { return 0; }
	} else if mcp_granted_scheme(entry, available) >= 0 { return 0; }
	let item = first(mcp_tool_scopes(mcp_tool(entry)));
	while item {
		let missing = policy_missing(grant, scope_bit(j_value(item)), admin(), team);
		if missing { return scope_names(oauth_scopes(), missing); }
		item = next(item);
	}
	// An internally inconsistent registration must never admit a call.
	return oauth_scopes();
}

// Some permissions only become necessary after resolving the request's data.
fn mcp_require(scope) {
	if mcp_can(scope) { return 1; }
	mcp_required = scope;
	return fail(403, m_cat("Missing permission: ", m_cat(scope, ". Enable this permission for the connected app or reconnect.")));
}

fn init_mcp() {
	init_scopes();
	let file = pupler_resource("flex/mcp/tools.json", "application/json");
	m_assert(file, "Cannot read MCP tool catalog");
	let catalog = j_parse(mono_resource_data(file));
	mono_resource_release(file);
	m_assert(j_kind(catalog) == 3 && first(catalog), "Invalid MCP catalog");
	mcp_definitions = mcp_registry(scope_index);
	let tool = first(catalog);
	while tool {
		let name = j_string(tool, "name");
		let open = m_eq(name, "get_account");
		m_assert(mcp_register(mcp_definitions, tool, open, 0), m_cat("Invalid MCP registration for ", name));
		let entry = mcp_registration(mcp_definitions, name);
		let valid = policy_registration(mcp_required_bits(entry), mcp_scheme_count(entry), mcp_scheme_bits(entry, 1), open);
		m_assert(valid, m_cat("Invalid MCP scope alternatives for ", name));
		tool = next(tool);
	}
	return 1;
}

// The SDK handles structure, types, defaults, bounds and calendar formats.
// This hook handles our domain rules. It can run for each anyOf alternative.
fn pupler_tool_field(context, name, spec, value, depth, unused) {
	if j_kind(value) == 4 && m_eq(name, "changes") && !first(value) { return 0; }
	if j_kind(value) != 2 || !m_eq(j_string(spec, "type"), "string") { return value; }
	let text = j_value(value);
	if contains_word("store_name name category barcode unit default_unit username title color description timezone", name) { text = trim(text); }
	if m_eq(name, "color") {
		if m_len(text) != 7 || load8(text) != 35 { return 0; }
		let i = 1;
		while i < 7 { if enc_hex_value(load8(text + i)) < 0 { return 0; } i = i + 1; }
	} else if m_eq(name, "currency") {
		if m_len(text) != 3 { return 0; }
		let i = 0;
		while i < 3 { if load8(text + i) < 65 || load8(text + i) > 90 { return 0; } i = i + 1; }
	} else if j_get(spec, "pattern") && !contains_word("date date-time", j_string(spec, "format")) {
		return 0;
	}
	return j_text(text);
}
