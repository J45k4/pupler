import "support/server.flex";

fn more(args, a, b, c, d, e) {
	if a { h_add(args, a); }
	if b { h_add(args, b); }
	if c { h_add(args, c); }
	if d { h_add(args, d); }
	if e { h_add(args, e); }
	return args;
}
fn cli(args, env, status) {
	let command = h_args(cli_exe(), 0, 0, 0, 0, 0);
	let i = 0;
	while i < h_count(args) {
		h_add(command, h_at(args, i));
		i = i + 1;
	}
	operation = h_cat("CLI ", h_at(args, 0));
	let proc = run_test(command, "", env);
	if h_status(proc) != status { check(0, h_cat("Unexpected CLI exit: ", h_err(proc))); }
	check(1, "");
	return pair("stdout", j_text(h_trim(h_out(proc))), "stderr", j_text(h_trim(h_err(proc))));
}
fn cli_env(url, config) {
	let env = json("{\"PUPLER_USERNAME\":\"test\",\"PUPLER_PASSWORD\":\"test-password\"}");
	if url { add(env, "PUPLER_BASE_URL", j_text(url)); }
	if config { add(env, "PUPLER_CONFIG_PATH", j_text(config)); }
	return env;
}
fn cli_json(result) { return json(text_at(result, "stdout")); }
fn cli_has(result, expected) { return contains_value(j_get(result, "stdout"), j_text(expected), 1); }

fn run_cli() {
	if begin_case("native / native CLI uses the standalone server with a revocable API key and protects output files") {
		setup();
		let config = temp("config.json");
		let key = create("/api/auth/api-keys", obj("name", j_text("CLI")));
		let vars = pair("PUPLER_CONFIG_PATH", j_text(config), "PUPLER_API_KEY", j_get(key, "key"));
		cli(h_args("--json", "config", "set-url", base, 0, 0), vars, 0);
		let saved = h_read(config);
		let invalid = json(h_cat(
			"[\"https://user:password@testing.invalid\",\"https://example.test/other\",\"http://localhost:90000\",",
			"\"https://example..test\",\"http://[::1].test\"]"
		));
		let url = j_first(invalid);
		while url {
			cli(h_args("--json", "config", "set-url", j_value(url), 0, 0), vars, 1);
			str_eq(h_read(config), saved);
			url = j_next(url);
		}
		let args = h_args("--json", "products", "create", "--name", "Juice", "--category");
		let product = cli_json(cli(more(args, "Drinks", "--is-perishable", "false", 0, 0), vars, 0));
		let id = ref_id(product);
		let bytes = h_read("flex/web/favicon.png");
		let size = h_file_size;
		h_save_bytes(temp("input.png"), bytes, size, 384);
		cli(h_add(h_args("--json", "products", "picture", "upload", id, "--file"), "input.png"), vars, 0);
		let download = h_add(h_args("--json", "products", "picture", "get", id, "--output"), "output.png");
		cli(download, vars, 0);
		let output = h_read(temp("output.png"));
		check(h_file_size == size && h_bytes(bytes, output, size), "Picture did not round-trip");
		h_save(temp("output.png"), "keep");
		cli(download, vars, 1);
		str_eq(h_read(temp("output.png")), "keep");
		remove(path_id("/api/auth/api-keys", key));
		let error = cli(h_args("--json", "products", "list", 0, 0, 0), vars, 1);
		check(!h_has(text_at(error, "stderr"), text_at(key, "key")), "Rejected key printed to stderr");
		h_save(config, "{\"custom\":true}");
		cli(h_args("--json", "config", "clear-url", 0, 0, 0), vars, 1);
		cli(h_args("--json", "config", "set-url", base, 0, 0), vars, 1);
		str_eq(h_read(config), "{\"custom\":true}");
		finish_case();
	}
	if begin_case("cli / documents inventory item linking in help output") {
		let help = cli(h_args("inventory-items", "update", "--help", 0, 0, 0), 0, 0);
		cli_has(help, "--product-id <integer|null>");
		cli_has(help, "--receipt-item-id <integer|null>");
		cli_has(help, "pupler-cli inventory-items update 7 --product-id 42");
		cli_has(help, "pupler-cli inventory-items update 7 --receipt-item-id null");
		cli_has(help, "--expires-at 2026-05-01T00:00:00.000Z");
		finish_case();
	}
	if begin_case("cli / creates todo cards and filters todos by their card") {
		seeded(0);
		let options = cli_env(base, 0);
		let created = cli(h_args("todo-lists", "create", "--json", "--name", "Home", 0), options, 0);
		let list = cli_json(created);
		expect(list, "role", j_number(2));
		expect(list, "hidden", j_boolean(0));
		let added = cli(
			h_add(h_args("todos", "create", "--json", "--todo-list-id", ref_id(list), "--title"), "Water plants"),
			options, 0
		);
		let todo = cli_json(added);
		expect(todo, "todo_list_id", j_get(list, "id"));
		let listed = cli(h_args("todos", "list", "--json", "--todo-list-id", ref_id(list), 0), options, 0);
		has(cli_json(listed), one(pair("id", j_get(todo, "id"), "title", j_text("Water plants"))));
		let updated = cli(h_args("todos", "update", ref_id(todo), "--json", "--status", "2"), options, 0);
		expect(cli_json(updated), "status", j_number(2));
		let hidden = cli(h_args("todo-lists", "update", ref_id(list), "--json", "--hidden", "true"), options, 0);
		expect(cli_json(hidden), "hidden", j_boolean(1));
		finish_case();
	}
	if begin_case("cli / creates and lists ingredients as JSON") {
		seeded(0);
		let created = cli(
			h_add(h_args("ingredients", "create", "--json", "--name", "Sausage", "--default-unit"), "pcs"),
			cli_env(base, 0), 0
		);
		let created_body = cli_json(created);
		expect(created_body, "name", j_text("Sausage"));
		expect(created_body, "default_unit", j_text("pcs"));
		let listed = cli(h_args("ingredients", "list", "--json", "--name", "sausage", 0), cli_env(base, 0), 0);
		let listed_body = cli_json(listed);
		count_is(listed_body, 1);
		expect(listed_body, "0.id", j_get(created_body, "id"));
		finish_case();
	}
	if begin_case("cli / creates and lists groups as JSON") {
		seeded(0);
		let created = cli(h_args("groups", "create", "--json", "--name", "Grocery", 0), cli_env(base, 0), 0);
		let created_body = cli_json(created);
		expect(created_body, "name", j_text("Grocery"));
		let listed = cli(h_args("groups", "list", "--json", "--name", "grocery", 0), cli_env(base, 0), 0);
		let listed_body = cli_json(listed);
		count_is(listed_body, 1);
		expect(listed_body, "0.id", j_get(created_body, "id"));
		finish_case();
	}
	if begin_case("cli / creates and lists users as JSON") {
		seeded(0);
		let created = cli(
			more(
				more(
					h_args("users", "create", "--json", "--name", "Alice", "--username"), "alice",
					"--email", "alice@example.com", "--password-hash", "hashed-password"
				),
				"--is-admin", "true", 0, 0, 0
			),
			cli_env(base, 0), 0
		);
		let created_body = cli_json(created);
		expect(created_body, "name", j_text("Alice"));
		expect(created_body, "username", j_text("alice"));
		expect(created_body, "email", j_text("alice@example.com"));
		expect(created_body, "password_hash", 0);
		expect(created_body, "is_admin", j_boolean(1));
		let listed = cli(h_args("users", "list", "--json", "--username", "alice", 0), cli_env(base, 0), 0);
		let listed_body = cli_json(listed);
		count_is(listed_body, 1);
		expect(listed_body, "0.id", j_get(created_body, "id"));
		finish_case();
	}
	if begin_case("cli / creates time projects and starts/stops time entries") {
		seeded(0);
		let user = cli(h_args("users", "create", "--json", "--name", "Alice", 0), cli_env(base, 0), 0);
		let user_body = cli_json(user);
		expect(user_body, "name", j_text("Alice"));
		let client = cli(
			more(h_args("clients", "create", "--json", "--name", "OpenAI", "--color"), "#6f5aa8", "--archived-at", "null", 0, 0),
			cli_env(base, 0), 0
		);
		let client_body = cli_json(client);
		expect(client_body, "name", j_text("OpenAI"));
		let project = cli(
			more(
				h_args("projects", "create", "--json", "--client-id", ref_id(client_body), "--name"),
				"Pupler", "--color", "#2d7c6f", "--archived-at", "null"
			),
			cli_env(base, 0), 0
		);
		let project_body = cli_json(project);
		expect(project_body, "name", j_text("Pupler"));
		expect(project_body, "client_id", j_get(client_body, "id"));
		let started = cli(
			more(
				h_args("time-entries", "start", "--json", "--user-id", ref_id(user_body), "--project-id"),
				ref_id(project_body), "--description", "Build timer", "--started-at",
				"2026-05-26T10:00:00.000Z"
			),
			cli_env(base, 0), 0
		);
		let started_body = cli_json(started);
		expect(started_body, "ended_at", j_nothing());
		expect(started_body, "user_id", j_get(user_body, "id"));
		let stopped = cli(
			h_args("time-entries", "stop", ref_id(started_body), "--json", "--ended-at", "2026-05-26T11:15:00.000Z"),
			cli_env(base, 0), 0
		);
		let stopped_body = cli_json(stopped);
		expect(stopped_body, "ended_at", j_text("2026-05-26T11:15:00.000Z"));
		let listed = cli(
			h_add(h_args("time-entries", "list", "--json", "--user-id", ref_id(user_body), "--project-id"), ref_id(project_body)),
			cli_env(base, 0), 0
		);
		let listed_body = cli_json(listed);
		count_is(listed_body, 1);
		expect(listed_body, "0.id", j_get(started_body, "id"));
		finish_case();
	}
	if begin_case("cli / merges projects from the CLI") {
		seeded(0);
		let keeper = create("/api/projects", json("{\"name\":\"puppybot\",\"color\":\"#2d7c6f\",\"archived_at\":null}"));
		let duplicate = create("/api/projects", json("{\"name\":\"puppybot\",\"color\":\"#6f5aa8\",\"archived_at\":null}"));
		let entry = create(
			"/api/time-entries",
			add(
				json("{\"started_at\":\"2026-05-26T08:00:00.000Z\",\"ended_at\":\"2026-05-26T09:00:00.000Z\"}"),
				"project_id", j_get(duplicate, "id")
			)
		);
		let merged = cli(h_args("projects", "merge", ref_id(keeper), "--json", "--source-id", ref_id(duplicate)), cli_env(base, 0), 0);
		let merged_body = cli_json(merged);
		expect(merged_body, "target.id", j_get(keeper, "id"));
		expect(merged_body, "moved_time_entry_count", j_number(1));
		expect(merged_body, "source_archived", j_boolean(1));
		expect(merged_body, "source_deleted", j_boolean(0));
		let moved = get(path_id("/api/time-entries", entry));
		expect(moved, "project_id", j_get(keeper, "id"));
		let help = cli(h_args("projects", "merge", "--help", 0, 0, 0), 0, 0);
		cli_has(help, "projects merge <keeper-id>");
		cli_has(help, "--source-id <integer>");
		finish_case();
	}
	if begin_case("cli / creates and lists products as JSON") {
		seeded(0);
		let ingredient = create("/api/ingredients", json("{\"name\":\"Milk\",\"default_unit\":\"pcs\"}"));
		let created = cli(
			more(
				more(
					h_args("products", "create", "--json", "--ingredient-id", ref_id(ingredient), "--name"),
					"Milk", "--category", "food", "--barcode", "6414893400012"
				),
				"--default-unit", "pcs", "--is-perishable", "true", 0
			),
			cli_env(base, 0), 0
		);
		let created_body = cli_json(created);
		expect(created_body, "name", j_text("Milk"));
		expect(created_body, "barcode", j_text("6414893400012"));
		expect(created_body, "ingredient_id", j_get(ingredient, "id"));
		let listed = cli(h_args("products", "list", "--json", "--barcode", "6414893400012", 0), cli_env(base, 0), 0);
		let listed_body = cli_json(listed);
		count_is(listed_body, 1);
		expect(listed_body, "0.id", j_get(created_body, "id"));
		finish_case();
	}
	if begin_case("cli / creates receipts and receipt items") {
		seeded(0);
		let product = create(
			"/api/products",
			json("{\"name\":\"Banana\",\"category\":\"food\",\"barcode\":\"123123\",\"default_unit\":\"pcs\",\"is_perishable\":true}")
		);
		let group = cli(h_args("groups", "create", "--json", "--name", "Grocery", 0), cli_env(base, 0), 0);
		let group_body = cli_json(group);
		let receipt = cli(
			more(
				more(
					h_args("receipts", "create", "--json", "--group-id", ref_id(group_body), "--store-name"),
					"Prisma", "--purchased-at", "2026-04-14T08:00:00Z", "--currency", "EUR"
				),
				"--total-amount", "5.4", 0, 0, 0
			),
			cli_env(base, 0), 0
		);
		let receipt_body = cli_json(receipt);
		expect(receipt_body, "group_id", j_get(group_body, "id"));
		expect(receipt_body, "group.name", j_text("Grocery"));
		let listed_receipts = cli(h_args("receipts", "list", "--json", "--group-id", ref_id(group_body), 0), cli_env(base, 0), 0);
		let listed_receipt_body = cli_json(listed_receipts);
		count_is(listed_receipt_body, 1);
		expect(listed_receipt_body, "0.id", j_get(receipt_body, "id"));
		let item = cli(
			more(
				more(
					h_args("receipt-items", "create", "--json", "--receipt-id", ref_id(receipt_body), "--product-id"),
					ref_id(product), "--quantity", "6", "--unit", "pcs"
				),
				"--unit-price", "0.9", "--line-total", "5.4", 0
			),
			cli_env(base, 0), 0
		);
		let item_body = cli_json(item);
		expect(item_body, "receipt_id", j_get(receipt_body, "id"));
		expect(item_body, "product_id", j_get(product, "id"));
		finish_case();
	}
	if begin_case("cli / creates and lists shopping list items with human-readable output") {
		seeded(0);
		let list = create("/api/shopping-lists", obj("name", j_text("Household")));
		let created = cli(
			more(
				more(
					h_args("shopping-list-items", "create", "--shopping-list-id", ref_id(list), "--name", "Light bulb"),
					"--quantity", "2", "--unit", "pcs", "--done"
				),
				"false", "--notes", "hall closet", 0, 0
			),
			cli_env(base, 0), 0
		);
		cli_has(created, "name:");
		cli_has(created, "Light bulb");
		cli_has(created, "hall closet");
		let listed = cli(
			h_args("shopping-list-items", "list", "--shopping-list-id", ref_id(list), "--done", "false"),
			cli_env(base, 0), 0
		);
		cli_has(listed, "notes");
		cli_has(listed, "hall closet");
		finish_case();
	}
	if begin_case("cli / uploads and downloads product pictures") {
		seeded(0);
		let product = create(
			"/api/products",
			json("{\"name\":\"Tomato\",\"category\":\"food\",\"barcode\":\"5566\",\"default_unit\":\"pcs\",\"is_perishable\":true}")
		);
		let upload_path = j_text(temp("tomato.png"));
		let output_path = j_text(temp("downloaded.png"));
		h_save_bytes(as_text(upload_path), h_unhex("09080706"), 4, 384);
		let uploaded = cli(h_args("products", "picture", "upload", ref_id(product), "--file", as_text(upload_path)), cli_env(base, 0), 0);
		cli_has(uploaded, "content_type:");
		let downloaded = cli(
			h_args("products", "picture", "get", ref_id(product), "--output", as_text(output_path)),
			cli_env(base, 0), 0
		);
		cli_has(downloaded, m_cat("Saved picture to ", as_text(output_path)));
		let bytes = h_read(as_text(output_path));
		check(h_file_size == 4 && h_bytes(bytes, h_unhex("09080706"), 4), "Downloaded bytes differ");
		finish_case();
	}
	if begin_case("cli / uses the base-url flag and exits non-zero on API errors") {
		seeded(0);
		let result = cli(h_args("--base-url", base, "products", "delete", "999999", 0), cli_env(0, 0), 1);
		contains_value(j_get(result, "stderr"), j_text("Resource not found"), 1);
		finish_case();
	}
	if begin_case("cli / stores the base URL in a CLI config file") {
		let config_path = j_text(temp("pupler-config.json"));
		let set_result = cli(h_args("config", "set-url", "http://example.test:7000", 0, 0, 0), cli_env(0, as_text(config_path)), 0);
		cli_has(set_result, "base_url:");
		cli_has(set_result, "http://example.test:7000/");
		let show_result = cli(h_args("config", "show", "--json", 0, 0, 0), cli_env(0, as_text(config_path)), 0);
		equal(cli_json(show_result), pair("base_url", j_text("http://example.test:7000/"), "config_path", config_path));
		finish_case();
	}
	if begin_case("cli / uses the configured base URL when no flag or env override is set") {
		seeded(0);
		let config_path = j_text(temp("pupler-config.json"));
		let configured = cli(h_args("config", "set-url", base, 0, 0, 0), cli_env(0, as_text(config_path)), 0);
		let listed = cli(h_args("ingredients", "list", "--json", 0, 0, 0), cli_env(0, as_text(config_path)), 0);
		equal(cli_json(listed), j_array());
		finish_case();
	}
	return 0;
}
