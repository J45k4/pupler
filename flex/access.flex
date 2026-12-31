import "auth.flex";
import "scopes.flex";
import "monolith/permissions.flex";

// The first 18 bits have the same meaning as OAuth. The remaining grants
// are internal. Persist names so a change of bit positions is harmless.
global access_index = 0;
global actor_access = 0;
global linked_access = 0;
global access_all = 0;
global access_presets = 0;

fn access_scopes() {
	return m_cat(oauth_scopes(), " recipes:read recipes:write locations:read locations:write locations:all spending:read");
}

fn access_features() { return "todos shopping_lists products inventory recipes receipts spending time projects clients locations"; }
fn access_bit(scope) { return j_integer(access_index, scope); }
fn can(scope) { return web_require_scope(actor_access, access_bit(scope)); }

fn resource_allowed(name, edit) {
	if m_eq(name, "time_quick_actions") {
		if edit { return can("time:write"); }
		return can("time:read");
	}
	let rule = "read";
	if edit { rule = "write"; }
	if m_eq(resource_info(name, "guard"), "admin-browser") { return admin_session(); }
	return can(resource_info(name, rule));
}

// Account grants control whether a relationship can be selected, filtered
// or changed. A connected app also needs a read grant to expand the link.
fn may_reference(col) {
	let target = reference(col);
	return !target || m_eq(target, "users") || resource_allowed(target, 0);
}

fn expand_link(target) {
	return m_eq(target, "users") || web_require_scope(linked_access, access_bit(resource_info(target, "read")));
}

fn access_level(bits, feature) {
	if !(bits & access_bit(m_cat(feature, ":read"))) { return "none"; }
	if m_eq(feature, "locations") && !(bits & access_bit("locations:all")) { return "own"; }
	if bits & access_bit(m_cat(feature, ":write")) { return "edit"; }
	return "view";
}

fn access_fields(bits) {
	let out = j_object();
	let feature = first(split(access_features(), 32));
	while feature {
		let name = j_value(feature);
		j_add(out, name, j_text(access_level(bits, name)));
		feature = next(feature);
	}
	return out;
}

fn profile_name(bits) {
	let p = first(access_presets);
	while p {
		if j_value(p) == bits { return key(p); }
		p = next(p);
	}
	return "custom";
}

fn custom_access(fields) {
	if !only_fields(fields, access_features()) { return 0; }
	let bits = 0;
	let item = first(fields);
	while item {
		let feature = key(item);
		let level = j_value(item);
		let location = m_eq(feature, "locations");
		if j_kind(item) != 2 || !contains_word("none view edit own", level) { return field_error(feature); }
		if m_eq(level, "own") && !location { return field_error(feature); }
		if m_eq(level, "edit") && m_eq(feature, "spending") { return field_error(feature); }
		if !m_eq(level, "none") {
			bits = bits | access_bit(m_cat(feature, ":read"));
			if !m_eq(level, "view") { bits = bits | access_bit(m_cat(feature, ":write")); }
			if location && !m_eq(level, "own") { bits = bits | access_bit("locations:all"); }
		}
		item = next(item);
	}
	// A completed entry always needs a project. Spending includes receipt
	// lines, so these grants cannot work on their own.
	if (bits & access_bit("time:write")) && !(bits & access_bit("projects:read")) {
		return fail(400, "Editing time requires at least View access to projects.");
	}
	if (bits & access_bit("spending:read")) && !(bits & access_bit("receipts:read")) {
		return fail(400, "Spending requires at least View access to receipts.");
	}
	return bits;
}

fn account_bits(user) {
	let bits = 0;
	if ident(user) && !truth(user, "is_admin") {
		let raw = by_value("account_access", "user_id", ident(user), 0);
		if raw { bits = mcp_scope_mask(access_index, account_access_grants(raw)); }
	}
	return policy_account(ident(user), truth(user, "is_admin"), bits, access_all);
}

// Rebind after authenticating the actual credential, including MCP. Never
// cache permissions in a session, a key, or a token.
fn load_access() {
	actor_access = account_bits(viewer);
	linked_access = actor_access;
	return actor_access;
}

fn account_scopes(user, scopes) {
	let bits = policy_delegated(scope_mask(scopes), account_bits(user), truth(user, "is_admin"));
	return scope_names(scopes, bits);
}

fn store_access(id, grants, existing) {
	if problem { return 0; }
	let raw = 0;
	if existing { raw = by_value("account_access", "user_id", id, 0); }
	let values = account_access_values(query, id, grants);
	if raw {
		if !flexdb_update(table("account_access"), account_access_id(raw), values) { return db_error(); }
	} else if !flexdb_insert(table("account_access"), values) { return db_error(); }
	put(scans, "account_access", nothing());
	return 1;
}

// A permissions object replaces the full non-admin profile. Omitted
// features are off. Demoting an admin without explicit grants uses Guest.
fn save_access(row, before, body) {
	let profile = j_get(body, "access_profile");
	let fields = j_get(body, "permissions");
	if profile && fields { return fail(400, "Choose a profile or supply custom permissions."); }
	let bits = j_integer(access_presets, "guest");
	if fields { bits = custom_access(fields); }
	else if profile {
		if j_kind(profile) != 2 || !j_get(access_presets, j_value(profile)) { return field_error("access_profile"); }
		bits = j_integer(access_presets, j_value(profile));
	} else if before && !word(before, flexdb_column_index(table("users"), "is_admin")) { return 1; }
	return store_access(ident(row), mcp_scope_names(access_index, access_scopes(), bits), before);
}

fn user_access_details(row) {
	let out = public_user(row);
	let bits = account_bits(row);
	let profile = profile_name(bits);
	if truth(row, "is_admin") { profile = "admin"; }
	j_add(out, "access_profile", j_text(profile));
	j_add(out, "permissions", access_fields(bits));
	return out;
}

fn init_access() {
	access_all = mcp_scope_mask(access_index, access_scopes());
	m_assert(access_all > 0 && access_bit("time:write_all") == 0x20000, "Invalid access scope registry");
	access_presets = j_object();
	let guest = mcp_scope_mask(access_index, "todos:read todos:write shopping_lists:read shopping_lists:write");
	let family = guest | mcp_scope_mask(access_index, "products:read products:write recipes:read recipes:write inventory:read inventory:write");
	let member = family | mcp_scope_mask(access_index, "receipts:read receipts:write spending:read time:read time:write projects:read clients:read locations:read locations:write");
	let legacy = member | mcp_scope_mask(access_index, "projects:write clients:write locations:all");
	m_assert(legacy > 0, "Invalid access preset");
	j_add(access_presets, "guest", j_number(guest));
	j_add(access_presets, "family", j_number(family));
	j_add(access_presets, "member", j_number(member));
	j_add(access_presets, "legacy", j_number(legacy));

	// The importer and old stores start with no access rows. Every account
	// created after setup, including the first administrator, gets one.
	if !db_start(1) { return 0; }
	let users = scan("users");
	if count(users) && !count(scan("account_access")) {
		let grants = mcp_scope_names(access_index, access_scopes(), legacy);
		let i = 0;
		while i < count(users) && !problem {
			store_access(word(at(users, i), 0), grants, 0);
			i = i + 1;
		}
		upgrade_list_managers("shoppinglists");
		upgrade_list_managers("todo_lists");
	}
	return db_end();
}
