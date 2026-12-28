import "support/server.flex";

fn run_startup() {
	if begin_case("startup / missing mounts, invalid origins, obsolete database options and bind errors leave no empty account database") {
		reject_start(0, obj("DATA_PATH", j_text(temp("missing"))), "DATA_PATH");
		reject_start(0, obj("DB_PATH", j_text(temp("old.db"))), "DB_PATH");
		reject_start(0, obj("PUBLIC_ORIGIN", j_text("http://example.org")), "PUBLIC_ORIGIN");
		reject_start(0, obj("BIND_ADDRESS", j_text("bad-address")), "BIND_ADDRESS");
		reject_start(0, obj("PORT", j_text("0")), "Invalid port");
		check(h_count(h_entries(work)) == 0, "Startup wrote to the data directory");
		finish_case();
	}
	if begin_case("startup / an existing SQLite file or broken mount blocks first-admin setup until migration") {
		let old = sqlite_file();
		h_save(old, "preserve");
		reject_start(0, 0, "SQLite data detected");
		str_eq(h_read(old), "preserve");
		unlink(old);
		symlink("missing", old);
		reject_start(0, 0, "SQLite data detected");
		check(!h_exists(temp("pupler.flexdb")), "Unexpected account database");
		finish_case();
	}
	if begin_case("startup / the configured database must be a non-empty regular file when it already exists") {
		let path = temp("pupler.flexdb");
		h_save(path, "");
		reject_start(0, 0, "non-empty regular");
		h_read(path);
		check(h_file_size == 0, "Empty file changed");
		unlink(path);
		symlink("other.flexdb", path);
		reject_start(0, 0, "non-empty regular");
		check(!h_exists(temp("other.flexdb")), "Unexpected write through symlink");
		finish_case();
	}
	if begin_case("native / startup refuses SQLite, invalid FlexDB data, symlinks and a second writer without replacing files") {
		setup();
		let original = h_sha(db_file);
		reject_start(db_file, 0, "exclusive lock");
		str_eq(h_sha(db_file), original);
		stop_server();
		let source = temp("test.sqlite");
		new_sql(source);
		close_sql();
		let copy = h_sha(source);
		reject_start(source, 0, 0);
		str_eq(h_sha(source), copy);
		let alias = temp("link.flexdb");
		symlink(db_file, alias);
		reject_start(alias, 0, 0);
		str_eq(h_sha(db_file), original);
		let invalid = temp("invalid.flexdb");
		h_save(invalid, "Not a database");
		reject_start(invalid, 0, 0);
		str_eq(h_read(invalid), "Not a database");
		finish_case();
	}
	if begin_case("native / invalid public origins are rejected before creating a database") {
		let path = temp("pupler.flexdb");
		let origins = json(h_cat(
			"[\"\",\"http://nonlocal.test\",\"ftp://invalid\",\"*\",\"https://user:pass@site.test\",",
			"\"https://site.test/path\",\"https://site.test?value\",\"https://site.test#frag\",\"https://site.test:65536\"]"
		));
		let value = j_first(origins);
		while value {
			reject_start(path, obj("PUBLIC_ORIGIN", value), "PUBLIC_ORIGIN");
			check(!h_exists(path), "Invalid origin created a database");
			value = j_next(value);
		}
		finish_case();
	}
	return 0;
}
