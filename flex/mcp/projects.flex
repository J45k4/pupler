import "collections.flex";

fn mcp_ack(id, action) {
	let out = j_object();
	j_add(out, "id", j_number(id));
	j_add(out, action, boolean(1));
	return out;
}

fn mcp_client_summary(id) {
	let row = get("clients", id);
	if !row { return nothing(); }
	return project_fields(row, "id name color archived_at");
}

fn mcp_project_client(row) {
	redact_links(row);
	if mcp_can("clients:read") { j_add(row, "client", mcp_client_summary(j_integer(row, "client_id"))); }
	return row;
}

fn mcp_project_summary(id) {
	let row = get("projects", id);
	if !row { return nothing(); }
	return mcp_project_client(project_fields(row, "id name color archived_at client_id"));
}

fn mcp_duration_ms(start, end) {
	let until = mcp_now;
	if m_len(end) { until = instant(end); }
	return elapsed_ms(instant(start), until);
}

fn mcp_project_usage(id) {
	let rows = scan("time_entries");
	let n = 0;
	let total = 0;
	let latest = 0;
	let i = 0;
	while i < count(rows) {
		let raw = at(rows, i);
		if word(raw, 2) == id && word(raw, 1) == user_id() {
			let mark = m_mark();
			let start = instant(word(raw, 4));
			if !n || start > latest { latest = start; }
			total = add_milliseconds(total, mcp_duration_ms(word(raw, 4), word(raw, 5)));
			n = n + 1;
			m_reset(mark);
		}
		i = i + 1;
	}
	let result = j_object();
	j_add(result, "entry_count", j_number(n));
	j_add(result, "total_seconds", seconds_number(total));
	if n { j_add(result, "latest_started_at", j_text(iso(latest))); }
	else { j_add(result, "latest_started_at", nothing()); }
	return result;
}

// Schedules and jobs refer to target clients inside JSON, outside the
// relational checks performed by the ordinary resource routes.
fn mcp_client_import(name, id) {
	let rows = scan(name);
	let i = 0;
	while i < count(rows) {
		let raw = at(rows, i);
		if !m_eq(name, "jobs") || word(raw, 4) == 1 || word(raw, 4) == 2 {
			let params = j_parse(raw_field(name, raw, "params_json"));
			if !params || j_integer(params, "target_client_id") == id { return 1; }
		}
		i = i + 1;
	}
	return 0;
}

fn mcp_delete_catalog(name, id) {
	if m_eq(name, "clients") {
		if by_value("projects", "client_id", id, 0) { return fail(409, "Move the client's projects first, or archive it instead"); }
		if mcp_client_import("import_schedules", id) || mcp_client_import("jobs", id) {
			return fail(409, "An import depends on this client. Archive it instead.");
		}
	} else if by_value("time_entries", "project_id", id, 0) || by_value("time_quick_actions", "project_id", id, 0) ||
		by_value("clockify_project_links", "project_id", id, 0) {
		return fail(409, "This project is still in use. Archive it instead.");
	}
	if !delete_resource(name, id) { return 0; }
	return mcp_ack(id, "deleted");
}

fn mcp_archive(name, raw, archive) {
	let row = record(name, raw);
	if !!m_len(field(row, "archived_at")) == archive { return row; }
	if archive { put(row, "archived_at", j_text(iso(mcp_now))); }
	else { put(row, "archived_at", nothing()); }
	return save(name, raw, row);
}

fn mcp_preview_projects(source, target) {
	let all = mcp_can("time:read_all");
	let rows = scan("time_entries");
	let n = 0;
	let running = 0;
	let i = 0;
	while i < count(rows) {
		let raw = at(rows, i);
		if word(raw, 2) == ident(source) && (all || word(raw, 1) == user_id()) {
			n = n + 1;
			if !word(raw, 5) { running = running + 1; }
		}
		i = i + 1;
	}
	let out = j_object();
	j_add(out, "source", mcp_project_client(source));
	j_add(out, "target", mcp_project_client(target));
	j_add(out, "time_entry_count", j_number(n));
	j_add(out, "running_count", j_number(running));
	j_add(out, "includes_all_users", boolean(all));
	j_add(out, "target_archived", boolean(m_len(field(target, "archived_at"))));
	return out;
}

fn mcp_save_entry(raw, row) {
	return save_versioned("time_entries", raw, row, mcp_now);
}

// A project merge moves only time, leaving starred shortcuts and Clockify
// links on the original project. Check removal in the same transaction.
fn mcp_move_links(projects, source, target) {
	let name = "projects";
	let col = "client_id";
	if projects { name = "time_entries"; col = "project_id"; }
	let rows = scan(name);
	let i = 0;
	let n = 0;
	while i < count(rows) && !problem {
		let raw = at(rows, i);
		if raw_field(name, raw, col) == source {
			if !projects && !can("projects:write") { return denied(); }
			if projects && word(raw, 1) != user_id() && !mcp_require("time:write_all") { return 0; }
			if projects && !policy_project_move(user_id(), word(raw, 1), admin(), can("time:write")) { return denied(); }
			let row = record(name, raw);
			put(row, col, j_number(target));
			if projects { mcp_save_entry(raw, row); }
			else { save(name, raw, row); }
			n = n + 1;
		}
		i = i + 1;
	}
	return n;
}

fn mcp_merge_catalog(name, tool, args) {
	let from = j_integer(args, "source_id");
	let to = j_integer(args, "target_id");
	if from == to { return fail(400, "Source and target must differ"); }
	let remove = truth(args, "delete_source");
	let archive = truth(args, "archive_source") || (!j_get(args, "archive_source") && !remove);
	if remove && archive { return fail(400, "Choose archive_source or delete_source"); }
	let source = raw_by_id(name, from);
	let target = raw_by_id(name, to);
	if !source || !target { return missing(); }
	if m_eq(tool, "preview_project_merge") { return mcp_preview_projects(record(name, source), record(name, target)); }
	let projects = m_eq(name, "projects");
	if raw_field(name, target, "archived_at") {
		if projects { return fail(409, "Restore the target project first"); }
		return fail(409, "Restore the target client first");
	}
	let moved = mcp_move_links(projects, from, to);
	if problem || !save(name, target, record(name, target)) { return 0; }
	if remove && !mcp_delete_catalog(name, from) { return 0; }
	if archive && !mcp_archive(name, source, 1) { return 0; }
	let out = project_fields(args, "source_id target_id");
	j_add(out, "source_deleted", boolean(remove));
	j_add(out, "source_archived", boolean(archive));
	if projects {
		if mcp_can("time:read_all") || (!mcp_can("time:write_all") && mcp_can("time:read")) {
			j_add(out, "moved_time_entry_count", j_number(moved));
		}
	} else if mcp_can("projects:read") { j_add(out, "moved_project_count", j_number(moved)); }
	return out;
}

fn mcp_catalog_tool(name, tool, args) {
	let projects = m_eq(name, "projects");
	if starts(tool, "list_") {
		put(args, "query", j_text(trim(field(args, "query"))));
		return mcp_page(name, name, args);
	}
	if starts(tool, "merge_") || m_eq(tool, "preview_project_merge") { return mcp_merge_catalog(name, tool, args); }
	let id = j_integer(args, "client_id");
	if projects { id = j_integer(args, "project_id"); }
	let raw = raw_by_id(name, id);
	if id && !raw { return missing(); }
	if starts(tool, "delete_") { return mcp_delete_catalog(name, id); }
	if starts(tool, "get_") {
		let row = record(name, raw);
		if projects {
			if mcp_can("time:read") { j_add(row, "usage", mcp_project_usage(id)); }
			return mcp_project_client(row);
		}
		if mcp_can("projects:read") { return mcp_page_into(row, "projects", "projects", args); }
		return row;
	}
	if starts(tool, "archive_") || starts(tool, "restore_") {
		if !mcp_archive(name, raw, starts(tool, "archive_")) { return 0; }
	} else {
		let input = args;
		if id { input = j_get(args, "changes"); }
		let saved = change(name, id, input);
		if !saved { return 0; }
		id = ident(saved);
	}
	if !mcp_can(m_cat(name, ":read")) { return mcp_ack(id, "success"); }
	let row = get(name, id);
	if projects { return mcp_project_client(row); }
	return row;
}
