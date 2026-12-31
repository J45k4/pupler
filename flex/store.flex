import "model.flex";
import "db/flexdb.flex";
import "monolith/sync.flex";
extend "db/schema.flex";

database Pupler {
	table sequences {
		id: rowid;
		name: text;
		definition: text;
		last_id: i64;
	}
	table attachments {
		id: rowid;
		file_id: i64;
		data: blob;
	}
	// Registration metadata missing from the shared SQLite schema.
	table oauth_client_modes {
		id: rowid;
		client_id: text;
		allow_refresh: i64;
	}
	// Kept outside the import manifest so pre-permission databases and
	// SQLite imports retain their original users and column layout.
	table account_access {
		id: rowid;
		user_id: i64;
		grants: text;
	}
}

global db = 0;
global query = 0;
global scans = 0;
global writing = 0;
global sync_resources = 0;

fn db_error() {
	m_print(2, m_cat("Pupler storage error: ", m_cat(flexdb_error(db), "\n")));
	return fail(500, "Storage operation failed.");
}

fn db_start(write) {
	status = 200;
	problem = 0;
	writing = 0;
	if write && !flexdb_begin(db) { return db_error(); }
	writing = write;
	query = flexdb_query(db);
	scans = j_object();
	if !query { return db_error(); }
	return 1;
}

fn db_end() {
	if query { flexdb_query_close(query); query = 0; }
	if writing {
		writing = 0;
		if !problem && !flexdb_commit(db) { db_error(); }
		if problem { flexdb_rollback(db); }
	}
	return !problem;
}

fn table(name) { return flexdb_table(db, name); }
fn scan(name) {
	let cached = j_get(scans, name);
	if j_value(cached) { return j_value(cached); }
	let rows = flexdb_scan(query, table(name));
	if !rows { db_error(); return 0; }
	put(scans, name, j_new(7, rows));
	return rows;
}

fn count(rows) { if !rows { return 0; } return flexdb_count(rows); }
fn at(rows, index) { if !rows { return 0; } return flexdb_at(rows, index); }
fn word(row, col) { if !row { return 0; } return flexdb_word(flexdb_cell(row, col)); }

fn by_value(name, column, value, text) {
	let rows = scan(name);
	let index = flexdb_column_index(table(name), column);
	m_assert(index >= 0, "Unknown lookup field");
	let i = 0;
	while i < count(rows) {
		let raw = at(rows, i);
		let v = word(raw, index);
		if text && m_eq(v, value) { return raw; }
		if !text && v == value && flexdb_kind(flexdb_cell(raw, index)) { return raw; }
		i = i + 1;
	}
	return 0;
}

// ID tables are imported in ascending order. New IDs are allocated in the
// same transaction as the insert. Binary search covers gaps and deleted IDs.
fn raw_by_id(name, id) {
	if id <= 0 { return 0; }
	let direct = flexdb_get(table(name), id);
	if direct && word(direct, 0) == id { return direct; }
	let rows = scan(name);
	let low = 0;
	let high = count(rows);
	while low < high {
		let mid = (low + high) / 2;
		let row = at(rows, mid);
		if word(row, 0) == id { return row; }
		if word(row, 0) < id { low = mid + 1; } else { high = mid; }
	}
	return 0;
}

fn ensure_table(fields) {
	let name = key(fields);
	let definition = j_string(definitions, name);
	let t = table(name);
	let meta = by_value("sequences", "name", name, 1);
	if t && (!meta || !m_eq(sequences_definition(meta), definition)) {
		return fail(500, m_cat("Unrecognized table definition for ", name));
	}
	let schema = 0;
	if !t { schema = flexdb_schema(db); }
	let entry = first(fields);
	let index = 0;
	while entry {
		let column = key(entry);
		let type = j_value(entry);
		if !t {
			let kind = flexdb_text_type();
			if is_int(type) { kind = flexdb_int_type(); }
			if flexdb_column(db, schema, column, kind, optional(type)) != index { return db_error(); }
		} else if flexdb_column_index(t, column) != index { return fail(500, m_cat("Unexpected column in ", name)); }
		index = index + 1;
		entry = next(entry);
	}
	if !t {
		if meta || !flexdb_create(db, name, schema) { return db_error(); }
		if !flexdb_insert(table("sequences"), sequences_values(query, name, definition, 0)) { return db_error(); }
		put(scans, "sequences", nothing());
	}
	return 1;
}

fn init_runtime() {
	libc = ffi_open("libc.so.6");
	m_assert(libc, "libc is required");
	towlower = ffi_symbol(libc, "towlower");
	m_assert(towlower && ffi_call(ffi_symbol(libc, "setlocale"), 0, "C.UTF-8", 0, 0, 0, 0), "C.UTF-8 is required");
	return 1;
}

fn open_store(path) {
	if !libc { init_runtime(); }
	db = open_flexdb(path);
	if !db { return db_error(); }
	// An unrelated FlexDB must never acquire Pupler tables on startup.
	if fd_size(load64(db + 40)) && (!sequences_matches(table("sequences")) || !attachments_matches(table("attachments"))) {
		return fail(500, "Not a Pupler FlexDB database.");
	}
	if !Pupler_init(db) { return db_error(); }
	init_manifest();
	if !db_start(1) { return 0; }
	let fields = first(tables);
	while fields && !problem { ensure_table(fields); fields = next(fields); }
	return db_end();
}

fn record(name, raw) {
	if !raw { return 0; }
	let row = j_object();
	let col = first(columns(name));
	let i = 0;
	while col {
		let cell = flexdb_cell(raw, i);
		let type = j_value(col);
		let item = nothing();
		if flexdb_kind(cell) {
			let v = flexdb_word(cell);
			if starts(type, "bool") { item = boolean(v); }
			else if starts(type, "int") { item = j_number(v); }
			else if starts(type, "decimal") { item = j_new(6, v); }
			else { item = j_text(v); }
		}
		j_add(row, key(col), item);
		i = i + 1;
		col = next(col);
	}
	return row;
}

fn get(name, id) { return record(name, raw_by_id(name, id)); }
fn find_text(name, column, value) { return record(name, by_value(name, column, value, 1)); }
fn find_int(name, column, value) { return record(name, by_value(name, column, value, 0)); }

fn set_sequence(name, value) {
	let seq = by_value("sequences", "name", name, 1);
	if !seq { return db_error(); }
	if value <= sequences_last_id(seq) { return 1; }
	let values = sequences_values(query, name, sequences_definition(seq), value);
	if !flexdb_update(table("sequences"), sequences_id(seq), values) { return db_error(); }
	put(scans, "sequences", nothing());
	return 1;
}

fn persist(name, raw, row) {
	if problem { return 0; }
	let values = flexdb_values(query);
	let col = first(columns(name));
	while col {
		let type = j_value(col);
		let node = j_get(row, key(col));
		let value = 0;
		if j_kind(node) <= 0 {
			if !optional(type) { return fail(400, m_cat("Required field: ", key(col))); }
			value = flexdb_null(query);
		} else if is_int(type) {
			if j_kind(node) != 1 && j_kind(node) != 5 { return fail(400, m_cat("Invalid integer: ", key(col))); }
			value = flexdb_int(query, j_value(node));
		} else {
			value = flexdb_text(query, scalar_text(node));
		}
		if !flexdb_add(query, values, value) { return db_error(); }
		col = next(col);
	}
	let t = table(name);
	if raw {
		if !flexdb_update(t, flexdb_rowid(raw), values) { return db_error(); }
	} else if !flexdb_insert(t, values) { return db_error(); }
	put(scans, name, nothing());
	return row;
}

// Every writer of a synced resource must advance its version, including
// REST and MCP edits between two deliveries of an offline request.
fn save_versioned(name, raw, row, proposed) {
	let index = flexdb_column_index(table(name), "updated_at");
	m_assert(raw && index >= 0, "Missing version for a synced resource");
	let previous = instant(word(raw, index));
	let updated = mono_sync_advance(previous, proposed, 253402300799999);
	if updated < 0 { return fail(409, "Cannot advance this record's version."); }
	put(row, "updated_at", j_text(iso(updated)));
	return persist(name, raw, row);
}

fn save(name, raw, row) {
	if problem { return 0; }
	let fields = columns(name);
	if !raw && m_eq(j_string(fields, "id"), "int") {
		let seq = by_value("sequences", "name", name, 1);
		if !seq || sequences_last_id(seq) >= 9007199254740991 { return fail(500, "No IDs available."); }
		let id = sequences_last_id(seq) + 1;
		if !set_sequence(name, id) { return 0; }
		put(row, "id", j_number(id));
	}
	if !raw && j_get(fields, "created_at") { put(row, "created_at", j_text(now_iso())); }
	if raw && mono_sync_mode(sync_resources, name) { return save_versioned(name, raw, row, wall_ms()); }
	if j_get(fields, "updated_at") { put(row, "updated_at", j_text(now_iso())); }
	return persist(name, raw, row);
}

fn remove_row(name, raw) {
	if !raw || problem { return 0; }
	if !flexdb_delete(table(name), flexdb_rowid(raw)) { return db_error(); }
	put(scans, name, nothing());
	return 1;
}
