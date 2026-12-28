import "http.flex";

// Puplerbar keeps a single CLI process and sends one JSON object per line.
// Configuration is read for each command. Never pass the key in argv.
fn tracker_path() {
	let path = h_getenv("PUPLER_OMARCHY_CONFIG");
	if m_len(path) { return path; }
	let dir = h_getenv("XDG_CONFIG_HOME");
	if !m_len(dir) { dir = m_cat(h_getenv("HOME"), "/.config"); }
	return m_cat(dir, "/pupler/omarchy.json");
}

fn tracker_config(path) {
	let fd = syscall(2, path, 0xa0800, 0, 0, 0, 0);
	if fd == -2 { return j_object(); }
	if fd < 0 { return fail(400, "Cannot read Puplerbar settings."); }
	let buf = m_take(65537);
	let size = 0;
	let n = 1;
	while n && size < 65537 {
		n = syscall(0, fd, buf + size, 65537 - size, 0, 0, 0);
		if n > 0 { size = size + n; }
		else if n < 0 && n != -4 { size = 65537; }
	}
	syscall(3, fd, 0, 0, 0, 0, 0);
	let data = 0;
	if size <= 65536 { data = j_parse_bytes(buf, size); }
	if j_kind(data) != 4 { return fail(400, "Invalid Puplerbar settings."); }
	return data;
}

fn tracker_save(path, origin, token, user) {
	let data = j_object();
	j_add(data, "baseUrl", j_text(origin));
	if token { j_add(data, "apiKey", j_text(token)); }
	if user { j_add(data, "userId", j_reference(user)); }
	let text = m_cat(j_encode(data), "\n");
	h_mkdir(h_dir(path));
	return cli_save(path, text, m_len(text), 1);
}

fn tracker_projects() {
	let projects = j_array();
	let offset = 0;
	let more = 1;
	while more {
		let page = cli_call("GET", m_cat("projects?archived_at=null&limit=500&offset=", m_int(offset)), 0);
		if j_kind(page) != 3 { return fail(500, "Invalid project response."); }
		let project = first(page);
		while project {
			if !j_kind(j_get(project, "archived_at")) && j_kind(j_get(j_get(project, "client"), "archived_at")) <= 0 {
				j_add(projects, 0, j_reference(project));
			}
			project = next(project);
		}
		offset = offset + j_count(page);
		more = j_count(page) == 500;
		if more && offset >= 10000 { return fail(400, "Too many projects for Puplerbar."); }
	}
	return projects;
}

fn tracker_user(configured) {
	if configured {
		if !j_kind(configured) || (j_kind(configured) == 1 && j_value(configured) > 0 && j_value(configured) <= 9007199254740991) {
			return configured;
		}
		return fail(400, "userId must be a positive integer or null.");
	}
	let info = cli_call("GET", "auth/session", 0);
	let id = ident(j_get(info, "user"));
	if id <= 0 { return fail(500, "Invalid session response."); }
	return j_number(id);
}

fn tracker_current(user) {
	if !user { return 0; }
	let rows = cli_call("GET", m_cat("time-entries?running=true&user_id=", j_encode(user)), 0);
	if j_kind(rows) != 3 { return fail(500, "Invalid timer response."); }
	let entry = first(rows);
	while entry {
		let owner = j_get(entry, "user_id");
		if !j_kind(j_get(entry, "ended_at")) && j_kind(owner) == j_kind(user) && j_value(owner) == j_value(user) { return j_reference(entry); }
		entry = next(entry);
	}
	return nothing();
}

fn tracker_start(input, user, entry) {
	let id = j_integer(input, "projectId");
	if id <= 0 { return fail(400, "Choose a project before starting."); }
	if j_kind(entry) == 4 { return fail(409, "A timer is already running. Stop it before starting another."); }
	let project = first(tracker_projects());
	while project && ident(project) != id { project = next(project); }
	if !project { return fail(400, "Project is unavailable. Choose an active project."); }
	let description = j_get(input, "description");
	if description && j_kind(description) != 2 { return fail(400, "Description must be text."); }
	let text = trim(j_string(input, "description"));
	let body = j_object();
	j_add(body, "user_id", j_reference(user));
	j_add(body, "project_id", j_number(id));
	if m_len(text) { j_add(body, "description", j_text(text)); }
	else { j_add(body, "description", nothing()); }
	return cli_call("POST", "time-entries/start", body);
}

fn tracker_command(input, out) {
	let action = j_string(input, "action");
	if !contains_word("configure clear-key status create-project start stop", action) { return fail(400, "Invalid tracker command."); }
	let path = tracker_path();
	let config = tracker_config(path);
	if !config { return 0; }
	let origin = j_string(config, "baseUrl");
	let token = j_string(config, "apiKey");
	let selected = j_get(config, "userId");
	if !m_len(origin) { origin = "http://localhost:5995"; }
	put(out, "baseUrl", j_text(origin));
	if m_eq(action, "clear-key") { return tracker_save(path, origin, 0, selected); }
	let setup = m_eq(action, "configure");
	if setup {
		origin = trim(j_string(input, "baseUrl"));
		if !m_len(origin) { origin = "http://localhost:5995"; }
		token = trim(j_string(input, "apiKey"));
	} else if !m_len(token) { return 1; }
	if !cli_origin(origin) { return 0; }
	origin = m_slice(cli_base, m_len(cli_base) - 1);
	let i = 7;
	while i < m_len(token) && enc_base64_value(load8(token + i)) >= 0 { i = i + 1; }
	if !starts(token, "pupler_") || i != 50 || m_len(token) != 50 { return fail(400, "Paste a Pupler API key from Settings."); }
	cli_auth = m_cat("Authorization: Bearer ", token);
	if !setup { put(out, "needsConfig", boolean(0)); }
	if m_eq(action, "create-project") {
		let name = trim(j_string(input, "projectName"));
		if !m_len(name) { return fail(400, "Enter a project name."); }
		let body = j_object();
		j_add(body, "name", j_text(name));
		let project = cli_call("POST", "projects", body);
		if !project { return 0; }
		j_add(out, "createdProject", project);
		return 1;
	}
	let user = tracker_user(selected);
	let entry = tracker_current(user);
	if problem { return 0; }
	if setup {
		if !tracker_save(path, origin, token, selected) { return 0; }
		put(out, "baseUrl", j_text(origin));
		put(out, "needsConfig", boolean(0));
		j_add(out, "saved", boolean(1));
	} else if m_eq(action, "start") {
		entry = tracker_start(input, user, entry);
		if !entry { return 0; }
		j_add(out, "started", boolean(1));
	} else if m_eq(action, "stop") {
		let id = ident(input);
		if id <= 0 || ident(entry) != id { return fail(409, "Timer changed. Review the current timer before stopping."); }
		if !j_integer(entry, "project_id") { return fail(400, "Choose a project in Pupler before stopping this timer."); }
		if !cli_call("POST", m_cat("time-entries/", m_cat(m_int(id), "/stop")), j_object()) { return 0; }
		entry = tracker_current(user);
	}
	if truth(input, "includeProjects") { j_add(out, "projects", tracker_projects()); }
	put(out, "entry", entry);
	return !problem;
}

fn tracker_reply(line, length) {
	let mark = m_mark();
	let host = h_mark();
	problem = 0;
	status = 200;
	cli_auth = 0;
	cli_base = 0;
	let out = j_object();
	j_add(out, "entry", nothing());
	j_add(out, "needsConfig", boolean(1));
	if length <= 65536 { tracker_command(j_parse_bytes(line, length), out); }
	else { fail(400, "Tracker command too long."); }
	if status == 401 {
		put(out, "needsConfig", boolean(1));
		problem = "API key rejected. Enter a valid key from Pupler Settings.";
	}
	if !problem { problem = ""; }
	j_add(out, "error", j_text(problem));
	let data = m_cat(j_encode(out), "\n");
	let ok = h_write(1, data, m_len(data)) == m_len(data);
	m_reset(mark);
	h_reset(host);
	return ok;
}

fn tracker_main() {
	cli_timeout = 8000;
	let chunk = m_take(4096);
	let line = m_take(65536);
	let used = 0;
	while 1 {
		let n = syscall(0, 0, chunk, 4096, 0, 0, 0);
		if !n {
			if used { tracker_reply(line, used); }
			return 0;
		}
		if n < 0 && n != -4 { return 1; }
		let i = 0;
		while i < n {
			let c = load8(chunk + i);
			if c == 10 {
				if !tracker_reply(line, used) { return 1; }
				used = 0;
			} else if used < 65536 { store8(line + used, c); used = used + 1; }
			else { used = 65537; }
			i = i + 1;
		}
	}
	return 0;
}
