import "monolith/sync.flex";
import "test";
import "monolith/internal/host.flex";
import "json/nodes.flex";
import "json/decimal.flex";
import "encoding";
import "datetime";

global operation = 0;
global work = 0;
// One page shared across fork. The first two words count native checks and
// SDK exchanges. The rest holds the current case's failure for ft_summary.
global checks = 0;
global child_case = 0;

fn bounded_text(text, limit) {
	if h_len(text) <= limit { return text; }
	while limit && (load8(text + limit) & 192) == 128 { limit = limit - 1; }
	return h_cat(h_slice(text, limit), "...");
}
fn check(ok, message) {
	if !ok {
		if !m_len(message) { message = "Check failed"; }
		if operation { message = h_cat3(operation, " — ", message); }
		if !child_case { h_die(message); }
		let detail = bounded_text(message, 4096 - 16 - 4);
		h_copy(checks + 16, detail, h_len(detail) + 1);
		syscall(60, 1, 0, 0, 0, 0, 0);
	}
	if checks { store64(checks, load64(checks) + 1); }
	return 1;
}
fn case_error(status) {
	if load8(checks + 16) { return checks + 16; }
	let signal = status & 127;
	if signal == 14 { return "Test timed out after 90 seconds"; }
	if signal { return h_cat("Test process stopped by signal ", h_int(signal)); }
	return h_cat("Test process exited with status ", h_int(status >> 8));
}

// Chromium can leave a network process flushing the profile after its main
// process has exited. Reap all descendants before removing the directory.
fn case_cleanup() {
	let deadline = net_now() + 4000;
	let pending = syscall(61, -1, 0, 1, 0, 0, 0);
	while pending != -10 && net_now() < deadline {
		if !pending { h_sleep(10); }
		pending = syscall(61, -1, 0, 1, 0, 0, 0);
	}
	let result = h_run(h_args("rm", "-rf", "--", work, 0, 0));
	if h_status(result) { ft_fail(h_err(result)); }
	if pending != -10 { ft_fail("Test left a child process running"); }
	return 0;
}

// The parent owns the directory. Even an assertion, crash or timeout in the
// child releases the server and lets the remaining cases run independently.
fn begin_case(name) {
	h_assert(!child_case, "Test did not finish");
	if !ft_case(name) { return 0; }
	store8(checks + 16, 0);
	work = h_temp();
	let pid = syscall(57, 0, 0, 0, 0, 0, 0);
	h_assert(pid >= 0, "Cannot fork test");
	if !pid {
		child_case = 1;
		syscall(157, 1, 9, 0, 0, 0, 0);
		syscall(37, 90, 0, 0, 0, 0, 0);
		h_setenv("HOME", work);
		h_setenv("XDG_CONFIG_HOME", h_join(work, "config"));
		return 1;
	}
	let result = h_zero(h_take(8), 8);
	let done = syscall(61, pid, result, 0, 0, 0, 0);
	while done == -4 { done = syscall(61, pid, result, 0, 0, 0, 0); }
	case_cleanup();
	if done != pid { ft_fail("Cannot wait for the test process"); }
	else { ft_ok(!load64(result), case_error(load64(result))); }
	ft_end();
	return 0;
}

fn init_runner(argc, argv) {
	h_environment(argc, argv);
	// Linux PR_SET_CHILD_SUBREAPER, scoped to this test runner.
	h_assert(!syscall(157, 36, 1, 0, 0, 0, 0), "Cannot adopt child processes");
	checks = syscall(9, 0, 4096, 3, 33, -1, 0);
	h_assert(checks > 0, "Cannot allocate shared test results");
	return 0;
}
fn init_cases(argc, argv) {
	init_runner(argc, argv);
	let i = 1;
	while i < argc {
		let arg = load64(argv + i * 8);
		if m_eq(arg, "--filter") || m_eq(arg, "-f") {
			i = i + 1;
			h_assert(i < argc && m_len(load64(argv + i * 8)), "Expected a non-empty test filter");
		} else if m_eq(arg, "--filter=") { h_die("Expected a non-empty test filter"); }
		i = i + 1;
	}
	return ft_init(argc, argv);
}

fn summarize() {
	if !ft_passed() && !ft_failed() { h_die("No matching cases"); }
	h_print(2, h_cat3("Native checks: ", h_int(load64(checks)), "\n"));
	return ft_summary();
}

fn temp(name) { return h_join(work, name); }
fn json(text) {
	let value = j_parse(text);
	check(value, "Malformed JSON fixture");
	return value;
}
fn show(value) {
	if !value { return "<missing>"; }
	if j_kind(value) == 7 { return "<binary>"; }
	return bounded_text(j_encode(value), 1024);
}
fn item(array, index) {
	if j_kind(array) != 3 || index < 0 { return 0; }
	let p = j_first(array);
	while p && index { p = j_next(p); index = index - 1; }
	return p;
}
fn at(data, path) {
	let start = path;
	while data && load8(start) {
		let end = start;
		while load8(end) && load8(end) != 46 { end = end + 1; }
		let part = m_slice(start, end - start);
		if j_kind(data) == 3 { data = item(data, m_number(part)); }
		else { data = j_get(data, part); }
		start = end;
		if load8(end) { start = end + 1; }
	}
	return data;
}
fn text_at(data, path) {
	let value = at(data, path);
	if j_kind(value) != 2 { check(0, h_cat3(path, " expected string, got ", show(value))); }
	return j_value(value);
}
fn int_at(data, path) {
	let value = at(data, path);
	if j_kind(value) != 1 { check(0, h_cat3(path, " expected integer, got ", show(value))); }
	return j_value(value);
}
fn id_of(row) { return int_at(row, "id"); }
fn ref_id(row) { return m_int(id_of(row)); }
fn path_id(path, row) { return h_cat3(path, "/", ref_id(row)); }
fn indexed(path, row, suffix) { return m_cat(path_id(path, row), suffix); }

// j_add links siblings, so take a reference when composing a new row from
// response fields. Never splice a source array or record by accident.
fn add(data, name, value) {
	if !value { check(0, h_cat("Missing value for ", name)); }
	j_add(data, name, j_reference(value));
	return data;
}
fn obj(name, value) { return add(j_object(), name, value); }
fn pair(k, v, k2, v2) { return add(obj(k, v), k2, v2); }
fn one(value) { return add(j_array(), 0, value); }
fn two(a, b) { return add(one(a), 0, b); }
fn member_of(data, name, value) {
	let entry = j_first(data);
	while entry {
		if same(at(entry, name), value) { return entry; }
		entry = j_next(entry);
	}
	return 0;
}
fn project_values(data, path) {
	let out = j_array();
	let entry = j_first(data);
	while entry {
		add(out, 0, at(entry, path));
		entry = j_next(entry);
	}
	return out;
}
fn merge(base, changes) {
	let out = j_object();
	let field = j_first(base);
	while field { add(out, j_key(field), field); field = j_next(field); }
	field = j_first(changes);
	while field { j_put(out, j_key(field), j_reference(field)); field = j_next(field); }
	return out;
}
fn replace(base, name, value) { return merge(base, obj(name, value)); }

fn numeric_string(node) {
	if j_kind(node) == 1 { return j_signed(j_value(node)); }
	let s = j_value(node);
	let n = m_len(s);
	if h_has(s, ".") && !h_has(s, "e") && !h_has(s, "E") {
		while n && load8(s + n - 1) == 48 { n = n - 1; }
		if n && load8(s + n - 1) == 46 { n = n - 1; }
	}
	return m_slice(s, n);
}

// Object equality ignores member order. Subset matches still require every
// named field, exact array lengths, numeric precision and JSON scalar types.
fn compare(actual, expected, partial) {
	let kind = j_kind(expected);
	let found = j_kind(actual);
	if (kind == 1 || kind == 6) && (found == 1 || found == 6) { return m_eq(numeric_string(actual), numeric_string(expected)); }
	if found != kind { return 0; }
	if kind == 2 { return m_eq(j_value(actual), j_value(expected)); }
	if kind == 7 {
		return j_first(actual) == j_first(expected) && h_bytes(j_value(actual), j_value(expected), j_first(expected));
	}
	if kind == 4 {
		if !partial && j_count(actual) != j_count(expected) { return 0; }
		let prop = j_first(expected);
		while prop {
			if !compare(j_get(actual, j_key(prop)), prop, partial) { return 0; }
			prop = j_next(prop);
		}
		return 1;
	}
	if kind == 3 {
		let a = j_first(actual);
		let e = j_first(expected);
		while a && e {
			if !compare(a, e, partial) { return 0; }
			a = j_next(a);
			e = j_next(e);
		}
		return !a && !e;
	}
	return j_value(actual) == j_value(expected);
}
fn same(actual, expected) { return compare(actual, expected, 0); }
fn expect_value(data, path, expected, partial) {
	let actual = at(data, path);
	if !compare(actual, expected, partial) {
		check(0, h_cat3(path, h_cat3(" expected ", show(expected), ", got "), show(actual)));
	}
	return check(1, "");
}
fn expect(data, path, expected) { return expect_value(data, path, expected, 0); }
fn matches(data, path, expected) { return expect_value(data, path, expected, 1); }
fn equal(actual, expected) { return expect(actual, "", expected); }
fn has(data, expected) { return matches(data, "", expected); }
fn count_is(data, n) {
	check(j_kind(data) == 3, "Expected an array");
	return ft_count_check(j_count(data), n);
}
fn ft_count_check(actual, n) {
	if actual != n { check(0, h_cat3("Expected count ", j_signed(n), m_cat(", got ", j_signed(actual)))); }
	return check(1, "");
}
fn str_eq(actual, expected) {
	if !m_eq(actual, expected) { check(0, h_cat3("Expected ", expected, m_cat(", got ", actual))); }
	return check(1, "");
}
fn as_text(value) {
	if j_kind(value) == 1 { return j_signed(j_value(value)); }
	return text_at(value, "");
}
fn as_int(value) { return int_at(value, ""); }
fn valid_time(text) { return dt_valid(dt_instant(text)); }
fn kind_is(value, kind) {
	if j_kind(value) != kind { check(0, h_cat("Unexpected type for ", show(value))); }
	return check(1, "");
}
fn different(actual, expected) {
	if same(actual, expected) { check(0, h_cat("Unexpected value ", show(actual))); }
	return check(1, "");
}
fn includes_row(rows, value) {
	kind_is(rows, 3);
	if !member_of(rows, "", value) { check(0, h_cat("Missing entry ", show(value))); }
	return check(1, "");
}
fn contains_value(data, value, present) {
	let hit = 0;
	if j_kind(data) == 2 { hit = h_has(j_value(data), text_at(value, "")); }
	else {
		kind_is(data, 3);
		hit = member_of(data, "", value) != 0;
	}
	if hit != present { check(0, h_cat("Unexpected inclusion result for ", show(value))); }
	return check(1, "");
}
fn file_mode(path) {
	let stat = h_take(144);
	check(!syscall(4, path, stat, 0, 0, 0, 0), h_cat("Cannot stat ", path));
	return load64(stat + 24) & 511;
}
fn private_file(path, text) { return h_save_bytes(path, text, m_len(text), 384); }
fn last(array) { return item(array, j_count(array) - 1); }
fn extend_array(array, from) {
	let value = j_first(from);
	while value {
		add(array, 0, value);
		value = j_next(value);
	}
	return array;
}
fn reversed(array) {
	let result = j_array();
	let i = j_count(array);
	while i {
		i = i - 1;
		add(result, 0, item(array, i));
	}
	return result;
}
fn subarray(array, from, to) {
	let out = j_array();
	let member = item(array, from);
	while member && from < to {
		add(out, 0, member);
		member = j_next(member);
		from = from + 1;
	}
	return out;
}

fn random_bytes(n) {
	let buf = h_take(n);
	check(syscall(318, buf, n, 0, 0, 0, 0) == n, "Could not obtain test randomness");
	return buf;
}
fn uuid() {
	check(auth_crypto_init(), "Cannot initialize libsodium");
	return j_text(mono_sync_uuid());
}
fn three(a, b, c) { return add(two(a, b), 0, c); }
fn four(a, b, c, d) { return add(three(a, b, c), 0, d); }
fn later(newer, older) {
	let a = dt_instant(as_text(newer));
	let b = dt_instant(as_text(older));
	return check(dt_valid(a) && dt_valid(b) && a > b, "Expected a strictly newer revision");
}

fn symlink(source, target) {
	return check(!syscall(88, source, target, 0, 0, 0, 0), h_cat("Cannot create symlink ", target));
}
fn unlink(path) { return check(!syscall(87, path, 0, 0, 0, 0, 0), h_cat("Cannot remove file ", path)); }
