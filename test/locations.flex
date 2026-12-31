import "support/server.flex";

fn run_locations() {
	if begin_case("locations / locations preserve coordinates, notes and creator through CRUD") {
		seeded(0);
		let point = json("{\"name\":\"  Harbour  \",\"notes\":\"Boat landing\",\"latitude\":60.16,\"longitude\":24.95}");
		let session = get("/api/auth/session");
		let created = create("/api/locations", point);
		has(
			created,
			replace(
				replace(replace(point, "name", j_text("Harbour")), "added_by", at(session, "user.id")),
				"added_by_user", pair("id", at(session, "user.id"), "name", at(session, "user.name"))
			)
		);
		let path = path_id("/api/locations", created);
		equal(get("/api/locations"), one(created));
		equal(get(path), created);
		let patched = patch(path, json("{\"notes\":null,\"longitude\":-180}"));
		let expected = json("{\"name\":\"Harbour\",\"latitude\":60.16,\"longitude\":-180,\"notes\":null}");
		add(expected, "added_by", j_get(created, "added_by"));
		add(expected, "created_at", j_get(created, "created_at"));
		has(patched, expected);
		let replaced = api("PUT", path, json("{\"name\":\"North pole\",\"latitude\":90,\"longitude\":180}"), 200);
		expect(replaced, "notes", j_nothing());
		remove(path);
		api("GET", path, 0, 404);
		finish_case();
	}
	if begin_case("locations / locations reject invalid coordinates and caller-supplied attribution") {
		seeded(0);
		let point = json("{\"name\":\"  Harbour  \",\"notes\":\"Boat landing\",\"latitude\":60.16,\"longitude\":24.95}");
		let changes = j_first(json(h_cat(
			"[{\"latitude\":90.001},{\"latitude\":-90.001},{\"longitude\":180.001},{\"longitude\":-180.001},",
			"{\"latitude\":\"60\"},{\"longitude\":null},{\"name\":\" \\n \"},{\"added_by\":1}]"
		)));
		while changes {
			api("POST", "/api/locations", merge(point, changes), 400);
			changes = j_next(changes);
		}
		api("POST", "/api/locations", obj("name", j_text("Missing coordinates")), 400);
		let created = create("/api/locations", json("{\"name\":\"Origin\",\"latitude\":0,\"longitude\":0}"));
		let body = j_first(json("[{},{\"latitude\":91},{\"added_by\":2}]"));
		while body {
			api("PATCH", path_id("/api/locations", created), body, 400);
			body = j_next(body);
		}
		expect(get(path_id("/api/locations", created)), "latitude", j_number(0));
		finish_case();
	}
	if begin_case("locations / location reads require login and writes require the creator or admin") {
		seeded(0);
		let point = json("{\"name\":\"  Harbour  \",\"notes\":\"Boat landing\",\"latitude\":60.16,\"longitude\":24.95}");
		http("GET", "/api/locations", 0, obj("cookie", j_text("")), 401);
		http("POST", "/api/locations", point, obj("cookie", j_text("")), 401);
		let created = create("/api/locations", point);
		let path = path_id("/api/locations", created);
		create("/api/users", json("{\"name\":\"Other\",\"username\":\"other\",\"password\":\"password\",\"access_profile\":\"legacy\"}"));
		let login = request("POST", "/api/auth/login", json("{\"username\":\"other\",\"password\":\"password\"}"), 0);
		require_status(login, 200);
		let set_cookie = j_get(login, "cookie");
		let headers = obj("cookie", set_cookie);
		http("GET", path, 0, headers, 200);
		http("PATCH", path, point, headers, 403);
		http("PUT", path, point, headers, 403);
		http("DELETE", path, 0, headers, 403);
		let own = http("POST", "/api/locations", point, headers, 201);
		different(j_get(own, "added_by"), j_get(created, "added_by"));
		http("PATCH", path_id("/api/locations", own), obj("notes", j_text("Own edit")), headers, 200);
		patch(path_id("/api/locations", own), obj("notes", j_text("Admin edit")));
		http("DELETE", path_id("/api/locations", own), 0, headers, 204);
		finish_case();
	}
	return 0;
}
