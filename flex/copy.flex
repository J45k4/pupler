import "store.flex";
import "monolith/sync-flexdb.flex";

// Check a newly written, private copy. Opening a FlexDB may repair an
// incomplete tail, so never use the original file for validation.
fn check_copy(path, original_size) {
	db = open_flexdb(path);
	if !db { return db_error(); }
	let stat = m_take(144);
	if syscall(5, load64(db + 24), stat, 0, 0, 0, 0) || load64(stat + 48) != original_size {
		fail(500, "Incomplete FlexDB file. Recovery would change its size.");
	}
	if !problem && !flexdb_integrity(db) { db_error(); }
	if !problem && (!sequences_matches(table("sequences")) || !attachments_matches(table("attachments"))) {
		fail(500, "Expected a Pupler FlexDB database.");
	}
	if !problem && db_start(0) {
		init_manifest();
		let fields = first(tables);
		let relations = 0;
		while fields && !problem {
			let name = key(fields);
			if !table(name) { fail(500, m_cat("Missing table: ", name)); }
			else if ensure_table(fields) && m_eq(j_string(fields, "id"), "int") {
				let rows = scan(name);
				let i = 0;
				let last = 0;
				while i < count(rows) && !problem {
					let id = word(at(rows, i), 0);
					if id <= last { fail(500, m_cat("Invalid ID order in ", name)); }
					last = id;
					i = i + 1;
				}
				let meta = by_value("sequences", "name", name, 1);
				if !meta || sequences_last_id(meta) < last { fail(500, m_cat("Invalid ID sequence in ", name)); }
			}
			relations = relations + 1;
			fields = next(fields);
		}
		// Backups made before client grant types were recorded have only
		// sequences and attachments. Opening the restored store adds modes.
		let native_tables = 2;
		let access = table("account_access");
		if access {
			if !account_access_matches(access) { fail(500, "Invalid account permissions."); }
			native_tables = native_tables + 1;
		}
		let modes = table("oauth_client_modes");
		if modes {
			if !oauth_client_modes_matches(modes) { fail(500, "Invalid OAuth client settings."); }
			native_tables = native_tables + 1;
		}
		// Pre-sync backups have neither table. A partial ledger must fail.
		if mono_sync_epochs_table(db) || mono_sync_receipts_table(db) {
			if !mono_sync_check(db, query) { fail(500, "Invalid sync history."); }
			native_tables = native_tables + 2;
		}
		if !problem && (count(scan("sequences")) != relations || fd_size(load64(db + 40)) != relations + native_tables) {
			fail(500, "Unexpected Pupler tables.");
		}
		if !problem {
			let files = scan("files");
			let blobs = scan("attachments");
			if count(files) != count(blobs) { fail(500, "Attachment count mismatch."); }
			let i = 0;
			while i < count(files) && !problem {
				let file = at(files, i);
				let blob = at(blobs, i);
				if word(file, 0) != attachments_file_id(blob) || word(file, 4) != attachments_data_bytes(blob) {
					fail(500, "Attachment metadata mismatch.");
				}
				i = i + 1;
			}
		}
		db_end();
	}
	if !close_flexdb(db) { fail(500, "Cannot close the verified copy."); }
	db = 0;
	return !problem;
}

fn publish_copy(tmp, dest) {
	// RENAME_NOREPLACE prevents overwriting a file, symlink or source alias.
	if syscall(316, -100, tmp, -100, dest, 1, 0) { return fail(500, "Cannot publish copy. Use a new destination path."); }
	let n = m_len(dest);
	while n && load8(dest + n - 1) != 47 { n = n - 1; }
	let dir = ".";
	if n { dir = m_slice(dest, n); }
	let fd = syscall(2, dir, 0x90000, 0, 0, 0, 0);
	let ok = fd >= 0 && !syscall(74, fd, 0, 0, 0, 0, 0);
	if fd >= 0 { syscall(3, fd, 0, 0, 0, 0, 0); }
	if !ok { return fail(500, "Copy created but its directory could not be synced."); }
	return 1;
}

fn copy_locked(source, destination) {
	// The server and importer both hold exclusive flock locks. Never copy a
	// moving commit boundary or write to the source during a cold backup.
	if syscall(73, source, 5, 0, 0, 0, 0) { return fail(400, "Stop the native Pupler server before taking a backup."); }
	let stat = m_take(144);
	if syscall(5, source, stat, 0, 0, 0, 0) || (load64(stat + 24) & 61440) != 32768 || load64(stat + 48) <= 0 {
		return fail(400, "Expected a non-empty regular FlexDB file.");
	}
	let bytes = load64(stat + 48);
	let remaining = bytes;
	while remaining {
		let n = remaining;
		if n > 1048576 { n = 1048576; }
		let written = syscall(40, destination, source, 0, n, 0, 0);
		if written > 0 { remaining = remaining - written; }
		else if written != -4 { return fail(500, "Cannot copy the entire database."); }
	}
	if syscall(74, destination, 0, 0, 0, 0, 0) { return fail(500, "Cannot sync the backup file."); }
	return bytes;
}

fn backup_store(path, dest) {
	let source = syscall(2, path, 0xa0800, 0, 0, 0, 0);
	if source < 0 { m_print(2, "Cannot open the source database read-only.\n"); return 1; }
	let tmp = m_cat(dest, m_cat(".backup-", m_int(syscall(39, 0, 0, 0, 0, 0, 0))));
	let fd = syscall(2, tmp, 0xa00c2, 384, 0, 0, 0);
	if fd < 0 { m_print(2, "Cannot reserve a private backup file.\n"); return 1; }
	let bytes = copy_locked(source, fd);
	syscall(3, fd, 0, 0, 0, 0, 0);
	syscall(3, source, 0, 0, 0, 0, 0);
	if bytes && check_copy(tmp, bytes) { publish_copy(tmp, dest); }
	if problem {
		syscall(87, tmp, 0, 0, 0, 0, 0);
		m_print(2, m_cat(problem, "\n"));
		return 1;
	}
	m_print(1, "Verified Pupler backup created.\n");
	return 0;
}
