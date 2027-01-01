import "offline.flex";
import "catalog.flex";

fn custom_rules(text) { return obj("permissions", json(text)); }
fn set_rules(text) { return patch("/api/users/2", custom_rules(text)); }
fn as_guest(method, path, body, session, code) { return http(method, path, body, cookie_header(session), code); }
fn access_get(path, session) { return as_guest("GET", path, 0, session, 200); }

fn restricted_routes(headers) {
	let paths = j_first(j_split("receipts receipt-items groups products product-links ingredients inventory-items inventory-containers recipes recipe-ingredients meal-plan-items spending product-stats projects clients time-entries time-quick-actions time-report tracks location-points locations users jobs import-schedules external-integrations", 32));
	while paths {
		let path = m_cat("/api/", j_value(paths));
		http("GET", path, 0, headers, 403);
		if !h_has("spending product-stats time-quick-actions time-report jobs external-integrations", j_value(paths)) {
			http("POST", path, j_object(), headers, 403);
		}
		paths = j_next(paths);
	}
	http("GET", "/api/products/1/picture", 0, headers, 403);
	http("GET", "/api/inventory-items/1/pictures", 0, headers, 403);
	http("POST", "/api/time-entries/start", j_object(), headers, 403);
	http("POST", "/api/projects/1/merge", j_object(), headers, 403);
	http("GET", "/api/receipts/1", 0, headers, 404);
	http("PATCH", "/api/users/2", obj("is_admin", j_boolean(1)), headers, 403);
	return 1;
}

fn access_accounts() {
	if begin_case("access / new users are guests on every route and cannot grant themselves privileges") {
		setup();
		let guest = new_account("guest", "example-password", 0);
		let session = session_of(guest);
		let headers = cookie_header(session);
		let info = get("/api/users/2");
		expect(info, "access_profile", j_text("guest"));
		matches(info, "permissions", json("{\"shopping_lists\":\"edit\",\"todos\":\"edit\",\"time\":\"none\",\"receipts\":\"none\"}"));
		let identity = access_get("/api/auth/session", session);
		let saved = snapshot(session);
		expect(identity, "user.permissions", j_get(info, "permissions"));
		expect(identity, "account", j_get(saved, "account"));
		expect(identity, "access_revision", j_get(saved, "access_revision"));
		expect(info, "password_hash", 0);
		restricted_routes(headers);
		let key = http("POST", "/api/auth/api-keys", obj("name", j_text("Guest")), headers, 201);
		restricted_routes(bearer(text_at(key, "key")));
		expect(http("GET", "/api/auth/session", 0, bearer(text_at(key, "key")), 200), "account", 0);
		http("PATCH", "/api/users/2", custom_rules("{\"clients\":\"edit\"}"), headers, 403);
		count_is(access_get("/api/shopping-lists", session), 0);
		count_is(access_get("/api/todo-lists", session), 0);
		as_guest("GET", "/api/todo-lists/1", 0, session, 404);
		let own = as_guest("POST", "/api/todo-lists", obj("name", j_text("Private")), session, 201);
		expect(own, "role", j_number(4));
		api("GET", path_id("/api/todo-lists", own), 0, 404);
		api("PATCH", "/api/users/1", obj("is_admin", j_boolean(0)), 400);
		finish_case();
	}
	if begin_case("access / each view permission opens exactly its own collections without enabling writes") {
		setup();
		let session = session_of(new_account("viewer", "example-password", 0));
		let key = as_guest("POST", "/api/auth/api-keys", obj("name", j_text("Viewer")), session, 201);
		let headers = bearer(text_at(key, "key"));
		// Independent of the production resource registry. Exercise the same
		// credentials after each replacement, including the locations alias.
		let routes = obj("products", j_text("products ingredients product-links"));
		add(routes, "receipts", j_text("receipts receipt-items groups"));
		add(routes, "inventory", j_text("inventory-items inventory-containers"));
		add(routes, "recipes", j_text("recipes recipe-ingredients meal-plan-items"));
		add(routes, "shopping_lists", j_text("shopping-lists shopping-list-items"));
		add(routes, "todos", j_text("todo-lists todos"));
		add(routes, "time", j_text("time-entries"));
		add(routes, "projects", j_text("projects"));
		add(routes, "clients", j_text("clients"));
		add(routes, "locations", j_text("locations location-points tracks"));
		let feature = j_first(routes);
		while feature {
			patch("/api/users/2", obj("permissions", obj(j_key(feature), j_text("view"))));
			let group = j_first(routes);
			while group {
				let paths = j_first(j_split(j_value(group), 32));
				while paths {
					let path = m_cat("/api/", j_value(paths));
					if group == feature {
						http("GET", path, 0, headers, 200);
						as_guest("GET", path, 0, session, 200);
						http("POST", path, j_object(), headers, 403);
						as_guest("PATCH", m_cat(path, "/1"), j_object(), session, 403);
						http("PUT", m_cat(path, "/1"), j_object(), headers, 403);
						as_guest("DELETE", m_cat(path, "/1"), 0, session, 404);
					} else { http("GET", path, 0, headers, 403); }
					paths = j_next(paths);
				}
				group = j_next(group);
			}
			feature = j_next(feature);
		}
		finish_case();
	}
	if begin_case("access / presets and custom rules replace grants on a live session and API key and survive restart") {
		setup();
		let session = session_of(new_account("guest", "example-password", 0));
		let key = as_guest("POST", "/api/auth/api-keys", obj("name", j_text("Test")), session, 201);
		let headers = bearer(text_at(key, "key"));
		let family = patch("/api/users/2", obj("access_profile", j_text("family")));
		matches(family, "permissions", json("{\"recipes\":\"edit\",\"products\":\"edit\",\"inventory\":\"edit\",\"time\":\"none\",\"receipts\":\"none\"}"));
		let product = http("POST", "/api/products", json("{\"is_perishable\":false,\"name\":\"Plums\",\"category\":\"Produce\"}"), headers, 201);
		let path = path_id("/api/products", product);
		as_guest("GET", "/api/receipts", 0, session, 403);
		let custom = set_rules("{\"products\":\"view\",\"clients\":\"edit\",\"time\":\"view\"}");
		expect(custom, "access_profile", j_text("custom"));
		expect(custom, "permissions.recipes", j_text("none"));
		http("GET", path, 0, headers, 200);
		http("PATCH", path, obj("name", j_text("Changed")), headers, 403);
		as_guest("DELETE", path, 0, session, 404);
		as_guest("GET", "/api/shopping-lists", 0, session, 403);
		as_guest("GET", "/api/time-report", 0, session, 200);
		as_guest("POST", "/api/time-entries/start", j_object(), session, 403);
		as_guest("POST", "/api/clients", obj("name", j_text("Blue")), session, 201);
		http("GET", "/api/projects", 0, headers, 403);
		patch("/api/users/2", obj("name", j_text("Rename only")));
		restart();
		expect(get("/api/users/2"), "permissions", j_get(custom, "permissions"));
		expect(http("GET", path, 0, headers, 200), "name", j_text("Plums"));
		let admin = patch("/api/users/2", obj("is_admin", j_boolean(1)));
		expect(admin, "access_profile", j_text("admin"));
		as_guest("GET", "/api/users", 0, session, 200);
		http("GET", "/api/users", 0, headers, 403);
		http("GET", "/api/receipts", 0, headers, 200);
		let demoted = patch("/api/users/2", obj("is_admin", j_boolean(0)));
		expect(demoted, "access_profile", j_text("guest"));
		as_guest("GET", "/api/users", 0, session, 403);
		http("GET", path, 0, headers, 404);
		set_rules("{}");
		as_guest("GET", "/api/todos", 0, session, 403);
		as_guest("GET", "/api/shopping-lists", 0, session, 403);
		expect(access_get("/api/auth/session", session), "user.permissions.time", j_text("none"));
		finish_case();
	}
	if begin_case("access / invalid changes to grants or list sharing roll back the entire account transaction") {
		setup();
		let bad = j_first(json("[null,1,[],\"admin\",{\"todos\":\"admin\"},{\"time\":\"edit\"},{\"spending\":\"view\"},{\"time:read_all\":\"view\"},{\"products\":\"own\"},{\"spending\":\"edit\"},{\"recipes\":true}]"));
		let fields = json("{\"name\":\"New\",\"username\":\"new\"}");
		while bad {
			api("POST", "/api/users", replace(fields, "permissions", bad), 400);
			bad = j_next(bad);
		}
		api("POST", "/api/users", replace(fields, "access_profile", j_text("admin")), 400);
		api("POST", "/api/users", merge(fields, json("{\"permissions\":{},\"access_profile\":\"guest\"}")), 400);
		let share = json("{\"type\":\"todo\",\"list_id\":1,\"role\":\"contributor\"}");
		api("POST", "/api/users", replace(fields, "shared_lists", two(share, share)), 409);
		api("POST", "/api/users", replace(fields, "shared_lists", one(replace(share, "list_id", j_number(9999)))), 403);
		count_is(get("/api/users"), 1);
		count_is(j_get(get("/api/todo-lists/1"), "members"), 1);
		let created = create("/api/users", replace(fields, "shared_lists", one(share)));
		let path = path_id("/api/users", created);
		api("PATCH", path, json("{\"name\":\"Changed\",\"is_admin\":true,\"permissions\":{\"users\":\"edit\"}}"), 400);
		has(get(path), json("{\"is_admin\":false,\"name\":\"New\",\"access_profile\":\"guest\"}"));
		finish_case();
	}
	return 1;
}

fn access_lists() {
	if begin_case("access / contributor toggles active tasks across REST and MCP but cannot edit titles, archive, restore, move or share") {
		setup();
		let fields = json("{\"name\":\"Guest\",\"username\":\"guest\",\"password\":\"example-password\"}");
		let share = json("{\"type\":\"todo\",\"list_id\":1,\"role\":\"contributor\"}");
		create("/api/users", add(fields, "shared_lists", one(share)));
		let session = login("guest", "example-password");
		let token = access(authorize("todos:read todos:write", session));
		let list = obj("list_id", j_number(1));
		expect(access_get("/api/todo-lists/1", session), "role", j_number(3));
		expect(mcp_with("get_todo_list", list, token), "role", j_text("contributor"));
		let task = create("/api/todos", obj("title", j_text("Milk")));
		let ref = obj("todo_id", j_get(task, "id"));
		let path = path_id("/api/todos", task);
		let done = obj("status", j_number(2));
		let title = obj("title", j_text("Change"));
		let result = as_guest("PATCH", path, done, session, 200);
		check(m_len(text_at(result, "completed_at")), "Completing a task must set completed_at");
		let open = add(merge(ref, 0), "changes", obj("status", j_text("open")));
		expect(mcp_with("update_todo", open, token), "status", j_text("open"));
		expect(get(path), "completed_at", j_nothing());
		as_guest("POST", "/api/todos", title, session, 403);
		as_guest("PUT", path, done, session, 403);
		as_guest("DELETE", path, 0, session, 403);
		as_guest("PATCH", path, merge(title, done), session, 403);
		as_guest("PATCH", path, obj("todo_list_id", j_number(1)), session, 403);
		as_guest("PATCH", path, obj("status", j_number(3)), session, 403);
		as_guest("PATCH", "/api/todo-lists/1", obj("name", j_text("Forbidden")), session, 403);
		as_guest("GET", "/api/todo-lists/1/members", 0, session, 403);
		rejected_with("update_todo", replace(open, "changes", obj("status", j_text("archived"))), token);
		rejected_with("update_todo", replace(open, "changes", json("{\"status\":\"done\",\"completed_at\":null}")), token);
		rejected_with("delete_todo", ref, token);
		patch(path, obj("status", j_number(3)));
		as_guest("PATCH", path, done, session, 403);
		rejected_with("update_todo", open, token);
		has(get(path), json("{\"title\":\"Milk\",\"status\":3}"));
		patch("/api/todo-lists/1/members/2", obj("role", j_number(2)));
		expect(mcp_with("get_todo_list", list, token), "role", j_text("editor"));
		mcp_with("update_todo", open, token);
		as_guest("PATCH", path, title, session, 200);
		as_guest("POST", "/api/todos", title, session, 201);
		as_guest("PATCH", "/api/todo-lists/1/members/1", obj("role", j_number(1)), session, 403);
		as_guest("DELETE", "/api/todo-lists/1", 0, session, 403);
		rejected_with("rename_todo_list", replace(list, "name", j_text("No")), token);
		patch("/api/todo-lists/1/members/2", obj("role", j_number(4)));
		expect(mcp_with("rename_todo_list", replace(list, "name", j_text("OK")), token), "name", j_text("OK"));
		set_rules("{\"todos\":\"view\"}");
		expect(access_get(path, session), "title", j_text("Change"));
		as_guest("PATCH", path, done, session, 403);
		as_guest("POST", "/api/todo-lists/1/members", j_object(), session, 403);
		forbidden(token, "update_todo", open, "todos:write");
		set_rules("{}");
		as_guest("GET", path, 0, session, 404);
		forbidden(token, "get_todo", ref, "todos:read");
		finish_case();
	}
	if begin_case("access / passkey invitation shares selected lists only when the inviting admin manages them") {
		setup();
		let managed = create("/api/shopping-lists", obj("name", j_text("Household")));
		let session = session_of(new_account("guest", "example-password", 0));
		let guest_admin = session_of(new_account("helper", "example-password", 1));
		let todo = json("{\"type\":\"todo\",\"list_id\":1,\"role\":\"editor\"}");
		let shopping = add(json("{\"type\":\"shopping\",\"role\":\"contributor\"}"), "list_id", j_get(managed, "id"));
		let shares = obj("shared_lists", two(todo, shopping));
		let path = "/api/users/2/invite";
		as_guest("POST", path, shares, guest_admin, 403);
		as_guest("POST", path, shares, session, 403);
		count_is(access_get("/api/todo-lists", session), 0);
		let invite = create(path, shares);
		check(m_len(text_at(invite, "url")), "Missing invite link");
		expect(access_get("/api/todo-lists/1", session), "role", j_number(2));
		expect(access_get(path_id("/api/shopping-lists", managed), session), "role", j_text("contributor"));
		as_guest("GET", "/api/shopping-lists/1", 0, session, 404);
		api("POST", path, shares, 409);
		finish_case();
	}
	if begin_case("access / shopping roles restrict live edits, soft removal and offline replay on the same connection") {
		setup();
		let session = session_of(new_account("other", "example-password", 0));
		let token = access(authorize("shopping_lists:read shopping_lists:write", session));
		let list = member_list("Shared", "contributor");
		let path = item_path(list);
		let members = indexed("/api/shopping-lists", list, "/members/2");
		let tick = obj("done", j_boolean(1));
		let restore = obj("removed", j_boolean(0));
		let rename = obj("name", j_text("Changed"));
		let entry = obj("item_id", j_get(list, "item_id"));
		device(2, session);
		let change = mark_done(list);
		expect(send_one(change), "result.done", j_boolean(1));
		expect(mcp_with("update_shopping_list_item", replace(entry, "changes", obj("done", j_boolean(0))), token), "done", j_boolean(0));
		as_guest("PATCH", path, tick, session, 200);
		as_guest("PATCH", path, merge(tick, rename), session, 403);
		as_guest("PATCH", path, restore, session, 403);
		as_guest("PUT", path, tick, session, 403);
		as_guest("DELETE", path, 0, session, 403);
		expect(send_one(op("DELETE", path, j_object())), "status", j_number(403));
		rejected_with("remove_shopping_list_item", entry, token);
		remove(path);
		as_guest("PATCH", path, tick, session, 403);
		rejected_with("update_shopping_list_item", replace(entry, "changes", tick), token);
		expect(send_one(mark_done(list)), "status", j_number(403));
		patch(members, obj("role", j_text("editor")));
		as_guest("PATCH", path, restore, session, 200);
		as_guest("PATCH", path, rename, session, 200);
		as_guest("PATCH", path_id("/api/shopping-lists", list), rename, session, 403);
		as_guest("PATCH", members, obj("role", j_text("manager")), session, 403);
		patch(members, obj("role", j_text("manager")));
		as_guest("PATCH", path_id("/api/shopping-lists", list), rename, session, 200);
		let before = snapshot(session);
		set_rules("{\"shopping_lists\":\"view\"}");
		let reduced = snapshot(session);
		different(j_get(before, "access_revision"), j_get(reduced, "access_revision"));
		expect(reduced, "permissions.shopping_lists", j_text("view"));
		expect(reduced, "lists.0.role", j_text("manager"));
		expect(send_one(change), "status", j_number(403));
		expect(send_one(mark_done(list)), "status", j_number(403));
		forbidden(token, "update_shopping_list_item", replace(entry, "changes", tick), "shopping_lists:write");
		set_rules("{}");
		count_is(j_get(snapshot(session), "items"), 0);
		count_is(j_get(snapshot(session), "lists"), 0);
		patch("/api/users/2", obj("access_profile", j_text("guest")));
		remove(members);
		expect(send_one(change), "status", j_number(404));
		rejected_with("get_shopping_list_item", entry, token);
		finish_case();
	}
	return 1;
}

fn access_modules() {
	if begin_case("access / custom permissions hide linked records, filters and saved shopping responses without modifying stored links") {
		setup();
		let session = other_member();
		let list = member_list("Grocery", "editor");
		let path = item_path(list);
		let product = create("/api/products", json("{\"is_perishable\":false,\"name\":\"Private product\",\"category\":\"Produce\"}"));
		patch(path, obj("product_id", j_get(product, "id")));
		let token = access(authorize("shopping_lists:read shopping_lists:write products:read", session));
		let entry = obj("item_id", j_get(list, "item_id"));
		device(2, session);
		let change = mark_done(list);
		expect(send_one(change), "result.product.name", j_text("Private product"));
		expect(mcp_with("get_shopping_list_item", entry, token), "product.name", j_text("Private product"));
		set_rules("{\"shopping_lists\":\"edit\"}");
		expect(access_get(path, session), "product_id", j_nothing());
		expect(access_get(path, session), "product", 0);
		expect(mcp_with("get_shopping_list_item", entry, token), "product", 0);
		expect(send_one(change), "result.product", j_nothing());
		expect(send_one(change), "result.product_id", j_nothing());
		expect(snapshot(session), "items.0.product_id", j_nothing());
		as_guest("GET", "/api/shopping-list-items?product_id=1", 0, session, 400);
		as_guest("GET", "/api/shopping-list-items?sort=product_id", 0, session, 400);
		as_guest("PATCH", path, obj("product_id", j_nothing()), session, 403);
		as_guest("PATCH", path, obj("product_id", j_number(9999)), session, 403);
		as_guest("PATCH", path, obj("done", j_boolean(0)), session, 200);
		as_guest("PUT", path, json("{\"name\":\"Edited\",\"unit\":\"pcs\",\"quantity\":2,\"done\":false}"), session, 200);
		expect(get(path), "product_id", j_get(product, "id"));
		finish_case();
	}
	if begin_case("access / project merges cannot move someone else's time or pins and cross-module deletes are atomic") {
		setup();
		let session = other_member();
		let client = created_id("clients", obj("name", j_text("Hidden")));
		let project = created_id("projects", pair("name", j_text("From"), "client_id", client));
		let target = created_id("projects", pair("name", j_text("To"), "client_id", client));
		let own = add_meeting("Personal", 2, project, session);
		let admin = add_meeting("Admin", 3, project, cookie);
		let merge_path = "/api/projects/2/merge";
		let body = obj("source_id", project);
		as_guest("POST", merge_path, body, session, 403);
		expect(get(path_id("/api/time-entries", own)), "project_id", project);
		expect(get(path_id("/api/time-entries", admin)), "project_id", project);
		remove(path_id("/api/time-entries", admin));
		let pin = pair("project_id", project, "description", j_text("Admin only"));
		api("PUT", "/api/time-quick-actions", pin, 204);
		as_guest("POST", merge_path, body, session, 403);
		expect(get(path_id("/api/time-entries", own)), "project_id", project);
		api("DELETE", "/api/time-quick-actions", pin, 204);
		set_rules("{\"projects\":\"edit\"}");
		as_guest("POST", merge_path, body, session, 403);
		as_guest("POST", "/api/projects", pair("name", j_text("Test"), "client_id", client), session, 403);
		set_rules("{\"clients\":\"edit\"}");
		as_guest("DELETE", "/api/clients/1", 0, session, 403);
		expect(get("/api/projects/1"), "client_id", client);
		expect(get("/api/clients/1"), "name", j_text("Hidden"));
		set_rules("{\"time\":\"edit\",\"projects\":\"edit\"}");
		let moved = as_guest("POST", merge_path, body, session, 200);
		expect(moved, "source.client_id", j_nothing());
		expect(moved, "target.client_id", j_nothing());
		expect(get("/api/projects/2"), "client_id", client);
		expect(get(path_id("/api/time-entries", own)), "project_id", target);
		finish_case();
	}
	if begin_case("access / personal time reports, timers, quick actions and offline history omit hidden projects and clients") {
		setup();
		let session = other_member();
		let client = created_id("clients", obj("name", j_text("Unauthorised customer")));
		let project = created_id("projects", pair("name", j_text("Secret"), "client_id", client));
		let entry = add_meeting("Personal", 2, project, session);
		let running = as_guest("POST", "/api/time-entries/start", obj("project_id", project), session, 201);
		let token = access(authorize("time:read time:write projects:read clients:read", session));
		let path = path_id("/api/time-entries", entry);
		let report = "/api/time-report?range=all";
		set_rules("{\"time\":\"edit\",\"projects\":\"view\"}");
		expect(access_get(path, session), "project.client", 0);
		expect(access_get(path, session), "project.client_id", j_nothing());
		expect(access_get(report, session), "project_totals.0.client_name", j_nothing());
		expect(access_get("/api/time-entries?view=timer-options", session), "projects.0.client", j_nothing());
		expect(access_get("/api/time-entries?view=timer-options&projects_only=1&q=customer", session), "projects", j_array());
		expect(snapshot(session), "projects.0.client_id", j_nothing());
		expect(mcp_with("get_project", obj("project_id", project), token), "client_id", j_nothing());
		set_rules("{\"time\":\"view\"}");
		expect(access_get(path, session), "project", 0);
		expect(access_get(report, session), "project_totals.0.project_id", j_nothing());
		expect(access_get("/api/time-entries?view=timer", session), "quick_actions", j_array());
		as_guest("GET", "/api/time-entries?view=timer-options", 0, session, 403);
		let timed = mcp_with("get_time_report", obj("range", j_text("all")), token);
		expect(timed, "project_totals.0.project_id", j_nothing());
		expect(mcp_with("get_running_timer", j_object(), token), "running.project_id", j_nothing());
		let saved = snapshot(session);
		count_is(j_get(saved, "entries"), 2);
		expect(saved, "entries.0.project_id", j_nothing());
		expect(saved, "projects", j_array());
		expect(saved, "clients", j_array());
		set_rules("{}");
		expect(access_get("/api/offline/snapshot?entries=1,2", session), "entries", j_array());
		as_guest("POST", indexed("/api/time-entries", running, "/stop"), j_object(), session, 403);
		forbidden(token, "get_running_timer", j_object(), "time:read");
		finish_case();
	}
	if begin_case("access / locations can be own only, shared read only, shared with own writes, or disabled") {
		setup();
		let session = session_of(account_with_profile("other", "example-password", 0, "member"));
		let point = json("{\"name\":\"House\",\"latitude\":60,\"longitude\":24}");
		let first = create("/api/locations", point);
		let second = as_guest("POST", "/api/locations", point, session, 201);
		let path = path_id("/api/location-points", first);
		as_guest("GET", path, 0, session, 404);
		check_ids(access_get("/api/locations", session), one(j_get(second, "id")));
		let track = create("/api/tracks", obj("name", j_text("Private")));
		as_guest("GET", path_id("/api/tracks", track), 0, session, 404);
		count_is(access_get("/api/tracks", session), 0);
		let linked = merge(point, pair("track_id", j_get(track, "id"), "sequence", j_number(0)));
		as_guest("POST", "/api/locations", linked, session, 404);
		let own_path = path_id("/api/locations", second);
		patch(own_path, linked);
		as_guest("GET", own_path, 0, session, 404);
		count_is(access_get("/api/locations?track_id=1", session), 0);
		set_rules("{\"locations\":\"view\"}");
		count_is(access_get("/api/location-points", session), 2);
		expect(access_get(own_path, session), "track.name", j_text("Private"));
		as_guest("PATCH", own_path, point, session, 403);
		set_rules("{\"locations\":\"edit\"}");
		count_is(access_get("/api/tracks", session), 1);
		as_guest("POST", "/api/locations", linked, session, 403);
		as_guest("DELETE", path, 0, session, 403);
		as_guest("DELETE", own_path, 0, session, 403);
		patch(own_path, obj("track_id", j_nothing()));
		as_guest("DELETE", own_path, 0, session, 204);
		set_rules("{}");
		as_guest("GET", "/api/locations", 0, session, 403);
		finish_case();
	}
	return 1;
}

fn access_grants() {
	if begin_case("access / existing OAuth tokens, pending consent, connection edits and refresh obey the current account") {
		setup();
		let session = other_member();
		let granted = authorize("receipts:read receipts:write products:read products:write todos:read", session);
		let token = access(granted);
		let pending = pending_auth("receipts:write", session);
		let upload = prepare_image(token);
		let input = receipt_input(new_key());
		let receipt = mcp_with("create_receipt", input, token);
		let args = obj("receipt_id", j_get(receipt, "id"));
		expect(receipt, "receipt_items.0.product.name", j_text("Milk"));
		set_rules("{\"receipts\":\"edit\",\"todos\":\"view\"}");
		expect(mcp_with("get_receipt", args, token), "receipt_items.0.product", 0);
		expect(mcp_with("create_receipt", input, token), "receipt_items.0.product", j_nothing());
		forbidden(token, "search_products", j_object(), "products:read");
		rejected_with("create_receipt", receipt_input(new_key()), token);
		count_is(get("/api/receipts"), 1);
		create("/api/groups", obj("name", j_text("Personal receipts")));
		set_rules("{\"products\":\"view\"}");
		rejected_with("list_receipt_groups", j_object(), token);
		count_is(j_get(mcp_with("search_products", j_object(), token), "products"), 1);
		set_rules("{\"todos\":\"view\"}");
		require_status(approve(pending), 400);
		put_image(upload, favicon(), 401);
		forbidden(token, "get_receipt", args, "receipts:read");
		forbidden(token, "create_receipt", input, "receipts:write");
		let existing = j_first(grants(session));
		expect(existing, "scope", j_text("todos:read"));
		scope_change(existing, "receipts:read", session, 400);
		scope_change(existing, "todos:write", session, 400);
		expect(mcp_with("get_account", j_object(), token), "scopes", one(j_text("todos:read")));
		let request = refresh_fields(granted);
		require_status(token_form(replace(request, "scope", j_text("receipts:read"))), 400);
		let refreshed = require_status(token_form(request), 200);
		expect(refreshed, "scope", j_text("todos:read"));
		forbidden(access(refreshed), "list_receipts", j_object(), "receipts:read");
		let prompt = pending_auth("receipts:read todos:read todos:write", session);
		expect(prompt, "scope", j_text("todos:read"));
		require_status(post_approval(j_get(prompt, "approval"), session, "todos:write"), 400);
		finish_case();
	}
	if begin_case("access / linked inventory, receipts, totals and statistics require the underlying permissions") {
		setup();
		let session = other_member();
		let admin = access(authorize(receipt_scopes(), cookie));
		let receipt = mcp_with("create_receipt", receipt_input(new_key()), admin);
		let row = json("{\"name\":\"Milk\",\"quantity\":2,\"unit\":\"pcs\"}");
		add(row, "receipt_item_id", at(receipt, "receipt_items.0.id"));
		let stock = create("/api/inventory-items", row);
		let path = path_id("/api/inventory-items", stock);
		set_rules("{\"inventory\":\"edit\"}");
		let reduced = access_get(path, session);
		expect(reduced, "receipt_item_id", j_nothing());
		expect(reduced, "receipt_item", 0);
		as_guest("PATCH", path, obj("receipt_item_id", j_nothing()), session, 403);
		let empty = replace(row, "receipt_item_id", j_nothing());
		as_guest("POST", "/api/inventory-items", empty, session, 201);
		as_guest("POST", "/api/inventory-items", row, session, 403);
		set_rules("{\"receipts\":\"edit\"}");
		as_guest("GET", "/api/spending", 0, session, 403);
		as_guest("GET", "/api/receipts?view=totals", 0, session, 403);
		as_guest("DELETE", path_id("/api/receipts", receipt), 0, session, 403);
		expect(get(path), "receipt_item_id", at(receipt, "receipt_items.0.id"));
		set_rules("{\"receipts\":\"view\",\"spending\":\"view\"}");
		let report = access_get("/api/spending?range=all&to=2026-10-01T12:00:00Z", session);
		expect(report, "categories.0.items.0.product_id", j_nothing());
		expect(report, "categories.0.items.0.product_name", j_nothing());
		as_guest("GET", "/api/product-stats", 0, session, 403);
		set_rules("{\"receipts\":\"view\",\"spending\":\"view\",\"products\":\"view\"}");
		as_guest("GET", "/api/product-stats", 0, session, 403);
		patch("/api/users/2", obj("access_profile", j_text("member")));
		as_guest("GET", "/api/product-stats", 0, session, 200);
		finish_case();
	}
	if begin_case("access / SQLite upgrades preserve existing grants and list management once, including through a cold backup") {
		seed_user(1);
		sql(h_cat3(
			"INSERT INTO users (name,username,password_hash,is_admin,created_at,updated_at) VALUES ('Other','other','",
			fixture_hash(), "',0,'2026-01-02T00:00:00.000Z','2026-01-02T00:00:00.000Z');"
		));
		sql("INSERT INTO shopping_list_members(shopping_list_id,user_id,role,created_at) VALUES (1,2,'editor','2026-01-02T00:00:00.000Z');");
		sql("INSERT INTO todo_list_members(todo_list_id,user_id,role,created_at) VALUES (1,2,2,'2026-01-02T00:00:00.000Z');");
		launch_fixture(0);
		let session = login("other", "test-password");
		expect(get("/api/users/2"), "access_profile", j_text("legacy"));
		as_guest("POST", "/api/clients", obj("name", j_text("Preserved")), session, 201);
		expect(access_get("/api/shopping-lists/1", session), "role", j_text("manager"));
		expect(access_get("/api/todo-lists/1", session), "role", j_number(4));
		patch("/api/todo-lists/1/members/2", obj("role", j_number(2)));
		patch("/api/shopping-lists/1/members/2", obj("role", j_text("editor")));
		let changes = set_rules("{\"todos\":\"edit\",\"shopping_lists\":\"edit\",\"clients\":\"view\"}");
		let saved = temp("grants-backup.flexdb");
		stop_server();
		backup(db_file, saved, 0);
		launch(saved, 0, port);
		expect(get("/api/users/2"), "permissions", j_get(changes, "permissions"));
		expect(access_get("/api/shopping-lists/1", session), "role", j_text("editor"));
		expect(access_get("/api/todo-lists/1", session), "role", j_number(2));
		as_guest("GET", "/api/todo-lists/1/members", 0, session, 403);
		as_guest("POST", "/api/clients", obj("name", j_text("No")), session, 403);
		as_guest("GET", "/api/projects", 0, session, 403);
		finish_case();
	}
	return 1;
}

fn run_access() {
	access_accounts();
	access_lists();
	access_modules();
	access_grants();
	return 1;
}
