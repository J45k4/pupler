import "support/device.flex";

global policy_calls = 0;
global policy_answers = 0;

fn book_model() {
	let data = json("{\"account\":\"A\",\"user\":{\"id\":5},\"books\":[],\"notes\":[],\"drafts\":[],\"audit\":[]}");
	return js("init", two(data, j_text("books")));
}
fn accepted(change, result) {
	return add(pair("id", j_get(change, "id"), "status", j_number(200)), "result", result);
}
fn edit_revision(path, version, base, sent) {
	let command = enqueue(path, "PATCH", j_object());
	let saved = model_state();
	let pending = last(j_get(saved, "queue"));
	j_put(pending, "expected_updated_at", j_text(version));
	j_put(pending, "base_operation_id", j_reference(base));
	if sent {
		let op = pair("id", j_get(command, "id"), "expected_updated_at", j_text(version));
		add(pending, "attempt", obj("operations", one(op)));
	}
	load_state(saved);
	return command;
}

// Keep the expected decisions independent of the shared implementation.
// Group calls by mask to make any mismatch reproducible.
fn decision(name, args, expected) {
	add(policy_calls, 0, extend_array(one(j_text(name)), args));
	return add(policy_answers, 0, j_number(expected));
}
fn flag_table(mask) {
	policy_calls = j_array();
	policy_answers = j_array();
	let a = !!(mask & 1);
	let b = !!(mask & 2);
	let c = !!(mask & 4);
	let d = !!(mask & 8);
	let e = !!(mask & 16);
	let x = j_boolean(a);
	let y = j_boolean(b);
	let z = j_boolean(c);
	let w = j_boolean(d);
	let mode = -1;
	while mode <= 4 {
		decision("accept", two(j_number(mode), x), mode == 2 || mode == 3 || (a && mode == 1));
		decision("visible", four(j_number(mode), y, z, w), (mode == 1 || mode == 3) && !b && !c && !d);
		mode = mode + 1;
	}
	decision("ready", three(x, y, z), !a && !b && !c);
	decision("identity", four(x, y, z, w), a && b && c && d);
	let action = 0;
	if a && b { action = 2; } else if a { action = c; }
	decision("attempt", three(x, y, z), action);
	decision("refresh", four(x, y, z, j_number(d)), a && b && c && !d);
	let phase = -1;
	while phase <= 2 {
		decision("release", three(j_number(phase), x, y), phase == 0 || (phase == 1 && a && b));
		phase = phase + 1;
	}
	decision("link", three(x, y, z), !a && b && c);
	let targets = j_first(json("[-1,0,1,9007199254740991]"));
	while targets {
		let changed = j_number(2);
		if e { changed = targets; }
		let args = add(add(four(x, y, z, targets), 0, changed), 0, w);
		decision("rebase", args, !a && b && !c && as_int(targets) > 0 && e && d);
		targets = j_next(targets);
	}
	let codes = j_first(json("[200,201,400,409,500,503]"));
	while codes {
		let result = 0;
		if a && b && c && as_int(codes) < 500 {
			result = -1;
			if as_int(codes) == 200 && d { result = 1; }
		}
		decision("ack", add(four(x, y, z, codes), 0, w), result);
		codes = j_next(codes);
	}
	let value = c - 2;
	let local = 0 - d;
	let actual = e * 9007199254740991;
	let expected = value;
	if !a && b && c && d && e { expected = actual; }
	decision("reference", add(four(x, y, j_number(value), j_number(local)), 0, j_number(actual)), expected);
	let results = js("policy", one(policy_calls));
	operation = h_cat("Monolith policy mask ", m_int(mask));
	return equal(results, policy_answers);
}

fn run_sync() {
	if begin_case("sync / sync is opt-in and admission is independent of optimistic display") {
		book_model();
		let invalid = j_first(j_split(
			"/book /books/ /books/-0 /books/01 /books/1/ /books/1/stop /books/invite /books/99999999999999999",
			32
		));
		while invalid {
			equal(js("eligible", two(invalid, j_text("PATCH"))), j_boolean(0));
			invalid = j_next(invalid);
		}
		equal(js("eligible", two(j_text("/audit/1"), j_text("DELETE"))), j_boolean(0));
		let post = j_text("POST");
		throws("enqueue", add(four(j_text("/drafts"), post, j_object(), j_nothing()), 0, j_boolean(0)));
		throws("enqueue", three(j_text("/unregistered"), post, j_object()));
		js("enqueue", add(four(j_text("/audit"), post, j_object(), j_nothing()), 0, j_boolean(0)));
		enqueue("/drafts", "POST", obj("text", j_text("preview")));
		expect(view(), "audit", j_array());
		expect(view(), "drafts.0.text", j_text("preview"));
		expect(model_state(), "snapshot.drafts", j_array());
		let first = at(attempt(j_text("session")), "operations.0");
		ack(accepted(first, obj("id", j_number(10))), 1);
		expect(view(), "audit", json("[{\"id\":10}]"));
		finish_device();
	}
	if begin_case("sync / rejection rolls back dependent projections across groups, preserving unrelated work") {
		let original = j_get(book_model(), "snapshot");
		let book = enqueue("/books", "POST", obj("title", j_text("Work")));
		let note = enqueue("/notes", "POST", pair("book_id", j_get(book, "local_id"), "text", j_text("Draft")));
		enqueue(local_path("/notes/", note, ""), "PATCH", obj("text", j_text("Revised")));
		let other = enqueue("/drafts", "POST", obj("text", j_text("Independent")));
		expect(view(), "notes.0.text", j_text("Revised"));
		let first = attempt(j_text("initial"));
		let conflict = pair("id", j_get(book, "id"), "status", j_number(409));
		ack(add(conflict, "error", j_text("Conflict")), -1);
		expect(model_state(), "snapshot", original);
		expect(view(), "books", j_array());
		expect(view(), "notes", j_array());
		expect(view(), "drafts.0.text", j_text("Independent"));
		expect(js("next", 0), "id", j_get(other, "id"));
		js("clearError", 0);
		equal(attempt(j_text("replacement")), first);
		expect(view(), "notes.0.text", j_text("Revised"));
		finish_device();
	}
	if begin_case("sync / typed local IDs resolve only before first send and never touch other numeric fields") {
		book_model();
		let book = enqueue("/books", "POST", j_object());
		let note = enqueue("/notes", "POST", pair("book_id", j_get(book, "local_id"), "delta", j_number(-1)));
		enqueue(local_path("/notes/", note, ""), "PATCH", obj("text", j_text("Next")));
		throws("enqueue", three(j_text("/notes"), j_text("POST"), obj("book_id", j_get(note, "local_id"))));
		throws("enqueue", three(j_text(local_path("/books/", note, "")), j_text("PATCH"), j_object()));
		js("editAttempt", two(j_text("start"), j_text("external edit")));
		expect(attempt(j_text("later")), "operations.0.id", j_get(book, "id"));
		ack(accepted(book, obj("id", j_number(12))), 1);
		let payload = attempt(j_text("next"));
		expect(payload, "operations.0.body", json("{\"book_id\":12,\"delta\":-1}"));
		equal(js("cloneAttempt", one(j_text("different"))), payload);
		ack(accepted(note, json("{\"id\":3,\"book_id\":12,\"updated_at\":\"v2\"}")), 1);
		let edit = at(attempt(j_text("again")), "operations.0");
		expect(edit, "path", j_text("/notes/3"));
		expect(edit, "base_operation_id", j_nothing());
		expect(edit, "expected_updated_at", j_text("v2"));
		finish_device();
	}
	if begin_case("sync / unattempted, wrong, duplicate, unavailable and stale-account replies never advance the snapshot") {
		book_model();
		let book = enqueue("/books", "POST", obj("title", j_text("Work")));
		let reply = accepted(book, obj("id", j_number(1)));
		ack(reply, 0);
		let request = attempt(j_text("first"));
		equal(js("ack", two(replace(reply, "id", j_text("different")), j_get(book, "id"))), j_number(0));
		ack(replace(reply, "status", j_number(503)), 0);
		let original = model_state();
		let change = j_first(json("[{\"account\":\"B\"},{\"user\":{\"id\":9}}]"));
		while change {
			load_state(replace(original, "snapshot", merge(j_get(original, "snapshot"), change)));
			ack(reply, 0);
			equal(attempt(j_text("wrong account")), 0);
			change = j_next(change);
		}
		load_state(original);
		expect(model_state(), "snapshot.books", j_array());
		equal(attempt(j_text("second")), request);
		ack(reply, 1);
		ack(reply, 0);
		count_is(at(model_state(), "snapshot.books"), 1);
		expect(model_state(), "queue", j_array());
		finish_device();
	}
	if begin_case("sync / a secondary revision advances only an unsent edit of that row at its original version") {
		js("init", two(json("{\"account\":\"A\",\"user\":{\"id\":5}}"), j_text("revisions")));
		let first = enqueue("/books", "POST", j_object());
		let matched = edit_revision("/books/2", "v1", j_nothing(), 0);
		edit_revision("/notes/2", "v1", j_nothing(), 0);
		edit_revision("/books/3", "v1", j_nothing(), 0);
		edit_revision("/books/2", "older", j_nothing(), 0);
		edit_revision("/books/2", "v1", j_get(matched, "id"), 0);
		edit_revision("/books/2", "v1", j_nothing(), 1);
		let payload = attempt(j_text("session"));
		let related = json("{\"id\":2,\"before\":\"v1\",\"after\":\"v2\"}");
		let result = json("{\"id\":5,\"updated_at\":\"primary\"}");
		let reply = accepted(first, replace(result, "related", related));
		let saved = model_state();
		let invalid = j_first(json("[{\"id\":5},{\"id\":-2},{\"before\":null},{\"after\":\"\"},{\"after\":\"v1\"}]"));
		while invalid {
			ack(accepted(first, replace(result, "related", merge(related, invalid))), 0);
			equal(model_state(), saved);
			equal(attempt(j_text("different")), payload);
			invalid = j_next(invalid);
		}
		ack(reply, 1);
		let current = model_state();
		expect(current, "snapshot.committed", j_number(5));
		expect(current, "queue.0.expected_updated_at", j_text("v2"));
		equal(subarray(j_get(current, "queue"), 1, 7), subarray(j_get(saved, "queue"), 2, 7));
		ack(reply, 0);
		finish_device();
	}
	if begin_case("sync / browser policy agrees with independent flag tables") {
		let mask = 0;
		while mask < 32 {
			flag_table(mask);
			mask = mask + 1;
		}
		finish_device();
	}
	return 0;
}
