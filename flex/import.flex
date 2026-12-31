// SQLite is linked only by this one-way importer. No source path is ever
// opened for writing. Publish the new file only after closing the snapshot.
import "copy.flex";
import "monolith/launch.flex";

global sqlite = 0;
global source = 0;
global files_dir = 0;
global sqlite_step = 0;
global sqlite_type = 0;
global sqlite_int = 0;
global sqlite_text = 0;
global sqlite_bytes = 0;
global imported = 0;
global same_instance = 0;

fn sql_symbol(name) {
	let ptr = ffi_symbol(sqlite, m_cat("sqlite3_", name));
	m_assert(ptr, "Missing SQLite function");
	return ptr;
}

fn sql_error() {
	m_print(2, m_cat(ffi_call(sql_symbol("errmsg"), source, 0, 0, 0, 0, 0), "\n"));
	return fail(500, "Could not read the SQLite snapshot.");
}

fn prepare(sql) {
	let slot = m_take(8);
	if ffi_call_i32(sql_symbol("prepare_v2"), source, sql, -1, slot, 0, 0) { return sql_error(); }
	return load64(slot);
}

fn finish(stmt) {
	if ffi_call_i32(sql_symbol("finalize"), stmt, 0, 0, 0, 0, 0) { return sql_error(); }
	return !problem;
}

fn read_snapshot(path) {
	sqlite = ffi_open("libsqlite3.so.0");
	if !sqlite { return fail(500, "Import requires the SQLite shared library (libsqlite3.so.0)."); }
	sqlite_step = sql_symbol("step");
	sqlite_type = sql_symbol("column_type");
	sqlite_int = sql_symbol("column_int64");
	sqlite_text = sql_symbol("column_text");
	sqlite_bytes = sql_symbol("column_bytes");
	let slot = m_take(8);
	let code = ffi_call_i32(sql_symbol("open_v2"), path, slot, 1, 0, 0, 0);
	source = load64(slot);
	if code { return fail(500, "Could not open the SQLite database read-only."); }
	if ffi_call_i32(sql_symbol("exec"), source, "PRAGMA trusted_schema = OFF; BEGIN;", 0, 0, 0, 0) { return sql_error(); }
	let check = prepare("PRAGMA quick_check");
	if !check { return 0; }
	if ffi_call_i32(sqlite_step, check, 0, 0, 0, 0, 0) != 100 || !m_eq(ffi_call(sqlite_text, check, 0, 0, 0, 0, 0), "ok") {
		fail(500, "SQLite integrity check failed.");
	}
	if !finish(check) { return 0; }
	check = prepare("PRAGMA foreign_key_check");
	if !check { return 0; }
	if ffi_call_i32(sqlite_step, check, 0, 0, 0, 0, 0) != 101 { fail(500, "SQLite contains broken references."); }
	return finish(check);
}

// Check the source before copying anything. Pupler's file migration kept four
// redundant picture columns on two SQLite tables. All current image references
// come from picture_file_id. Unknown fields must not be silently discarded.
fn source_schema() {
	let names = prepare("SELECT name FROM sqlite_schema WHERE type='table' AND name NOT GLOB 'sqlite_*' AND name!='_prisma_migrations'");
	if !names { return 0; }
	let rc = ffi_call_i32(sqlite_step, names, 0, 0, 0, 0, 0);
	let seen = j_object();
	while rc == 100 && !problem {
		let name = ffi_call(sqlite_text, names, 0, 0, 0, 0, 0);
		if !columns(name) { fail(400, m_cat("Unrecognized SQLite table: ", name)); }
		else { j_add(seen, m_slice(name, m_len(name)), boolean(1)); }
		rc = ffi_call_i32(sqlite_step, names, 0, 0, 0, 0, 0);
	}
	if rc != 101 && !problem { sql_error(); }
	if !finish(names) { return 0; }
	let fields = first(tables);
	while fields && !problem {
		let name = key(fields);
		if !j_get(seen, name) { return fail(400, m_cat("Missing SQLite table: ", name)); }
		let stmt = prepare(m_cat("PRAGMA table_xinfo(\"", m_cat(name, "\")")));
		if !stmt { return 0; }
		let found = j_object();
		rc = ffi_call_i32(sqlite_step, stmt, 0, 0, 0, 0, 0);
		while rc == 100 && !problem {
			let col = ffi_call(sqlite_text, stmt, 1, 0, 0, 0, 0);
			if j_get(fields, col) { j_add(found, m_slice(col, m_len(col)), boolean(1)); }
			else if !contains_word("products receipts", name) || !contains_word("picture_path picture_content_type picture_filename picture_uploaded_at", col) {
				fail(400, m_cat("Unrecognized SQLite column: ", m_cat(name, m_cat(".", col))));
			}
			rc = ffi_call_i32(sqlite_step, stmt, 0, 0, 0, 0, 0);
		}
		if rc != 101 && !problem { sql_error(); }
		if !finish(stmt) { return 0; }
		let col = first(fields);
		while col {
			if !j_get(found, key(col)) { return fail(400, m_cat("Missing SQLite column: ", m_cat(name, m_cat(".", key(col))))); }
			col = next(col);
		}
		fields = next(fields);
	}
	return !problem;
}

fn load_attachment(row) {
	let path = field(row, "path");
	let n = j_integer(row, "size_bytes");
	if n < 0 || n >= 67108864 { return fail(400, "Invalid attachment size."); }
	// Linux openat2 with RESOLVE_BENEATH and RESOLVE_NO_SYMLINKS.
	let dir = syscall(2, files_dir, 0xb0000, 0, 0, 0, 0);
	if dir < 0 { return fail(400, "The files directory is missing."); }
	let how = m_take(24);
	store64(how, 0x80800);
	store64(how + 8, 0);
	store64(how + 16, 12);
	let fd = syscall(437, dir, path, how, 24, 0, 0);
	syscall(3, dir, 0, 0, 0, 0, 0);
	if fd < 0 { return fail(400, "Missing or unsafe attachment path."); }
	let stat = m_take(144);
	let ok = !syscall(5, fd, stat, 0, 0, 0, 0) && (load64(stat + 24) & 61440) == 32768;
	// 20260502000000_add_files_and_image_refs used zero for unknown sizes.
	if ok && !n {
		n = load64(stat + 48);
		put(row, "size_bytes", j_number(n));
	}
	if !ok || n < 0 || n >= 67108864 || load64(stat + 48) != n {
		syscall(3, fd, 0, 0, 0, 0, 0);
		return fail(400, "Invalid attachment or unexpected file size.");
	}
	let buffer = alloc(n + 1);
	let offset = 0;
	while ok && buffer > 0 && offset < n {
		let k = syscall(0, fd, buffer + offset, n - offset, 0, 0, 0);
		if k > 0 { offset = offset + k; }
		else if k != -4 { ok = 0; }
	}
	syscall(3, fd, 0, 0, 0, 0, 0);
	if ok && buffer > 0 && offset == n {
		let values = attachments_values(query, ident(row), buffer, n);
		if !values || !flexdb_insert(table("attachments"), values) { db_error(); }
	} else { fail(400, "Attachment size or content changed during import."); }
	if buffer > 0 { syscall(11, buffer, n + 1, 0, 0, 0, 0); }
	return !problem;
}

fn sqlite_row(stmt, fields) {
	let row = j_object();
	let i = 0;
	let col = first(fields);
	while col {
		let type = j_value(col);
		let kind = ffi_call_i32(sqlite_type, stmt, i, 0, 0, 0, 0);
		let value = nothing();
		if kind == 5 {
			if !optional(type) { return fail(400, m_cat("Unexpected null in ", key(col))); }
		} else if is_int(type) {
			if kind != 1 { return fail(400, m_cat("Expected integer in ", key(col))); }
			let n = ffi_call(sqlite_int, stmt, i, 0, 0, 0, 0);
			if n < 0 || n > 9007199254740991 { return fail(400, m_cat("Integer outside supported range in ", key(col))); }
			value = j_number(n);
			if starts(type, "bool") {
				if n != 0 && n != 1 { return fail(400, "Invalid boolean in SQLite."); }
				value = boolean(n);
			}
		} else {
			let text = ffi_call(sqlite_text, stmt, i, 0, 0, 0, 0);
			let size = ffi_call_i32(sqlite_bytes, stmt, i, 0, 0, 0, 0);
			if !text || size > 1048576 || m_len(text) != size || !m_utf8(text) { return fail(400, "Invalid text in SQLite."); }
			value = j_text(text);
			if starts(type, "timestamp") {
				if size == 10 { text = m_cat(text, "T00:00:00Z"); }
				// SQLite CURRENT_TIMESTAMP uses UTC with a space and no suffix.
				if size == 19 && load8(text + 10) == 32 {
					text = m_cat(m_slice(text, 10), m_cat("T", m_cat(text + 11, "Z")));
				}
				let time = instant(text);
				if !valid_instant(time) { return fail(400, m_cat("Invalid timestamp in ", key(col))); }
				if inventory_date(key(fields), key(col)) { value = j_text(text); }
				else { value = j_text(iso(time)); }
			}
			if starts(type, "decimal") {
				value = j_parse(text);
				if j_kind(value) != 1 && j_kind(value) != 6 { return fail(400, "Invalid number in SQLite."); }
				scaled(text, 4);
				if problem { return 0; }
			}
		}
		j_add(row, key(col), value);
		i = i + 1;
		col = next(col);
	}
	return row;
}

fn copy_table(fields) {
	let name = key(fields);
	// Only a cutover at the original origin can retain bearer credentials.
	// Keep used refresh tokens too, so rotation and replay checks still apply.
	if contains_word("user_invites oauth_authorizations mcp_uploads", name) { return 1; }
	if !same_instance && contains_word("user_sessions user_api_keys oauth_tokens", name) { return 1; }
	let integer_id = m_eq(j_string(fields, "id"), "int");
	let sql = m_buffer();
	m_text(sql, "SELECT ");
	let col = first(fields);
	while col {
		m_text(sql, "src.\"");
		m_text(sql, key(col));
		m_text(sql, "\"");
		col = next(col);
		if col { m_text(sql, ", "); }
	}
	m_text(sql, m_cat(" FROM \"", m_cat(name, "\" AS src")));
	if integer_id { m_text(sql, " ORDER BY src.id"); }
	let stmt = prepare(m_data(sql));
	if !stmt { return 0; }
	let last = 0;
	let mark = m_mark();
	let result = 100;
	while result == 100 && !problem {
		if !db_start(1) { db_end(); finish(stmt); return 0; }
		let n = 0;
		let bytes = 0;
		while n < 256 && bytes < 4194304 && !problem && result == 100 {
			result = ffi_call_i32(sqlite_step, stmt, 0, 0, 0, 0, 0);
			if result == 100 {
				let row = sqlite_row(stmt, fields);
				if row && integer_id {
					if ident(row) <= last { fail(400, "Expected increasing positive IDs."); }
					last = ident(row);
				}
				if row && m_eq(name, "files") { load_attachment(row); bytes = bytes + j_integer(row, "size_bytes"); }
				if row && persist(name, 0, row) {
					bytes = bytes + json_size(row);
					imported = imported + 1;
					n = n + 1;
				}
			} else if result != 101 { sql_error(); }
		}
		if result == 101 && integer_id && !problem {
			let seq = prepare(m_cat("SELECT seq FROM sqlite_sequence WHERE name='", m_cat(name, "'")));
			if seq {
				let rc = ffi_call_i32(sqlite_step, seq, 0, 0, 0, 0, 0);
				if rc == 100 {
					let high = ffi_call(sqlite_int, seq, 0, 0, 0, 0, 0);
					if high > last { last = high; }
				} else if rc != 101 { sql_error(); }
				finish(seq);
			}
			if !problem { set_sequence(name, last); }
		}
		if db_end() { m_reset(mark); }
	}
	return finish(stmt);
}

fn import_snapshot(path, dest, files) {
	// Reject unsafe inputs and existing destinations before reading attachments.
	// publish_copy also enforces no replacement if another writer wins the race.
	let info = m_take(144);
	if syscall(6, path, info, 0, 0, 0, 0) || (load64(info + 24) & 61440) != 32768 || !load64(info + 48) {
		m_print(2, m_cat("Expected a non-empty regular SQLite file at ", m_cat(path, "\n")));
		return 1;
	}
	if !m_len(dest) || !h_isdir(h_dir(dest)) {
		m_print(2, "Choose a destination file in an existing directory.\n");
		return 1;
	}
	let existing = syscall(6, dest, info, 0, 0, 0, 0);
	if !existing { m_print(2, m_cat("Refusing to overwrite ", m_cat(dest, "\n"))); return 1; }
	if existing != -2 { m_print(2, "Cannot inspect the destination path.\n"); return 1; }
	// A missing system locale aborts startup. Check it before reserving a file.
	init_runtime();
	files_dir = files;
	let tmp = m_cat(dest, m_cat(".import-", m_int(syscall(39, 0, 0, 0, 0, 0, 0))));
	let fd = syscall(2, tmp, 0xa00c2, 384, 0, 0, 0);
	if fd < 0 { m_print(2, "Could not reserve a private import file.\n"); return 1; }
	syscall(3, fd, 0, 0, 0, 0, 0);
	if read_snapshot(path) && open_store(tmp) && source_schema() {
		let fields = first(tables);
		while fields && !problem {
			if !copy_table(fields) { m_print(2, m_cat("While importing ", m_cat(key(fields), "\n"))); }
			fields = next(fields);
		}
	}
	if db && !close_flexdb(db) { fail(500, "Could not close the new database."); }
	if source { ffi_call_i32(sql_symbol("close_v2"), source, 0, 0, 0, 0, 0); }
	if !problem {
		let stat = m_take(144);
		if syscall(4, tmp, stat, 0, 0, 0, 0) { fail(500, "Cannot inspect imported data."); }
		else if check_copy(tmp, load64(stat + 48)) { publish_copy(tmp, dest); }
	}
	if problem {
		syscall(87, tmp, 0, 0, 0, 0, 0);
		m_print(2, m_cat(problem, "\n"));
		return 1;
	}
	let summary = " records. New sign-in required.\n";
	if same_instance { summary = " records with existing credentials.\n"; }
	m_print(1, m_cat("Imported ", m_cat(m_int(imported), summary)));
	m_print(1, m_cat("Created ", m_cat(dest, "\n")));
	return 0;
}

fn import_usage(fd) {
	m_print(fd, "Usage: pupler-import [--same-instance] SOURCE.db [NEW.flexdb [FILES_DIRECTORY]]\n");
	m_print(fd, "       DATA_PATH=/path/to/data pupler-import --migrate\n");
	m_print(fd, "--same-instance keeps API keys, sessions and OAuth tokens. Use only for the same service and origin.\n");
	m_print(fd, "Stop all writers first. Defaults to pupler.flexdb and files/ beside SOURCE.db.\n");
	return fd == 2;
}

fn main(argc, argv) {
	// Use the same native importer for source execution, including large snapshots.
	if mono_source_entry(load64(argv)) { return mono_native(argc, argv); }
	if argc < 2 || argc > 5 { return import_usage(2); }
	let path = load64(argv + 8);
	if m_eq(path, "--same-instance") {
		if argc < 3 { return import_usage(2); }
		same_instance = 1;
		argv = argv + 8;
		argc = argc - 1;
		path = load64(argv + 8);
	}
	if argc > 4 { return import_usage(2); }
	if m_eq(path, "--help") || m_eq(path, "-h") { return import_usage(1); }
	if m_eq(path, "--migrate") {
		if argc != 2 { return import_usage(2); }
		h_environment(argc, argv);
		if h_getenv("DB_PATH") {
			m_print(2, "Unset DB_PATH and set DATA_PATH to the source directory.\n");
			return 1;
		}
		let data = h_getenv("DATA_PATH");
		if !m_len(data) { data = "."; }
		path = h_join(data, "pupler.db");
	}
	let dir = h_dir(path);
	let dest = h_join(dir, "pupler.flexdb");
	let files = h_join(dir, "files");
	if argc >= 3 { dest = load64(argv + 16); }
	if argc == 4 { files = load64(argv + 24); }
	return import_snapshot(path, dest, files);
}
