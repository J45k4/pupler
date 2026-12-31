import "base.flex";

fn profile_label(name) {
	if m_eq(name, "admin") { return "Full admin"; }
	if m_eq(name, "guest") { return "Guest"; }
	if m_eq(name, "family") { return "Family"; }
	if m_eq(name, "member") { return "Member"; }
	if m_eq(name, "legacy") { return "Legacy (existing access)"; }
	return "Custom";
}

fn role_label(rank) {
	if rank == 4 { return "Manager"; }
	if rank == 3 { return "Editor"; }
	if rank == 2 { return "Contributor"; }
	return "Viewer";
}

fn role_selector(parent, name, key, current) {
	let select = attr(node(parent, "select", 0, 0), "name", key);
	if !name { option(select, "", "Don’t share", 1); }
	else { attr(select, "aria-label", "List access"); }
	let rank = 1;
	while rank <= 4 {
		let value = role_name(rank);
		if name { value = scalar_text(role_value(name, rank)); }
		option(select, value, role_label(rank), current == rank);
		rank = rank + 1;
	}
	return select;
}

fn role_help(parent) {
	return note(parent, "Viewers can read. Contributors can check and uncheck items. Editors can also add, change and remove items. Managers can rename, delete and share the list.");
}

// Only lists the inviting administrator personally manages are eligible.
fn share_choices(parent, target) {
	let section = 0;
	let options = 0;
	let offered = 0;
	let kind = first(split("shopping todo", 32));
	while kind {
		let name = "todo_lists";
		if m_eq(j_value(kind), "shopping") { name = "shoppinglists"; }
		let rows = scan(member_table(name));
		let i = 0;
		while i < count(rows) {
			let raw = at(rows, i);
			let id = word(raw, 0);
			if list_access(name, id, user_id(), raw, 4) && (!target || !member_raw(name, id, target)) {
				// Leave room for passkeys and the rest of the user page.
				if offered == 200 || ui_count > 1800 {
					note(section, "More lists are available. Share them from the individual list pages.");
					return section;
				}
				offered = offered + 1;
				if !section {
					section = node(parent, "details", "wide access-sharing", 0);
					node(section, "summary", 0, "Share lists (optional)");
					role_help(section);
					note(section, "The account’s shopping and todo permissions also apply. Sharing takes effect when you save.");
					options = box(section, "fields");
				}
				let label = m_cat(resource_info(name, "title"), m_cat(" · ", word(raw_by_id(name, id), 1)));
				let key = m_cat("share_", m_cat(j_value(kind), m_cat("_", m_int(id))));
				role_selector(field_box(options, label), 0, key, 0);
			}
			i = i + 1;
		}
		kind = next(kind);
	}
	return section;
}

fn permission_label(name) {
	if m_eq(name, "time") { return "Personal time"; }
	if m_eq(name, "todos") { return "Todos"; }
	if m_eq(name, "shopping_lists") { return "Shopping lists"; }
	if m_eq(name, "locations") { return "Locations and tracks"; }
	if m_eq(name, "spending") { return "Spending reports"; }
	return field_label(name);
}

fn access_settings(f, row) {
	let section = box(f, "wide stack account-access");
	if row && ident(row) == user_id() {
		title(section, "Full admin");
		return note(section, "You can’t change your own administrator access.");
	}
	let bits = j_integer(access_presets, "guest");
	if row && !truth(row, "is_admin") { bits = account_bits(row); }
	let profile = profile_name(bits);
	let full = truth(row, "is_admin");
	if full { profile = "admin"; }
	let picker = attr(node(field_box(section, "Access"), "select", 0, 0), "name", "access_mode");
	let preset = first(access_presets);
	while preset {
		let mode = key(preset);
		if !m_eq(mode, "legacy") || m_eq(profile, mode) {
			let choice = option(picker, mode, profile_label(mode), m_eq(profile, mode));
			attr(choice, "data-rules", j_encode(access_fields(j_value(preset))));
		}
		preset = next(preset);
	}
	option(picker, "custom", "Custom", m_eq(profile, "custom"));
	option(picker, "admin", "Full admin", full);
	let admin_note = attr(note(section, "Full admins can manage users, integrations, updates and everyone’s time. Private lists still require membership."), "data-admin-note", "");
	let rules = attr(box(section, "stack"), "data-access-rules", "");
	if full { attr(rules, "hidden", ""); } else { attr(admin_note, "hidden", ""); }
	note(rules, "Choose a preset or adjust individual permissions. Lists also require membership. Personal time covers only this user’s entries.");
	let grid = box(rules, "fields access-grid");
	let feature = first(split(access_features(), 32));
	while feature {
		let name = j_value(feature);
		let value = access_level(bits, name);
		let select = attr(node(field_box(grid, permission_label(name)), "select", 0, 0), "name", m_cat("permission_", name));
		option(select, "none", "None", m_eq(value, "none"));
		if m_eq(name, "locations") {
			option(select, "own", "Edit own only", m_eq(value, "own"));
			option(select, "view", "View all", m_eq(value, "view"));
			option(select, "edit", "View all, edit own", m_eq(value, "edit"));
		} else {
			option(select, "view", "View", m_eq(value, "view"));
			if !m_eq(name, "spending") { option(select, "edit", "Edit", m_eq(value, "edit")); }
		}
		feature = next(feature);
	}
	note(rules, "Editing time requires project access. Spending reports require receipt access.");
	if !row { share_choices(section, 0); }
	return section;
}

fn form_access(body) {
	let mode = web_get("access_mode");
	if !m_len(mode) { return 1; }
	j_add(body, "is_admin", boolean(m_eq(mode, "admin")));
	if m_eq(mode, "admin") { return 1; }
	if !m_eq(mode, "custom") {
		j_add(body, "access_profile", j_text(mode));
		return 1;
	}
	let fields = j_add(body, "permissions", j_object());
	let part = first(split(access_features(), 32));
	while part {
		let value = web_get(m_cat("permission_", j_value(part)));
		j_add(fields, j_value(part), j_text(value));
		part = next(part);
	}
	return 1;
}
