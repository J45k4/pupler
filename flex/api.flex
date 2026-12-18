import "integrations/jobs.flex";

fn method_error() { return fail(405, "Method not allowed."); }

fn account_collection(name, method, id, key_text) {
	if api_key { return denied(); }
	if m_eq(method, "GET") && !key_text { return collection(name); }
	if m_eq(method, "DELETE") && key_text {
		let raw = raw_by_id(name, id);
		let row = record(name, raw);
		if !visible(name, row) { return missing(); }
		remove_row(name, raw);
		if problem { return 0; }
		status = 204;
		return nothing();
	}
	return method_error();
}

fn update_status(method) {
	if !session || !admin() { return denied(); }
	if m_eq(method, "POST") { return fail(409, "In-app updates require a release installation."); }
	if !reading() { return method_error(); }
	let out = j_object();
	j_add(out, "version", j_text("flexscript-dev"));
	j_add(out, "supported", boolean(0));
	j_add(out, "latest", nothing());
	j_add(out, "available", boolean(0));
	j_add(out, "status", nothing());
	j_add(out, "check_error", nothing());
	return out;
}

fn api(method, path, body) {
	let read = m_eq(method, "GET") || m_eq(method, "HEAD");
	if m_eq(path, "/api/auth/setup") && m_eq(method, "POST") { return setup(body); }
	if m_eq(path, "/api/auth/login") && m_eq(method, "POST") { return login(body); }
	if m_eq(path, "/api/auth/logout") && m_eq(method, "POST") { return sign_out(); }
	if m_eq(path, "/api/auth/passkey/options") && m_eq(method, "POST") { return login_options(); }
	if m_eq(path, "/api/auth/passkey/verify") && m_eq(method, "POST") { return passkey_login(body); }
	if starts(path, "/api/auth/invites/") {
		let invite = first(split(path + 18, 47));
		if !invite || next(next(invite)) { return missing(); }
		return invitation(j_value(invite), j_value(next(invite)), method, body);
	}
	if !viewer { return fail(401, "Authentication required."); }
	if m_eq(path, "/api/update") { return update_status(method); }
	if m_eq(path, "/api/offline/snapshot") && read { return offline_snapshot(); }
	if m_eq(path, "/api/offline/sync") { return sync_offline(method, body); }
	if m_eq(path, "/api/auth/session") && read {
		let out = j_object();
		j_add(out, "user", public_user(viewer));
		return out;
	}
	if m_eq(path, "/api/auth/password") && m_eq(method, "POST") { return change_password(body); }
	if m_eq(path, "/api/auth/api-keys") && m_eq(method, "POST") { return issue_key(body); }
	if m_eq(path, "/api/spending") && read {
		if !check_params("from to days range") { return 0; }
		return spending_report(1, 0);
	}
	if m_eq(path, "/api/product-stats") && read {
		if !check_params("") { return 0; }
		return product_stats();
	}
	if m_eq(path, "/api/time-report") && read { return time_report(); }
	if m_eq(path, "/api/time-quick-actions") && read { return collection("time_quick_actions"); }
	if m_eq(path, "/api/time-entries/start") && m_eq(method, "POST") {
		if admin() { set_default(body, "user_id", nothing()); }
		return start_timer(body);
	}
	if m_eq(path, "/api/time-quick-actions") && !read { return quick_action(method, body); }
	if m_eq(path, "/api/external-integrations/clockify") {
		if !m_eq(method, "POST") { return method_error(); }
		return configure_integration(0, body);
	}
	if !starts(path, "/api/") { return missing(); }
	let section = first(split(path + 5, 47));
	if !section { return missing(); }
	let id_part = next(section);
	let action = next(id_part);
	let target = next(action);
	if next(target) { return missing(); }
	if m_eq(j_value(section), "auth") && id_part && !target {
		let account = j_value(id_part);
		let id = 0;
		if action { id = m_number(j_value(action)); }
		if m_eq(account, "api-keys") { return account_collection("user_api_keys", method, id, j_value(action)); }
		if m_eq(account, "connections") { return connections(method, j_value(action), body); }
		if m_eq(account, "passkeys") { return manage_passkeys(user_id(), j_value(action), method, body); }
		return missing();
	}
	let name = j_string(routes, j_value(section));
	if !m_len(name) { return fail(404, "Route not found"); }
	if !id_part {
		if read && m_len(web_get("view")) { return collection_view(name, web_get("view")); }
		if read { return collection(name); }
		if m_eq(method, "POST") {
			if m_eq(name, "import_schedules") { return configure_schedule(0, body); }
			if m_eq(name, "external_integrations") { return method_error(); }
			if m_eq(name, "time_entries") && admin() { set_default(body, "user_id", nothing()); }
			return change(name, 0, body);
		}
		return method_error();
	}
	let id = m_number(j_value(id_part));
	if id < 1 { return field_error("id"); }
	if action {
		let label = j_value(action);
		if m_eq(name, "external_integrations") && m_eq(label, "clockify-options") && !target && read { return clockify_options(id); }
		if m_eq(name, "users") {
			if !admin() || api_key { return denied(); }
			if m_eq(label, "invite") && !target && m_eq(method, "POST") { return create_invite(id); }
			if m_eq(label, "passkeys") && !m_eq(method, "POST") { return manage_passkeys(id, j_value(target), method, body); }
		}
		if m_eq(label, "picture") || m_eq(label, "pictures") { return pictures(name, id, label, target, method); }
		if is_list(name) && m_eq(label, "members") {
			let member = 0;
			if target { member = m_number(j_value(target)); if member < 1 { return field_error("user_id"); } }
			return membership(name, id, member, method, body);
		}
		if !target && m_eq(method, "POST") {
			if m_eq(name, "import_schedules") && m_eq(label, "run") {
				if !admin() || !session { return denied(); }
				return queue_schedule(id, 0);
			}
			if m_eq(name, "time_entries") && m_eq(label, "stop") { return stop_timer(id, body); }
			if m_eq(name, "projects") && m_eq(label, "merge") { return merge_projects(id, body); }
		}
		return missing();
	}
	if read {
		if is_list(name) { return list_detail(name, id); }
		let row = get(name, id);
		if !visible(name, row) { return missing(); }
		if m_eq(name, "recipes") { return recipe_detail(row); }
		if m_eq(name, "tracks") {
			let points = j_add(row, "points", j_array());
			let rows = select_rows("location_points", 0);
			let i = 0;
			while i < size_of(rows) {
				let raw = item_at(rows, i);
				if word(raw, 6) == id { j_add(points, 0, with_references("location_points", record("location_points", raw))); }
				i = i + 1;
			}
		}
		return with_references(name, row);
	}
	if m_eq(method, "DELETE") { return delete_resource(name, id); }
	if m_eq(method, "PATCH") || m_eq(method, "PUT") {
		if m_eq(name, "external_integrations") { return configure_integration(id, body); }
		if m_eq(name, "import_schedules") { return configure_schedule(id, body); }
		return write_resource(name, id, body, m_eq(method, "PUT"));
	}
	return method_error();
}
