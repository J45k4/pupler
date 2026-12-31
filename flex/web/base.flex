import "../api.flex";
import "monolith/ui.flex";

global stylesheet = 0;
global client_js = 0;
global icon_file = 0;
global map_js = 0;
global calendar_js = 0;
global device_js = 0;
global timer_picker_js = 0;
global device_store = 0;
global device_model = 0;
global sync_model = 0;
global sync_store = 0;
global sync_decisions = 0;
global device_shell = 0;
global device_worker = 0;
global view_bytes = 0;

fn init_assets() {
	stylesheet = pupler_resource("flex/web/style.css", "text/css; charset=utf-8");
	client_js = pupler_resource("flex/web/client.js", "text/javascript; charset=utf-8");
	map_js = pupler_resource("flex/web/map.js", "text/javascript; charset=utf-8");
	calendar_js = pupler_resource("flex/web/calendar.js", "text/javascript; charset=utf-8");
	icon_file = pupler_resource("flex/web/favicon.png", "image/png");
	m_assert(stylesheet && client_js && icon_file && map_js && calendar_js, "Missing Pupler web assets");
	let js = "text/javascript; charset=utf-8";
	device_js = pupler_resource("flex/web/device.js", js);
	timer_picker_js = pupler_resource("flex/web/timer-picker.js", js);
	device_store = pupler_resource("flex/web/device-store.js", js);
	device_model = pupler_resource("flex/web/device-model.js", js);
	device_shell = pupler_resource("flex/web/offline.html", "text/html; charset=utf-8");
	sync_model = pupler_resource("flexscript/libs/monolith/sync.js", js);
	sync_store = pupler_resource("flexscript/libs/monolith/sync-store.js", js);
	sync_decisions = pupler_resource("flexscript/libs/monolith/sync-decisions.js", js);
	let shell = pupler_resource("flexscript/libs/monolith/sync-worker.js", js);
	m_assert(sync_model && sync_store && sync_decisions && shell, "Missing Monolith sync assets");
	let worker = pupler_resource("flex/web/worker.js", js);
	m_assert(device_js && timer_picker_js && device_store && device_model && device_shell && worker, "Missing device assets");
	let versions = m_cat(mono_resource_version(stylesheet), mono_resource_version(icon_file));
	versions = m_cat(versions, m_cat(mono_resource_version(device_js), mono_resource_version(device_model)));
	versions = m_cat(versions, mono_resource_version(timer_picker_js));
	versions = m_cat(versions, m_cat(mono_resource_version(device_shell), mono_resource_version(device_store)));
	versions = m_cat(versions, m_cat(mono_resource_version(sync_model), mono_resource_version(sync_store)));
	versions = m_cat(versions, m_cat(mono_resource_version(sync_decisions), mono_resource_version(shell)));
	versions = m_cat(versions, mono_resource_version(worker));
	let program = m_cat(mono_resource_data(shell), m_cat("\n", mono_resource_data(worker)));
	device_worker = m_cat("const revision = \"", m_cat(digest(versions), m_cat("\"\n", program)));
	mono_resource_release(shell);
	mono_resource_release(worker);
	return 1;
}

fn device_link(parent) {
	return attr(link(parent, "On this device", "/offline", "device-link"), "data-device", "");
}

fn asset(fd, resource) {
	let version = web_get("v");
	if !m_len(version) { return web_resource(fd, resource, "revalidate", 0); }
	if !m_eq(version, mono_resource_version(resource)) { return error_reply(fd, 404, "Asset not found."); }
	return web_resource(fd, resource, "immutable", 31536000);
}

fn mono_token() { return csrf; }
fn begin_page() {
	ui_begin();
	// Allow room for the static document and Monolith's form markup.
	view_bytes = 8192;
	return 1;
}

fn account_markup(value) {
	// A byte becomes at most six bytes when escaped as HTML. Keep the
	// response below Monolith's 8 MiB limit even for imported long labels.
	view_bytes = view_bytes + m_len(value) * 6;
	if view_bytes >= 8388608 { return fail(413, "Too much text to show on one page. Narrow the results."); }
	return 1;
}

fn node_id() { return m_cat("n", m_int(ui_count)); }
fn node(parent, tag, class, text) {
	if ui_count >= 2048 {
		// Stop the SDK's fatal tree assertion. Discard this view before
		// serializing it and leave subsequent requests unaffected.
		fail(413, "Too many rows to show on one page. Narrow the results.");
		ui_begin();
	}
	view_bytes = view_bytes + 320;
	account_markup(text);
	let child = ui_node(tag, node_id(), text);
	if class { ui_class(child, class); }
	if parent { ui_add(parent, child); }
	return child;
}

fn box(parent, class) { return node(parent, "div", class, 0); }
fn attr(el, name, value) {
	view_bytes = view_bytes + m_len(name) + 4;
	account_markup(value);
	return ui_attribute(el, name, value);
}
fn label(parent, text) { return node(parent, "span", 0, text); }
fn note(parent, text) { return node(parent, "p", "muted", text); }
fn title(parent, text) { return node(parent, "h2", 0, text); }
fn link(parent, text, href, class) { return attr(node(parent, "a", class, text), "href", href); }

fn icon(parent, name) {
	let d = "M5 12h14 M12 5v14";
	if m_eq(name, "overview") { d = "M3 3h7v7H3z M14 3h7v7h-7z M3 14h7v7H3z M14 14h7v7h-7z"; }
	if m_eq(name, "clock") { d = "M12 7v5l3 2 M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0"; }
	if m_eq(name, "bag") { d = "M4 8h16l1 13H3L4 8z M8 10V7a4 4 0 0 1 8 0v3"; }
	if m_eq(name, "todo") { d = "M20 12v7a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h10 M8 11l4 4L22 4"; }
	if m_eq(name, "place") { d = "M20 10c0 5-8 12-8 12S4 15 4 10a8 8 0 1 1 16 0z M15 10a3 3 0 1 1-6 0 3 3 0 1 1 6 0"; }
	if m_eq(name, "folder") { d = "M3 18V6a2 2 0 0 1 2-2h5l2 3h7a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"; }
	if m_eq(name, "people") { d = "M15 20v-1a5 5 0 0 0-5-5H7a5 5 0 0 0-5 5v1 M12 7a3.5 3.5 0 1 1-7 0 3.5 3.5 0 1 1 7 0 M16 4a3.5 3.5 0 0 1 0 7 M18 14a5 5 0 0 1 4 5v1"; }
	if m_eq(name, "report") { d = "M3 3v18h18 M8 16v-5 M13 16V4 M18 16V8"; }
	if m_eq(name, "box") { d = "M3 7l9-5 9 5v10l-9 5-9-5z M3 7l9 5 9-5 M12 12v10 M7.5 4.5l9 5"; }
	if m_eq(name, "tag") { d = "M3 4v8l9 9 9-9-9-9H4a1 1 0 0 0-1 1z M8 8h.1"; }
	if m_eq(name, "book") { d = "M12 6Q7 3 2 5v14q5-2 10 1 5-3 10-1V5q-5-2-10 1v14"; }
	if m_eq(name, "receipt") { d = "M5 2l3 2 4-2 4 2 3-2v20l-3-2-4 2-4-2-3 2z M9 9h6 M9 13h5"; }
	if m_eq(name, "money") { d = "M19 6a8 8 0 1 0 0 12 M3 10h11 M3 14h10"; }
	if m_eq(name, "settings") { d = "M4 6h7 M15 6h5 M4 12h2 M10 12h10 M4 18h10 M18 18h2 M11 4v4h4V4z M6 10v4h4v-4z M14 16v4h4v-4z"; }
	if m_eq(name, "plug") { d = "M9 3v5 M15 3v5 M5 8h14 M7 8v4a5 5 0 1 0 10 0V8 M12 17v4"; }
	if m_eq(name, "menu") { d = "M4 6h16M4 12h16M4 18h16"; }
	if m_eq(name, "arrow") { d = "M5 12h14 M13 6l6 6-6 6"; }
	if m_eq(name, "play") { d = "M6 4l13 8-13 8z"; }
	if m_eq(name, "stop") { d = "M5 5h14v14H5z"; }
	let svg = node(parent, "svg", "icon", 0);
	attr(svg, "viewbox", "0 0 24 24");
	attr(svg, "aria-hidden", "true");
	attr(node(svg, "path", 0, 0), "d", d);
	return svg;
}

fn brand(parent) {
	let a = link(parent, 0, "/", "brand");
	let logo = node(a, "img", 0, 0);
	attr(logo, "src", "/favicon.png");
	attr(logo, "alt", "");
	label(a, "Pupler");
	return a;
}

fn nav_item(nav, path, text, symbol, active) {
	let a = link(nav, 0, path, "nav-item");
	if active { attr(a, "aria-current", "page"); }
	icon(a, symbol);
	label(a, text);
	return a;
}

fn sidebar(root) {
	let side = node(root, "aside", "sidebar", 0);
	brand(side);
	let nav = node(side, "nav", 0, 0);
	attr(nav, "aria-label", "Main");
	nav_item(nav, "/", "Overview", "overview", m_eq(web_path, "/"));
	if can("shopping_lists:read") { nav_item(nav, "/shoppinglist", "Shopping lists", "bag", starts(web_path, "/shopping")); }
	if can("todos:read") { nav_item(nav, "/todos", "Todos", "todo", starts(web_path, "/todo")); }
	if can("locations:read") { nav_item(nav, "/locations", "Locations", "place", starts(web_path, "/location") || starts(web_path, "/tracks")); }
	if can("time:read") || can("projects:read") || can("clients:read") {
		node(nav, "p", "group-label", "Time");
	}
	if can("time:read") { nav_item(nav, "/time", "Timer", "clock", m_eq(web_path, "/time") || starts(web_path, "/time-")); }
	if can("projects:read") { nav_item(nav, "/projects", "Projects", "folder", starts(web_path, "/projects")); }
	if can("clients:read") { nav_item(nav, "/clients", "Clients", "people", starts(web_path, "/clients")); }
	if can("time:read") { nav_item(nav, "/time/overview", "Time reports", "report", starts(web_path, "/time/")); }
	if can("inventory:read") || can("products:read") || can("recipes:read") || can("receipts:read") || can("spending:read") {
		node(nav, "p", "group-label", "Kitchen");
	}
	if can("inventory:read") { nav_item(nav, "/inventory", "Inventory", "box", starts(web_path, "/inventory")); }
	if can("products:read") { nav_item(nav, "/products", "Products", "tag", starts(web_path, "/product") || starts(web_path, "/ingredients")); }
	if can("recipes:read") { nav_item(nav, "/recipes", "Recipes", "book", starts(web_path, "/recipe") || starts(web_path, "/meal-")); }
	if can("receipts:read") { nav_item(nav, "/receipts", "Receipts", "receipt", starts(web_path, "/receipt") || starts(web_path, "/groups")); }
	if can("spending:read") { nav_item(nav, "/spending", "Spending", "money", starts(web_path, "/spending")); }
	let users = api_visible("GET", "/api/users");
	let integrations = api_visible("GET", "/api/external-integrations");
	if users || integrations {
		node(nav, "p", "group-label", "Administration");
		if users { nav_item(nav, "/users", "Users", "people", starts(web_path, "/users")); }
		if integrations { nav_item(nav, "/integrations", "Integrations", "plug", starts(web_path, "/integrations") || starts(web_path, "/import-") || starts(web_path, "/jobs")); }
	}
	device_link(side);
	let foot = link(side, 0, "/settings", "profile");
	icon(foot, "settings");
	let name = box(foot, "identity");
	node(name, "strong", 0, field(viewer, "name"));
	node(name, "small", "muted", "Account settings");
	return side;
}

fn heading(parent, text) {
	let head = box(parent, "page-heading");
	node(head, "h1", 0, text);
	return head;
}

fn card_heading(parent, text, href) {
	let top = box(parent, "card-heading");
	title(top, text);
	if href {
		let a = link(top, 0, href, "more");
		attr(a, "aria-label", m_cat("Open ", text));
		icon(a, "arrow");
	}
	return top;
}

fn moment(parent, value, kind) {
	if !m_len(value) { return label(parent, "—"); }
	let time = node(parent, "time", "date", value);
	attr(time, "datetime", value);
	attr(time, "data-format", kind);
	return time;
}

fn stat(parent, caption, value) {
	let el = box(parent, "stat");
	node(el, "span", "muted", caption);
	return node(el, "strong", "number", value);
}

fn empty_state(parent, text) { return node(parent, "p", "empty", text); }

fn tabs(parent, names) {
	let nav = box(parent, "tabs");
	let pair = first(split(names, 124));
	while pair && next(pair) {
		let path = j_value(pair);
		let a = link(nav, j_value(next(pair)), path, 0);
		if m_eq(web_path, path) { attr(a, "aria-current", "page"); }
		pair = next(next(pair));
	}
	return nav;
}

fn form(parent, path, method, class) {
	account_markup(path);
	let el = ui_action(node(parent, "form", class, 0), path, 0);
	attr(el, "data-method", method);
	let hidden = node(el, "input", 0, 0);
	attr(hidden, "type", "hidden");
	attr(hidden, "name", "_method");
	attr(hidden, "value", method);
	return el;
}

fn input(parent, name, kind, value, hint) {
	let el = node(parent, "input", 0, hint);
	attr(el, "name", name);
	attr(el, "type", kind);
	if value { attr(el, "value", value); }
	if hint { attr(el, "aria-label", hint); }
	return el;
}

fn hidden(form_node, name, value) { return input(form_node, name, "hidden", value, 0); }
fn submit(parent, text, class) { return attr(node(parent, "button", class, text), "type", "submit"); }

fn action(parent, path, method, text, class) {
	let f = form(parent, path, method, "inline");
	submit(f, text, class);
	return f;
}

fn toggle_action(parent, path, col, value, text) {
	let f = action(parent, path, "PATCH", text, "quiet small");
	hidden(f, col, value);
	return f;
}

fn remove_action(parent, path, redirect) {
	let f = action(parent, path, "DELETE", "Delete", "danger");
	attr(f, "data-confirm", "Delete this record? This cannot be undone.");
	if redirect { attr(f, "data-next", redirect); }
	return f;
}

fn option(parent, value, text, selected) {
	let el = attr(node(parent, "option", 0, text), "value", value);
	if selected { attr(el, "selected", ""); }
	return el;
}

fn field_box(parent, text) {
	let wrap = node(parent, "label", "field", 0);
	label(wrap, text);
	return wrap;
}

fn required(el) { return attr(el, "required", ""); }

fn login_destination() {
	let request = web_get("connect");
	if url_token(request) { return m_cat("/oauth/authorize?request=", request); }
	return "/";
}

fn auth_page(root) {
	let setup_mode = !count(scan("users"));
	let main = node(root, "main", "auth", 0);
	let card = box(main, "card sign-in");
	brand(card);
	let path = "/api/auth/login";
	let text = "Sign in";
	if setup_mode { path = "/api/auth/setup"; text = "Create administrator"; }
	node(card, "h1", 0, text);
	if setup_mode { note(card, "This account will manage your new Pupler database."); }
	let f = form(card, path, "POST", "stack");
	attr(f, "data-next", login_destination());
	if setup_mode { required(input(field_box(f, "Name"), "name", "text", 0, 0)); }
	attr(required(input(field_box(f, "Username"), "username", "text", 0, 0)), "autocomplete", "username");
	let pass = required(input(field_box(f, "Password"), "password", "password", 0, 0));
	if setup_mode { attr(pass, "minlength", "8"); attr(pass, "autocomplete", "new-password"); }
	else { attr(pass, "autocomplete", "current-password"); }
	submit(f, text, "primary");
	if !setup_mode && fido { attr(node(card, "button", "quiet", "Sign in with a passkey"), "data-passkey", "login"); }
	return main;
}
