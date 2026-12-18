import "activity.flex";

fn provider_note(parent) {
	if !encryption_key { return note(parent, "Set PUPLER_ENCRYPTION_KEY before saving Clockify credentials or running imports."); }
	if worker_disabled { return note(parent, "The import worker is disabled."); }
	if !auto_jobs { return note(parent, "Run imports manually. Set PUPLER_FLEX_JOBS=1 to enable automatic schedules."); }
	return note(parent, "Automatic schedules are enabled.");
}

fn integration_form(parent, row) {
	let card = box(parent, "card");
	let path = "/api/external-integrations/clockify";
	let method = "POST";
	let config = integration_config(row);
	let name = "default";
	let api = "https://api.clockify.me/api/v1";
	let reports = "https://reports.api.clockify.me/v1";
	if row {
		method = "PATCH";
		name = field(row, "name");
		path = m_cat("/api/external-integrations/", field(row, "id"));
		api = field(config, "api_base_url");
		reports = field(config, "reports_base_url");
	}
	let head = card_heading(card, "Clockify", 0);
	if row {
		if j_integer(row, "status") == 1 { toggle_action(head, path, "status", "2", "Disable"); }
		else { toggle_action(head, path, "status", "1", "Enable"); }
	}
	provider_note(card);
	let f = form(card, path, method, "fields");
	if !row { attr(f, "data-next", "/external-integrations/@id"); }
	required(input(field_box(f, "Integration name"), "name", "text", name, 0));
	required(input(field_box(f, "Workspace ID"), "workspace_id", "text", field(config, "workspace_id"), 0));
	let hint = "Enter your Clockify API key";
	if row { hint = "Leave blank to keep the current key"; }
	let wrap = field_box(f, "API key");
	ui_class(wrap, "field wide");
	let secret = input(wrap, "api_key", "password", 0, hint);
	attr(secret, "autocomplete", "new-password");
	if !row { required(secret); }
	let advanced = node(f, "details", "wide", 0);
	node(advanced, "summary", 0, "Provider addresses");
	let fields = box(advanced, "stack");
	input(field_box(fields, "API base URL"), "api_base_url", "url", api, 0);
	input(field_box(fields, "Reports base URL"), "reports_base_url", "url", reports, 0);
	let button = submit(box(f, "actions wide"), "Save integration", "primary");
	if !row && !encryption_key { attr(button, "disabled", ""); }
	if row { related(parent, "import_schedules", "integration_id", ident(row)); }
	return card;
}

fn joined_filter(params, name) {
	let out = m_buffer();
	let item = first(j_get(params, name));
	while item {
		if j_kind(item) == 2 { m_text(out, j_value(item)); }
		item = next(item);
		if item { m_text(out, ", "); }
	}
	return m_data(out);
}

fn schedule_form(parent, row) {
	let card = box(parent, "card");
	let path = "/api/import-schedules";
	let method = "POST";
	let cadence = 1;
	let timezone = "UTC";
	let days = "14";
	let params = j_object();
	if row {
		method = "PATCH";
		path = m_cat(path, m_cat("/", field(row, "id")));
		cadence = j_integer(row, "cadence");
		timezone = field(row, "timezone");
		params = j_parse(field(row, "params_json"));
		days = field(params, "lookback_days");
	}
	let head = card_heading(card, "Clockify import", 0);
	if row {
		if j_integer(row, "status") == 1 {
			toggle_action(head, path, "status", "2", "Pause");
			if encryption_key && !worker_disabled {
				let run = action(head, m_cat(path, "/run"), "POST", "Run now", "primary");
				attr(run, "data-next", "/jobs/@id");
			}
		} else { toggle_action(head, path, "status", "1", "Resume"); }
	}
	provider_note(card);
	let f = form(card, path, method, "fields");
	if !row { attr(f, "data-next", "/import-schedules/@id"); }
	edit_field(f, "import_schedules", row, "name");
	edit_field(f, "import_schedules", row, "integration_id");
	let interval = attr(node(field_box(f, "Repeat"), "select", 0, 0), "name", "cadence");
	option(interval, "1", "Manually", cadence == 1);
	option(interval, "2", "Every hour", cadence == 2);
	option(interval, "3", "Daily", cadence == 3);
	option(interval, "4", "Weekly", cadence == 4);
	required(input(field_box(f, "Time zone"), "timezone", "text", timezone, "Europe/Helsinki"));
	edit_field(f, "import_schedules", row, "next_run_at");
	attr(input(field_box(f, "Lookback in days"), "lookback_days", "number", days, "All history"), "min", "1");
	let mode = attr(node(field_box(f, "Import mode"), "select", 0, 0), "name", "dry_run");
	option(mode, "true", "Dry run", !row || truth(params, "dry_run"));
	option(mode, "false", "Save changes", row && !truth(params, "dry_run"));
	let client = ref_select(field_box(f, "Assign to client"), "client_id", field(params, "target_client_id"), 0);
	attr(client, "name", "target_client_id");
	let filters = node(f, "details", "wide", 0);
	node(filters, "summary", 0, "Filter Clockify entries");
	note(filters, "Enter comma-separated Clockify IDs or leave blank for all.");
	let group = box(filters, "stack");
	input(field_box(group, "User IDs"), "user_ids", "text", joined_filter(params, "user_ids"), 0);
	input(field_box(group, "Client IDs"), "client_ids", "text", joined_filter(params, "client_ids"), 0);
	input(field_box(group, "Project IDs"), "project_ids", "text", joined_filter(params, "project_ids"), 0);
	attr(node(group, "button", "quiet", "Load choices from Clockify"), "data-options", "");
	submit(box(f, "actions wide"), "Save schedule", "primary");
	if row { related(parent, "jobs", "schedule_id", ident(row)); }
	return card;
}

fn job_card(parent, row) {
	let card = box(parent, "card");
	let schedule = get("import_schedules", j_integer(row, "schedule_id"));
	let top = card_heading(card, job_status(j_integer(row, "status")), 0);
	if schedule { link(top, field(schedule, "name"), detail_route("import_schedules", ident(schedule)), "text-link"); }
	let result = j_parse(field(row, "result_json"));
	if truth(result, "dry_run") { note(card, "Dry run. These changes have not been saved."); }
	let unit = " rows processed";
	if j_integer(row, "processed_rows") == 1 { unit = " row processed"; }
	note(card, m_cat(field(row, "processed_rows"), unit));
	if m_len(field(row, "error_message")) { node(card, "p", "device-error", field(row, "error_message")); }
	let dates = box(card, "actions");
	moment(dates, field(row, "started_at"), "datetime");
	if m_len(field(row, "finished_at")) { label(dates, "→"); moment(dates, field(row, "finished_at"), "datetime"); }
	let part = first(split("created updated skipped", 32));
	while part && result {
		title(card, field_label(j_value(part)));
		let col = first(j_get(result, j_value(part)));
		while col {
			let line = box(card, "record");
			node(line, "span", "row-main", field_label(key(col)));
			node(line, "strong", "number", scalar_text(col));
			col = next(col);
		}
		part = next(part);
	}
	return card;
}
