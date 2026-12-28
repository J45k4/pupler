import "support/device.flex";

fn report_entry_data(id, from, to) {
	let row = json("{\"user_id\":1,\"project_id\":1}");
	add(row, "id", j_number(id));
	add(row, "started_at", j_text(dt_iso(from)));
	return add(row, "ended_at", j_text(dt_iso(to)));
}
fn report(data, bounds, now) { return js("deviceReport", three(data, bounds, j_number(now))); }
fn check_period(date, monthly, count, from, to) {
	let bounds = js("calendarBounds", two(j_text(date), j_boolean(monthly)));
	count_is(bounds, count);
	equal(item(bounds, 0), j_number(dt_instant(from)));
	return equal(last(bounds), j_number(dt_instant(to)));
}
fn selected_range(a, b, start, end) {
	let args = four(j_number(a), j_number(b), j_number(start), j_number(end));
	return js("selectedRange", args);
}
fn clock_change(from, to, hours) {
	let a = dt_instant(from);
	let b = dt_instant(to);
	let minute = 60000;
	check(b - a == hours * 60 * minute, "Unexpected day length");
	equal(selected_range(a, b, b + minute, a - minute), two(j_number(a), j_number(b)));
	equal(selected_range(a, b, a + 241 * minute, a + 178 * minute), two(j_number(a + 180 * minute), j_number(a + 240 * minute)));
	return equal(selected_range(a, b, b, b), two(j_number(b - 15 * minute), j_number(b)));
}
fn time_row(project, start, end) {
	let row = pair("user_id", j_number(1), "project_id", j_number(project));
	add(row, "started_at", j_text(start));
	return create("/api/time-entries", add(row, "ended_at", j_text(end)));
}
fn daily_path(bounds) {
	return h_cat("/api/time-report?view=days&boundaries=", enc_url_component(j_encode(bounds)));
}
fn saved_until(timestamp) {
	let saved = model_state();
	j_put(j_get(saved, "snapshot"), "incomplete_before", j_text(timestamp));
	return load_state(saved);
}
fn lane(start, end, lane, count) {
	let row = pair("start", j_number(start), "end", j_number(end));
	add(row, "lane", j_number(lane));
	return add(row, "count", j_number(count));
}

fn run_device_reports() {
	if begin_case("native / offline report totals preserve a split across a day boundary down to the millisecond") {
		let from = dt_instant("2026-03-16T23:59:55.904Z");
		let midnight = from + 4096;
		let to = midnight + 3968;
		let bounds = three(j_number(from), j_number(midnight), j_number(to));
		let data = json(h_cat(
			"{\"user\":{\"id\":1},\"projects\":[{\"id\":1,\"name\":\"Test\",\"client_id\":1}],\"clients\":[{\"id\":1,",
			"\"name\":\"Client\"}],\"incomplete_before\":null}"
		));
		let original = report(replace(data, "entries", one(report_entry_data(1, from, to))), bounds, to);
		let parts = two(report_entry_data(1, from, midnight), report_entry_data(2, midnight, to));
		let split = report(replace(data, "entries", parts), bounds, to);
		expect(split, "total", j_get(original, "total"));
		expect(split, "total", json("8.064"));
		expect(split, "projects.0.seconds", json("8.064"));
		expect(split, "clients.0.seconds", json("8.064"));
		equal(project_values(j_get(split, "days"), "seconds"), json("[4.096,3.968]"));
		finish_device();
	}
	if begin_case("native / device report boundaries start on Monday and include leap days and year changes") {
		check_period("2027-01-03T10:00:00", 0, 8, "2026-12-28T00:00:00Z", "2027-01-04T00:00:00Z");
		check_period("2028-02-21T00:00:00", 1, 30, "2028-02-01T00:00:00Z", "2028-03-01T00:00:00Z");
		check_period("0004-02-19T12:00:00", 1, 30, "0004-02-01T00:00:00Z", "0004-03-01T00:00:00Z");
		check_period("1969-12-31T12:00:00", 0, 8, "1969-12-29T00:00:00Z", "1970-01-05T00:00:00Z");
		finish_device();
	}
	if begin_case("native / calendar ranges preserve distinct instants through both Helsinki clock changes") {
		clock_change("2026-03-29T00:00:00+02:00", "2026-03-30T00:00:00+03:00", 23);
		clock_change("2026-10-25T00:00:00+03:00", "2026-10-26T00:00:00+02:00", 25);
		finish_device();
	}
	if begin_case("native / overlapping calendar intervals reuse released lanes and reset after a gap") {
		let intervals = json("[{\"start\":5,\"end\":15},{\"start\":20,\"end\":21},{\"start\":0,\"end\":10},{\"start\":10,\"end\":16}]");
		let expected = four(lane(0, 10, 0, 2), lane(5, 15, 1, 2), lane(10, 16, 0, 2), lane(20, 21, 0, 1));
		equal(js("calendarLanes", one(intervals)), expected);
		finish_device();
	}
	if begin_case("native / time reports clip once per entry, group projects, and respect users and clock changes") {
		setup();
		let other = other_member();
		let client = create("/api/clients", obj("name", j_text("Team")));
		let names = j_first(j_split("Alpha Beta", 32));
		while names {
			create("/api/projects", pair("name", names, "client_id", j_get(client, "id")));
			names = j_next(names);
		}
		time_row(1, "2026-10-24T20:00:00Z", "2026-10-25T02:00:00Z");
		time_row(2, "2026-10-25T19:00:00Z", "2026-10-25T22:30:00Z");
		time_row(1, "2026-10-25T22:30:00Z", "2026-10-26T01:00:00Z");
		let boundaries = json("[\"2026-10-25T00:00:00+03:00\",\"2026-10-26T00:00:00+02:00\",\"2026-10-27T00:00:00+02:00\"]");
		let path = daily_path(boundaries);
		let days = get(path);
		expect(days, "0.total_seconds", j_number(8 * 3600));
		matches(days, "0.client_totals", json("[{\"client_id\":1,\"total_seconds\":28800,\"project_count\":2,\"entry_count\":2}]"));
		equal(project_values(at(days, "0.project_totals"), "total_seconds"), json("[18000,10800]"));
		expect(days, "1.total_seconds", j_number(3 * 3600));
		let bounds = j_array();
		let date = j_first(boundaries);
		while date { add(bounds, 0, j_number(dt_instant(as_text(date)))); date = j_next(date); }
		let end = as_int(last(bounds));
		let saved = init_model(snapshot(cookie));
		expect(saved, "snapshot.incomplete_before", j_nothing());
		let local = report(view(), bounds, end);
		expect(local, "complete", j_boolean(1));
		equal(project_values(j_get(local, "days"), "seconds"), project_values(days, "total_seconds"));
		expect(local, "total", j_number(11 * 3600));
		expect(local, "clients", json("[{\"name\":\"Team\",\"id\":1,\"seconds\":39600,\"count\":3}]"));
		enqueue("/api/time-entries/1", "PATCH", obj("ended_at", j_text("2026-10-25T01:00:00Z")));
		enqueue("/api/time-entries/3", "DELETE", j_object());
		timed("/api/time-entries/start", obj("project_id", j_number(1)), "2026-10-26T01:30:00Z");
		let changed = report(view(), bounds, dt_instant("2026-10-26T02:00:00Z"));
		expect(changed, "total", j_number(8 * 3600));
		equal(project_values(j_get(changed, "days"), "seconds"), json("[25200,3600]"));
		expect(
			changed, "projects",
			json("[{\"name\":\"Alpha\",\"id\":1,\"seconds\":16200,\"count\":2},{\"name\":\"Beta\",\"id\":2,\"seconds\":12600,\"count\":1}]")
		);
		saved_until("2026-10-24T21:00:00Z");
		expect(report(view(), bounds, end), "complete", j_boolean(1));
		saved_until("2026-10-24T21:00:01Z");
		expect(report(view(), bounds, end), "complete", j_boolean(0));
		load_state(replace(model_state(), "queue", j_array()));
		expect(report(view(), bounds, end), "total", j_number(11 * 3600));
		expect(get("/api/time-report?range=all"), "total_seconds", j_number(12 * 3600));
		expect(http("GET", "/api/time-report?range=all", 0, cookie_header(other), 200), "total_seconds", j_number(0));
		http("GET", m_cat(path, "&user_id=1"), 0, cookie_header(other), 403);
		api("GET", daily_path(two(item(boundaries, 0), item(boundaries, 2))), 0, 400);
		api("GET", m_cat("/api/time-report?range=all&from=", as_text(item(boundaries, 0))), 0, 400);
		finish_device();
	}
	return 0;
}
