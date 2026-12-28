import "mcp.flex";

// Independent expectations. A weaker declaration in the server must fail
// both discovery and a real request for each affected audience.
fn expected_groups() { return json(h_read("test/fixtures/mcp-scopes.json")); }
fn expected_scopes(groups) {
	let scopes = j_array();
	let group = j_first(groups);
	while group {
		add(scopes, 0, j_text(j_key(group)));
		group = j_next(group);
	}
	add(scopes, 0, j_text("time:read_all"));
	return add(scopes, 0, j_text("time:write_all"));
}
fn expected_gates(groups) {
	let gates = obj("get_account", j_array());
	let group = j_first(groups);
	while group {
		let name = j_first(group);
		while name {
			check(!j_get(gates, j_value(name)), "Duplicate tool in permission policy");
			add(gates, j_value(name), one(j_text(j_key(group))));
			name = j_next(name);
		}
		group = j_next(group);
	}
	add(j_get(gates, "merge_clients"), 0, j_text("projects:write"));
	add(j_get(gates, "preview_project_merge"), 0, j_text("time:read"));
	add(j_get(gates, "merge_projects"), 0, j_text("time:write"));
	return gates;
}
fn missing_permission(required, allowed, team) {
	let permission = j_first(required);
	while permission {
		let scope = j_value(permission);
		let time = h_starts(scope, "time:");
		let admin = m_cat(scope, "_all");
		if !time || !member_of(allowed, "", j_text(admin)) {
			if team && time { return admin; }
			if !member_of(allowed, "", permission) { return scope; }
		}
		permission = j_next(permission);
	}
	return 0;
}
fn select_except(scopes, exclude) {
	let allowed = j_array();
	let scope = j_first(scopes);
	while scope {
		if !same(scope, exclude) { add(allowed, 0, scope); }
		scope = j_next(scope);
	}
	return allowed;
}
