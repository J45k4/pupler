import "support/server.flex";

fn no_intermediate(fragment) {
	let entries = h_entries(work);
	let i = 0;
	while i < h_count(entries) {
		check(!h_has(h_at(entries, i), fragment), "Partial file remained after failure");
		i = i + 1;
	}
	return 1;
}
fn imported_file() { return temp("pupler.flexdb"); }
fn check_import(status, message) {
	let source = sqlite_file();
	let digest = h_sha(source);
	let target = imported_file();
	let result = convert(source, target, 0);
	str_eq(h_sha(source), digest);
	if h_status(result) != status { check(0, h_cat("Unexpected import status: ", h_err(result))); }
	if message { check(h_has(h_err(result), message), h_err(result)); }
	if status { check(!h_exists(target), "Importer published a failed conversion"); }
	return no_intermediate(".import-");
}
fn broken_backup(data, n) {
	let broken = temp("damaged.flexdb");
	let copy = temp("unpublished.flexdb");
	h_save_bytes(broken, data, n, 384);
	backup(broken, copy, 1);
	check(!h_exists(copy), "Broken backup published a copy");
	str_eq(h_sha(broken), h_sha_bytes(data, n));
	return no_intermediate(".backup-");
}
fn png_bytes(path, expected) {
	let reply = request("GET", path, 0, 0);
	same_bytes(require_status(reply, 200), expected);
	str_eq(header_of(reply, "content-type"), "image/png");
	return str_eq(header_of(reply, "x-content-type-options"), "nosniff");
}
fn extended_image(n) {
	let image = favicon();
	let buf = h_buffer();
	h_append(buf, j_value(image), j_first(image));
	h_append(buf, random_bytes(n), n);
	return binary(h_data(buf), h_size(buf));
}
fn change_source(statement) {
	open_sql(sqlite_file());
	sql(statement);
	return close_sql();
}
fn run_migration() {
	if begin_case("native / standalone SQLite converter includes committed WAL records and attachments without replacing data") {
		// Run the copied executable outside the checkout with no tools on PATH.
		let tool = temp("pupler-import");
		let executable = file_bytes(importer_exe());
		h_save_bytes(tool, j_value(executable), j_first(executable), 448);
		let isolated = obj("PATH", j_text(temp("no-tools")));
		let source = temp("old data/legacy.db");
		h_mkdir(h_dir(source));
		new_sql(source);
		sql("PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0");
		sql(h_cat3(
			"INSERT INTO users (name,username,password_hash,is_admin,created_at,updated_at) VALUES ('Test','test','",
			fixture_hash(), "',1,'2026-04-04T20:22:23.123Z','2026-04-04T20:22:23.123Z')"
		));
		sql("INSERT INTO files(path,content_type,filename,size_bytes,created_at) VALUES ('a.png','image/png','a.png',0,'2026-04-04T20:22:23Z')");
		sql(h_cat(
			"INSERT INTO receipts(store_name,currency,purchased_at,picture_file_id,created_at,updated_at) VALUES ",
			"('Market','EUR','2026-04-04T20:22:23Z',1,'2026-04-04T20:22:23Z','2026-04-04T20:22:23Z')"
		));
		let original = h_sha(source);
		let wal = h_cat(source, "-wal");
		let committed = h_sha(wal);
		let command = h_args(tool, "old data/legacy.db", 0, 0, 0, 0);
		let target = temp("old data/pupler.flexdb");
		check(h_status(run_test(command, "", isolated)) > 0 && !h_exists(target), "Published without the attachment");
		let image = favicon();
		let files = temp("old data/files");
		h_mkdir(files);
		h_save_bytes(h_join(files, "a.png"), j_value(image), j_first(image), 384);
		success(run_test(command, "", isolated));
		let digest = h_sha(target);
		check(h_status(run_test(command, "", isolated)) > 0, "Overwrote an existing destination");
		str_eq(h_sha(target), digest);
		let uploads = temp("custom uploads");
		check(!syscall(82, files, uploads, 0, 0, 0, 0), "Cannot move attachment directory");
		success(run_test(h_args(tool, source, imported_file(), uploads, 0, 0), "", isolated));
		unlink(h_join(uploads, "a.png"));
		str_eq(h_sha(source), original);
		str_eq(h_sha(wal), committed);
		close_sql();
		no_intermediate(".import-");
		check(file_mode(target) == 384 && file_mode(imported_file()) == 384, "Import permissions must be 0600");
		launch(target, 0, 0);
		cookie = login("test", "test-password");
		png_bytes("/api/receipts/1/picture", image);
		finish_case();
	}
	if begin_case("native / Flexscript source importer respects DATA_PATH and rejects unsafe migration paths") {
		let dir = temp("data");
		h_mkdir(dir);
		let source = h_join(dir, "pupler.db");
		let target = h_join(dir, "pupler.flexdb");
		new_sql(source);
		close_sql();
		let digest = h_sha(source);
		let settings = obj("DATA_PATH", j_text(dir));
		let command = h_args(importer_exe(), "--migrate", 0, 0, 0, 0);
		let obsolete = pair("DATA_PATH", j_text(dir), "DB_PATH", j_text(source));
		check(h_status(run_test(command, "", obsolete)) > 0 && !h_exists(target), "Ignored DB_PATH");
		let alias = temp("link.db");
		symlink(source, alias);
		check(h_status(convert(alias, target, 0)) > 0 && !h_exists(target), "Followed a source symlink");
		symlink(temp("missing"), target);
		check(h_status(run_test(command, "", settings)) > 0 && !h_exists(target), "Replaced a dangling symlink");
		unlink(target);
		// Running the importer in the bounded VM exhausted its instruction budget
		// even on this empty schema. Exercise the real source entry point.
		let compiler = h_getenv("FLEXSCRIPT_COMPILER");
		if !h_len(compiler) { compiler = "flexscript/build/flexscript"; }
		add(settings, "FLEXSCRIPT_LIB", j_text(h_absolute("flexscript/libs")));
		let args = h_args(h_absolute(compiler), "run", h_absolute("flex/import.flex"), "--migrate", 0, 0);
		success(run_test(args, "", settings));
		str_eq(h_sha(source), digest);
		check(h_exists(target) && !h_exists(imported_file()), "Incorrect migration directory");
		launch(target, 0, 0);
		finish_case();
	}
	if begin_case("native / SQLite same-instance migration retains credentials and OAuth rotation only on request") {
		seed_user(0);
		let secret = enc_base64url(random_bytes(32), 32);
		let token = m_cat("pupler_", secret);
		let refresh = m_cat("prfr_", enc_base64url(random_bytes(32), 32));
		let expires = dt_wall_ms() + 600000;
		sql(h_cat3("INSERT INTO user_sessions(user_id,token_hash,expires_at,created_at) VALUES (1,'",
			h_sha_bytes(secret, m_len(secret)), h_cat3("','", dt_iso(expires), "','2026-01-01 00:00:00')")));
		sql(h_cat3("INSERT INTO user_api_keys(user_id,name,key_hash,prefix,created_at) VALUES (1,'legacy','",
			h_sha_bytes(token, m_len(token)), "','pupler_','2026-01-01T00:00:00Z')"));
		sql("INSERT INTO oauth_clients VALUES ('client','Client','[]','2026-01-01T00:00:00Z')");
		sql("INSERT INTO oauth_grants VALUES ('grant','client',1,'products:read','https://pupler.example.test/mcp','2026-01-01T00:00:00Z',NULL,NULL)");
		sql(h_cat3("INSERT INTO oauth_tokens VALUES ('", h_sha_bytes(refresh, m_len(refresh)),
			"','grant','refresh','2099-01-01T00:00:00Z',NULL)"));
		close_sql();
		let settings = obj("PUBLIC_ORIGIN", j_text("https://pupler.example.test"));
		let fields = pair("grant_type", j_text("refresh_token"), "client_id", j_text("client"));
		add(fields, "refresh_token", j_text(refresh));
		let old = m_cat("pupler_session=", secret);
		let flex = m_cat("pupler_flex_session=", secret);
		check_import(0, 0);
		launch(imported_file(), settings, 0);
		session_check(old, 401);
		session_check(flex, 401);
		http("GET", "/api/auth/session", 0, bearer(token), 401);
		require_status(form("/oauth/token", fields, 0), 400);
		stop_server();
		let target = temp("same.flexdb");
		success(run_test(h_args(importer_exe(), "--same-instance", sqlite_file(), target, 0, 0), "", 0));
		launch(target, settings, 0);
		session_check(old, 200);
		let before = dt_wall_ms();
		let moved = request("GET", "/api/auth/session", 0, cookie_header(flex));
		require_status(moved, 200);
		str_eq(session_of(moved), old);
		let header = header_of(moved, "set-cookie");
		let start = h_find(header, "Max-Age=");
		check(start >= 0, "Migrated session lacks a lifetime");
		let age = m_number(header + start + m_len("Max-Age="));
		check(age >= (expires - dt_wall_ms()) / 1000 && age <= (expires - before) / 1000, "Session lifetime changed");
		http("GET", "/api/auth/session", 0, bearer(token), 200);
		require_status(form("/oauth/token", fields, 0), 200);
		require_status(form("/oauth/token", fields, 0), 400);
		finish_case();
	}
	if begin_case("native / SQLite migration preserves sparse IDs, sequence high water marks, credentials and relations") {
		new_sql(sqlite_file());
		sql(h_cat3(
			"INSERT INTO users (id,name,username,password_hash,is_admin,created_at,updated_at) VALUES (9,'Test','test','",
			fixture_hash(), "',1,'2026-04-04T20:22:23.123Z','2026-04-04T20:22:23.123Z')"
		));
		sql("INSERT INTO clients VALUES (41,'Example','#abcdef',NULL,'2026-04-04T20:22:23.123Z','2026-04-04T20:22:23.123Z')");
		sql(h_cat(
			"INSERT INTO projects(id,name,client_id,color,created_at,updated_at) VALUES (77,'Migrated',41,'#fedcba',",
			"'2026-04-04T20:22:23.123Z','2026-04-04T20:22:23.123Z')"
		));
		sql("UPDATE sqlite_sequence SET seq=123 WHERE name='projects'");
		close_sql();
		let original = h_sha(sqlite_file());
		check_import(0, 0);
		let target = imported_file();
		let destination = h_sha(target);
		check(h_status(convert(sqlite_file(), target, 0)) == 1, "Overwrote an existing import");
		str_eq(h_sha(target), destination);
		str_eq(h_sha(sqlite_file()), original);
		launch(target, 0, 0);
		cookie = login("test", "test-password");
		expect(get("/api/projects/77"), "client.name", j_text("Example"));
		expect(create("/api/projects", obj("name", j_text("Next"))), "id", j_number(124));
		finish_case();
	}
	if begin_case("native / SQLite migration preserves signed instants, rejects invalid ones and permits edits across 1970") {
		new_sql(sqlite_file());
		sql(h_cat3(
			"INSERT INTO users (id,name,username,password_hash,is_admin,created_at,updated_at) VALUES (1,'Test','test','",
			fixture_hash(), "',1,'0001-01-01T00:00:00.000Z','1970-01-01T00:00:02.000Z')"
		));
		sql(h_cat(
			"INSERT INTO projects(id,name,color,created_at,updated_at) VALUES (1,'Epoch','#abcdef',",
			"'1969-12-31T23:59:59.999Z','9999-12-31T23:59:59.999Z')"
		));
		sql(h_cat(
			"INSERT INTO time_entries(id,user_id,project_id,started_at,ended_at,created_at,updated_at) VALUES (1,1,1,",
			"'1969-12-31T23:59:58.000Z','1970-01-01T00:00:02.000Z','1969-12-31T23:59:58.000Z','1969-12-31T23:59:59.999Z')"
		));
		close_sql();
		let invalid = json("[\"1969-02-29T00:00:00Z\",\"0001-01-01T00:00:00+00:01\",\"9999-12-31T23:59:59-00:01\",\"not a date\"]");
		let bad = j_first(invalid);
		while bad {
			change_source(h_cat3("UPDATE time_entries SET started_at='", j_value(bad), "'"));
			check_import(1, "Invalid timestamp in started_at");
			bad = j_next(bad);
		}
		change_source("UPDATE time_entries SET started_at='1969-12-31T23:59:58.000Z'");
		check_import(0, 0);
		launch(imported_file(), 0, 0);
		cookie = login("test", "test-password");
		has(get("/api/projects/1"), json("{\"created_at\":\"1969-12-31T23:59:59.999Z\",\"updated_at\":\"9999-12-31T23:59:59.999Z\"}"));
		let period = json("{\"started_at\":\"1969-12-31T23:59:58.000Z\",\"ended_at\":\"1970-01-01T00:00:02.000Z\"}");
		has(get("/api/time-entries/1"), replace(period, "updated_at", j_text("1969-12-31T23:59:59.999Z")));
		expect(get("/api/time-report?from=1969-12-31T23:59:58.000Z&to=1970-01-01T00:00:02.000Z"), "total_seconds", j_number(4));
		let change = obj("description", j_text("Imported"));
		let edit = patch("/api/time-entries/1", change);
		has(edit, merge(period, change));
		check(dt_instant(text_at(edit, "updated_at")) > -1, "Imported version did not advance");
		restart();
		has(get("/api/time-entries/1"), merge(period, change));
		finish_case();
	}
	if begin_case("native / import failure leaves no destination and does not change the source") {
		h_save(sqlite_file(), "bad fixture");
		check_import(1, 0);
		str_eq(h_read(sqlite_file()), "bad fixture");
		finish_case();
	}
	if begin_case("native / FlexDB images support replacement, rollback, scoped gallery links and restart") {
		setup();
		let image = favicon();
		let large = extended_image(524288);
		let invalid = raw("rejected");
		create("/api/products", json("{\"is_perishable\":false,\"name\":\"Bread\",\"category\":\"Food\"}"));
		let picture = "/api/products/1/picture";
		require_status(upload_picture(picture, "kuva.png", "image/png", image), 200);
		http("GET", picture, 0, anonymous(), 401);
		require_status(upload_picture(picture, "script.svg", "image/svg+xml", invalid), 400);
		png_bytes(picture, image);
		require_status(upload_picture(picture, "large.png", "image/png", large), 200);
		expect(get("/api/products/1"), "picture_file.path", 0);
		create("/api/recipes", json("{\"name\":\"Breakfast\",\"is_active\":true}"));
		create("/api/recipes", json("{\"name\":\"Dinner\",\"is_active\":true}"));
		let gallery = "/api/recipes/1/pictures";
		let batch = picture_part(h_buffer(), "kuva.png", "image/png", image);
		picture_part(batch, "script.svg", "image/svg+xml", invalid);
		require_status(upload_parts(gallery, batch), 400);
		equal(get(gallery), j_array());
		batch = picture_part(h_buffer(), "kuva.png", "image/png", image);
		picture_part(batch, "large.png", "image/png", large);
		require_status(upload_parts(gallery, batch), 201);
		count_is(get(gallery), 2);
		api("DELETE", "/api/recipes/2/pictures/1", 0, 404);
		restart();
		png_bytes(picture, large);
		png_bytes(m_cat(gallery, "/1"), image);
		png_bytes(m_cat(gallery, "/2"), large);
		remove(picture);
		api("GET", picture, 0, 404);
		remove(m_cat(gallery, "/2"));
		count_is(j_get(get("/api/recipes/1"), "recipe_images"), 1);
		remove("/api/recipes/1");
		api("GET", m_cat(gallery, "/1"), 0, 404);
		finish_case();
	}
	if begin_case("native / import embeds older zero-size pictures, shares bytes safely and rejects symlinks, missing files and schema drift") {
		let image = favicon();
		let file = temp("files/pictures/a.png");
		new_sql(sqlite_file());
		sql(h_cat(
			"INSERT INTO files(path,content_type,filename,size_bytes,created_at) VALUES ('pictures/a.png','image/png',",
			"'original.png',0,'2026-10-10T18:20:00+03:00')"
		));
		sql(h_cat(
			"INSERT INTO products(name,category,is_perishable,picture_file_id,created_at,updated_at) VALUES ('Bread',",
			"'Food',0,1,'2026-10-10T18:20:00+03:00','2026-10-10T18:20:00+03:00')"
		));
		sql(h_cat(
			"INSERT INTO receipts(store_name,currency,purchased_at,picture_file_id,created_at,updated_at) VALUES ",
			"('Market','EUR','2026-10-10T18:20:00+03:00',1,'2026-10-10T18:20:00+03:00','2026-10-10T18:20:00+03:00')"
		));
		sql("INSERT INTO recipes(name,is_active,created_at,updated_at) VALUES ('Toast',1,'2026-10-10T18:20:00+03:00','2026-10-10T18:20:00+03:00')");
		sql("INSERT INTO recipe_images(recipe_id,file_id,created_at) VALUES (1,1,'2026-10-10T18:20:00+03:00')");
		close_sql();
		h_mkdir(h_dir(file));
		check_import(1, "Missing or unsafe");
		symlink(sqlite_file(), file);
		check_import(1, "Missing or unsafe");
		unlink(file);
		h_save_bytes(file, j_value(image), j_first(image), 384);
		change_source("ALTER TABLE users ADD COLUMN future_field TEXT");
		check_import(1, "users.future_field");
		change_source("ALTER TABLE users DROP COLUMN future_field; UPDATE files SET size_bytes = 12");
		check_import(1, "unexpected file size");
		change_source("UPDATE files SET size_bytes = 0");
		check_import(0, 0);
		check(file_mode(imported_file()) == 384, "Import permissions must be 0600");
		unlink(file);
		launch(imported_file(), 0, 0);
		let setup_reply = request("POST", "/api/auth/setup", credentials(), 0);
		require_status(setup_reply, 201);
		cookie = session_of(setup_reply);
		let product = get("/api/products/1");
		expect(product, "created_at", j_text("2026-10-10T15:20:00.000Z"));
		expect(product, "picture_file.size_bytes", j_number(j_first(image)));
		png_bytes("/api/products/1/picture", image);
		remove("/api/products/1/picture");
		restart();
		png_bytes("/api/receipts/1/picture", image);
		remove("/api/receipts/1");
		png_bytes("/api/recipes/1/pictures/1", image);
		remove("/api/recipes/1/pictures/1");
		equal(get("/api/recipes/1/pictures"), j_array());
		finish_case();
	}
	if begin_case("native / a cold backup reopens independently, carries files and sessions and never repairs the source") {
		setup();
		let source = db_file;
		let target = temp("restore.flexdb");
		let image = extended_image(350000);
		let fields = json("{\"is_perishable\":false,\"name\":\"Cold backup\",\"category\":\"Test\"}");
		create("/api/products", fields);
		require_status(upload_picture("/api/products/1/picture", "receipt.png", "image/png", image), 200);
		backup(source, target, 1);
		check(!h_exists(target), "Backed up an active database");
		stop_server();
		let original = file_bytes(source);
		backup(source, target, 0);
		check(file_mode(target) == 384, "Backup must be private");
		let saved = h_sha(target);
		backup(source, target, 1);
		backup(source, source, 1);
		str_eq(h_sha(target), saved);
		same_bytes(file_bytes(source), original);
		broken_backup("not a database", 14);
		broken_backup(j_value(original), j_first(original) - 7);
		launch(target, 0, 0);
		expect(get("/api/products/1"), "name", j_text("Cold backup"));
		png_bytes("/api/products/1/picture", image);
		expect(create("/api/products", replace(fields, "name", j_text("After"))), "id", j_number(2));
		stop_server();
		same_bytes(file_bytes(source), original);
		finish_case();
	}
	return 0;
}
