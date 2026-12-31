import "support/server.flex";

fn run_tracks() {
	if begin_case("tracks / location points support standalone places and ordered annotated tracks") {
		seeded(0);
		let place = create("/api/location-points", json("{\"latitude\":60,\"longitude\":24,\"notes\":\"Standalone\"}"));
		expect(place, "name", j_nothing());
		expect(place, "track_id", j_nothing());
		let track = create("/api/tracks", json("{\"name\":\"  Walk  \",\"activity_type\":\"walking\",\"notes\":\"Morning route\"}"));
		expect(track, "name", j_text("Walk"));
		expect(track, "added_by", j_get(place, "added_by"));
		let points = j_array();
		let sequence = j_first(json("[2,0,1]"));
		while sequence {
			let fields = json("{\"longitude\":24,\"recorded_at\":\"2026-10-03T12:00:00Z\",\"altitude\":-2,\"accuracy\":5}");
			add(fields, "latitude", json(m_cat("60.0", as_text(sequence))));
			add(fields, "track_id", j_get(track, "id"));
			add(fields, "sequence", sequence);
			add(fields, "notes", j_text(m_cat("Stop ", as_text(sequence))));
			add(points, 0, create("/api/location-points", fields));
			sequence = j_next(sequence);
		}
		let details = get(path_id("/api/tracks", track));
		equal(project_values(j_get(details, "points"), "sequence"), json("[0,1,2]"));
		equal(project_values(j_get(details, "points"), "notes"), json("[\"Stop 0\",\"Stop 1\",\"Stop 2\"]"));
		expect(details, "_count.points", j_number(3));
		let places = get("/api/location-points?kind=places");
		equal(project_values(places, "id"), one(j_get(place, "id")));
		let linked = get("/api/location-points?kind=tracks");
		equal(project_values(linked, "sequence"), json("[0,1,2]"));
		count_is(get("/api/location-points?kind=all"), 4);
		count_is(get(m_cat("/api/location-points?track_id=", ref_id(track))), 3);
		patch(path_id("/api/location-points", item(points, 0)), obj("notes", j_text("Scenic stop")));
		patch(path_id("/api/location-points", item(points, 0)), obj("track_id", j_nothing()));
		count_is(get("/api/location-points?kind=places"), 2);
		patch(path_id("/api/tracks", track), obj("name", j_text("Afternoon walk")));
		remove(path_id("/api/tracks", track));
		count_is(get("/api/location-points?kind=places"), 4);
		count_is(get("/api/location-points?kind=tracks"), 0);
		finish_case();
	}
	if begin_case("tracks / track metadata and filters reject invalid input and preserve sequence uniqueness") {
		seeded(0);
		let track = create("/api/tracks", obj("name", j_text("Route")));
		let point_data = add(json("{\"latitude\":0,\"longitude\":0,\"sequence\":0}"), "track_id", j_get(track, "id"));
		let extra = j_first(json(h_cat(
			"[{\"sequence\":null},{\"sequence\":-1},{\"sequence\":0.5},{\"accuracy\":-1},{\"accuracy\":\"5\"},",
			"{\"altitude\":\"10\"},{\"recorded_at\":\"not a date\"},{\"track_id\":\"1\"}]"
		)));
		while extra {
			api("POST", "/api/location-points", merge(point_data, extra), 400);
			extra = j_next(extra);
		}
		api("POST", "/api/location-points", replace(point_data, "track_id", j_number(99999)), 404);
		let first = create("/api/location-points", point_data);
		api("POST", "/api/location-points", point_data, 409);
		api("PATCH", path_id("/api/location-points", first), obj("sequence", j_nothing()), 400);
		let standalone = create("/api/location-points", json("{\"latitude\":0,\"longitude\":0}"));
		api("PATCH", path_id("/api/location-points", standalone), obj("track_id", j_get(track, "id")), 400);
		patch(path_id("/api/location-points", standalone), pair("track_id", j_get(track, "id"), "sequence", j_number(1)));
		api("PATCH", path_id("/api/location-points", standalone), obj("sequence", j_number(0)), 409);
		let query = j_first(json("[\"kind=nope\",\"track_id=1abc\",\"track_id=\",\"kind=places&track_id=1\",\"unknown=yes\"]"));
		while query {
			api("GET", m_cat("/api/location-points?", as_text(query)), 0, 400);
			query = j_next(query);
		}
		let body = j_first(json("[{\"name\":\" \"},{\"name\":\"Route\",\"added_by\":2}]"));
		while body {
			api("POST", "/api/tracks", body, 400);
			body = j_next(body);
		}
		api("PATCH", path_id("/api/tracks", track), j_object(), 400);
		finish_case();
	}
	if begin_case("tracks / users cannot append to or detach points from another user's track") {
		seeded(0);
		let track = create("/api/tracks", obj("name", j_text("Admin route")));
		create("/api/users", json("{\"name\":\"Other\",\"username\":\"other\",\"password\":\"password\",\"access_profile\":\"legacy\"}"));
		let login = request("POST", "/api/auth/login", json("{\"username\":\"other\",\"password\":\"password\"}"), 0);
		require_status(login, 200);
		let headers = obj("cookie", j_get(login, "cookie"));
		http("GET", "/api/tracks", 0, obj("cookie", j_text("")), 401);
		let path = path_id("/api/tracks", track);
		let point = obj("name", j_text("Changed"));
		http("PATCH", path, point, headers, 403);
		http("PUT", path, point, headers, 403);
		http("DELETE", path, 0, headers, 403);
		http(
			"POST", "/api/location-points",
			add(json("{\"latitude\":0,\"longitude\":0,\"sequence\":0}"), "track_id", j_get(track, "id")),
			headers, 403
		);
		let own = http("POST", "/api/location-points", json("{\"latitude\":0,\"longitude\":0}"), headers, 201);
		patch(path_id("/api/location-points", own), pair("track_id", j_get(track, "id"), "sequence", j_number(0)));
		http("PATCH", path_id("/api/location-points", own), obj("track_id", j_nothing()), headers, 403);
		http("DELETE", path_id("/api/location-points", own), 0, headers, 403);
		let own_track = http("POST", "/api/tracks", obj("name", j_text("Own route")), headers, 201);
		http(
			"POST", "/api/location-points",
			add(json("{\"latitude\":0,\"longitude\":0,\"sequence\":0}"), "track_id", j_get(own_track, "id")),
			headers, 201
		);
		finish_case();
	}
	return 0;
}
