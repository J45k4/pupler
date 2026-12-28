import "integrations/jobs.flex";
import "routes.flex";

fn method_error() { return fail(405, "Method not allowed."); }

fn service_version() {
	let version = h_getenv("PUPLER_VERSION");
	if m_len(version) { return version; }
	return "flexscript-dev";
}

fn account_collection(name, method, id, key_text) {
	if !browser_session() { return denied(); }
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
	if !admin_session() { return denied(); }
	if m_eq(method, "POST") { return fail(409, "Use the deployment tools to update this server."); }
	if !reading() { return method_error(); }
	let out = j_object();
	j_add(out, "version", j_text(service_version()));
	j_add(out, "supported", boolean(0));
	j_add(out, "latest", nothing());
	j_add(out, "available", boolean(0));
	j_add(out, "status", nothing());
	j_add(out, "check_error", nothing());
	return out;
}

// A form supplies an already decoded body. JSON is parsed only after the
// router authorizes the method, path and current credential.
fn api_body(provided) {
	if provided { return provided; }
	return request_json();
}

fn api_public(method, path, subject, params, provided, registry) {
	let body = api_body(provided);
	if !body { return 0; }
	if m_eq(path, "/api/auth/setup") { return setup(body); }
	if m_eq(path, "/api/auth/login") { return login(body); }
	if m_eq(path, "/api/auth/logout") { return sign_out(); }
	if m_eq(path, "/api/auth/passkey/options") { return login_options(); }
	if m_eq(path, "/api/auth/passkey/verify") { return passkey_login(body); }
	if starts(path, "/api/auth/invites/") {
		let invite = first(split(path + 18, 47));
		return invitation(j_value(first(params)), j_value(next(invite)), method, body);
	}
	return missing();
}

fn api_account(method, path, subject, params, provided, registry) {
	let body = api_body(provided);
	if !body { return 0; }
	if m_eq(path, "/api/auth/session") {
		let out = j_object();
		j_add(out, "user", public_user(viewer));
		return out;
	}
	if m_eq(path, "/api/auth/password") { return change_password(body); }
	let target = j_value(first(params));
	if starts(path, "/api/auth/api-keys") {
		if m_eq(method, "POST") { return issue_key(body); }
		return account_collection("user_api_keys", method, m_number(target), target);
	}
	if starts(path, "/api/auth/connections") { return connections(method, target, body); }
	if starts(path, "/api/auth/passkeys") {
		if m_eq(path, "/api/auth/passkeys/options") { target = "options"; }
		return manage_passkeys(web_actor(subject), target, method, body);
	}
	return missing();
}

fn api_job_stream(method, path, subject, params, provided, registry) {
	return job_stream(web_fd());
}

fn api_operation(method, path, subject, params, provided, registry) {
	let body = api_body(provided);
	if !body { return 0; }
	if m_eq(path, "/version") {
		let out = j_object();
		j_add(out, "version", j_text(service_version()));
		return out;
	}
	if m_eq(path, "/api/update") { return update_status(method); }
	if m_eq(path, "/api/offline/snapshot") { return offline_snapshot(); }
	if m_eq(path, "/api/offline/sync") { return sync_offline(method, body); }
	if m_eq(path, "/api/spending") {
		if !check_params("from to days range") { return 0; }
		return spending_report(1, 0);
	}
	if m_eq(path, "/api/product-stats") {
		if !check_params("") { return 0; }
		return product_stats();
	}
	if m_eq(path, "/api/time-report") { return time_report(); }
	if m_eq(path, "/api/time-quick-actions") {
		if m_eq(method, "GET") || m_eq(method, "HEAD") { return collection("time_quick_actions"); }
		return quick_action(method, body);
	}
	if m_eq(path, "/api/time-entries/start") {
		if admin() { set_default(body, "user_id", nothing()); }
		return start_timer(body);
	}
	if m_eq(path, "/api/external-integrations/clockify") { return configure_integration(0, body); }
	return missing();
}

fn api_resource(method, path, subject, params, provided, registry) {
	let body = api_body(provided);
	if !body { return 0; }
	let read = m_eq(method, "GET") || m_eq(method, "HEAD");
	let section = first(split(path + 5, 47));
	let id_part = first(params);
	let action = next(next(section));
	let target = next(id_part);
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
			if !admin_session() { return denied(); }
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
				if !admin_session() { return denied(); }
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
