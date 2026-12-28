import "support/authenticator.flex";

fn run_passkeys() {
	if begin_case("native / passkey enrollment, signed login, challenge use, counters and session revocation") {
		setup();
		let key = passkey();
		let first = key_options();
		expect(first, "rp.id", j_text("127.0.0.1"));
		enroll(replace(key, "origin", j_text("https://other.invalid")), first, 400);
		enroll(key, first, 400);
		let saved = enroll(key, key_options(), 201);
		expect(saved, "transports", one(j_text("internal")));
		expect(get("/api/auth/passkeys"), "0.public_key", 0);
		let proof = signed_login(key, 1, 1);
		let session = session_of(verify_login(proof, 200));
		verify_login(proof, 400);
		key_login(key, 1, 401);
		verify_login(signed_login(key, 2, 0), 401);
		key_login(key, 2, 200);
		session_check(session, 200);
		remove("/api/auth/passkeys/1");
		session_check(session, 401);
		key_login(key, 3, 401);
		finish_case();
	}
	if begin_case("native / the configured public origin binds HTTPS cookies, OAuth metadata, invitations and multiple passkey algorithms") {
		let site = "https://pupler.example.test:8443";
		setup_with(obj("PUBLIC_ORIGIN", j_text(m_cat(site, "/"))));
		let reply = request("POST", "/api/auth/login", credentials(), obj("Origin", j_text(site)));
		require_status(reply, 200);
		check(h_has(header_of(reply, "set-cookie"), "Secure"), "HTTPS session lacks Secure");
		let forged = obj("X-Forwarded-Host", j_text("other.invalid"));
		let metadata = http("GET", "/.well-known/oauth-authorization-server", 0, forged, 200);
		expect(metadata, "issuer", j_text(site));
		expect(metadata, "token_endpoint", j_text(m_cat(site, "/oauth/token")));
		other_member();
		let invite = create("/api/users/2/invite", j_object());
		check(h_starts(text_at(invite, "url"), m_cat(site, "/invite/")), "Wrong public invitation URL");
		let keys = j_array();
		let alg = j_first(json("[-7,-257,-8]"));
		while alg {
			let device = authenticator(as_int(alg), site, "pupler.example.test");
			let options = key_options();
			expect(options, "rp.id", j_text("pupler.example.test"));
			enroll(device, options, 201);
			add(keys, 0, device);
			alg = j_next(alg);
		}
		stop_server();
		launch(db_file, obj("PUBLIC_ORIGIN", j_text(site)), 0);
		let device = j_first(keys);
		while device {
			verify_login(signed_login(device, 1, 0), 401);
			key_login(device, 1, 200);
			device = j_next(device);
		}
		finish_case();
	}
	if begin_case("passkeys / admins create single-use invite links that replace earlier ones") {
		seeded(0);
		let user = invite_person("Invited", "invited");
		let first = invite_path(user);
		let info = http("GET", first, 0, anonymous(), 200);
		expect(info, "user", json("{\"name\":\"Invited\",\"username\":\"invited\"}"));
		kind_is(j_get(invite_options(first), "challenge"), 2);
		http("POST", m_cat(first, "/verify"), obj("response", j_object()), anonymous(), 400);
		let second = invite_path(user);
		http("GET", first, 0, anonymous(), 404);
		http("GET", second, 0, anonymous(), 200);
		http("POST", indexed("/api/users", user, "/invite"), j_object(), anonymous(), 401);
		api("POST", "/api/users/99999/invite", j_object(), 404);
		finish_case();
	}
	if begin_case("passkeys / passkey login rejects unknown challenges and credentials") {
		seeded(0);
		let id = j_get(login_options(), "challenge_id");
		kind_is(id, 2);
		let proof = pair("challenge_id", id, "response", obj("id", j_text("nope")));
		verify_login(proof, 401);
		verify_login(proof, 400);
		finish_case();
	}
	if begin_case("passkeys / an invite registers a passkey, logs in and cannot be used again") {
		seeded(0);
		let user = invite_person("Invited", "invited");
		let path = invite_path(user);
		let options = invite_options(path);
		let device = passkey();
		let data = attestation(device, options);
		let signup = request("POST", m_cat(path, "/verify"), data, anonymous());
		let registered = require_status(signup, 200);
		matches(registered, "user", pair("id", j_get(user, "id"), "username", j_text("invited")));
		expect(session_check(session_of(signup), 200), "user.id", j_get(user, "id"));
		http("GET", path, 0, anonymous(), 404);
		http("POST", m_cat(path, "/options"), j_object(), anonymous(), 404);
		http("POST", m_cat(path, "/verify"), attestation(passkey(), options), anonymous(), 404);
		register_invite(invite_path(user), passkey(), 200);
		finish_case();
	}
	if begin_case("passkeys / passkey login creates a session and tracks the signature counter") {
		seeded(0);
		let user = invite_person("Invited", "invited");
		let key = passkey();
		register_invite(invite_path(user), key, 200);
		let logged_in = key_login(key, 5, 200);
		expect(logged_in, "body.user.id", j_get(user, "id"));
		expect(session_check(session_of(logged_in), 200), "user.id", j_get(user, "id"));
		key_login(key, 5, 401);
		key_login(key, 6, 200);
		finish_case();
	}
	if begin_case("passkeys / passkeys signed for another origin or relying party are rejected") {
		seeded(0);
		let path = invite_path(invite_person("Invited", "invited"));
		let wrong = j_text("https://evil.example");
		register_invite(path, replace(passkey(), "origin", wrong), 400);
		register_invite(path, replace(passkey(), "domain", j_text("evil.example")), 400);
		let key = passkey();
		register_invite(path, key, 200);
		key_login(replace(key, "origin", wrong), 1, 401);
		key_login(replace(key, "domain", j_text("evil.example")), 1, 401);
		let foreign = authenticator(-7, "https://evil.example", "evil.example");
		key_login(replace(foreign, "id", j_get(key, "id")), 1, 401);
		finish_case();
	}
	if begin_case("passkeys / concurrent registrations with one invite create a single passkey") {
		seeded(0);
		let user = invite_person("Invited", "invited");
		let path = invite_path(user);
		let options = invite_options(path);
		let verify = m_cat(path, "/verify");
		let pending = h_vec();
		let first = attestation(passkey(), options);
		let second = attestation(passkey(), options);
		h_add(pending, start_request("POST", verify, first, anonymous()));
		h_add(pending, start_request("POST", verify, second, anonymous()));
		one_winner(collect(pending), 200, 404);
		count_is(get(indexed("/api/users", user, "/passkeys")), 1);
		finish_case();
	}
	if begin_case("passkeys / users remove their own passkeys and sessions started with them end") {
		seeded(0);
		let user = invite_person("Invited", "invited");
		let phone = passkey();
		let phone_session = session_of(register_invite(invite_path(user), phone, 200));
		let laptop = passkey();
		let laptop_session = session_of(register_invite(invite_path(user), laptop, 200));
		let auth = cookie_header(laptop_session);
		let listed = http("GET", "/api/auth/passkeys", 0, auth, 200);
		count_is(listed, 2);
		expect(listed, "0.transports", one(j_text("internal")));
		expect(listed, "0.public_key", 0);
		expect(listed, "0.credential_id", 0);
		let path = path_id("/api/auth/passkeys", item(listed, 0));
		count_is(get("/api/auth/passkeys"), 0);
		api("DELETE", path, 0, 404);
		http("DELETE", path, 0, auth, 204);
		session_check(phone_session, 401);
		session_check(laptop_session, 200);
		key_login(phone, 1, 401);
		key_login(laptop, 1, 200);
		http("DELETE", path_id("/api/auth/passkeys", item(listed, 1)), 0, auth, 409);
		finish_case();
	}
	if begin_case("passkeys / admins list and remove a user's passkeys, including the last one") {
		seeded(0);
		let user = invite_person("Invited", "invited");
		let key = passkey();
		let session = session_of(register_invite(invite_path(user), key, 200));
		let auth = cookie_header(session);
		let path = indexed("/api/users", user, "/passkeys");
		let listed = get(path);
		count_is(listed, 1);
		http("GET", path, 0, auth, 403);
		let target = path_id(path, item(listed, 0));
		http("DELETE", target, 0, auth, 403);
		let wrong = h_cat3("/api/users/", m_int(id_of(user) + 1), "/passkeys");
		api("DELETE", path_id(wrong, item(listed, 0)), 0, 404);
		remove(target);
		session_check(session, 401);
		key_login(key, 1, 401);
		finish_case();
	}
	if begin_case("passkeys / users with a password can remove their last passkey") {
		seeded(0);
		let user = create("/api/users", json("{\"name\":\"Pw\",\"username\":\"pw\",\"password\":\"pw-password\"}"));
		let session = session_of(register_invite(invite_path(user), passkey(), 200));
		let password = login("pw", "pw-password");
		let headers = cookie_header(password);
		let keys = http("GET", "/api/auth/passkeys", 0, headers, 200);
		http("DELETE", path_id("/api/auth/passkeys", item(keys, 0)), 0, headers, 204);
		session_check(session, 401);
		session_check(password, 200);
		finish_case();
	}
	if begin_case("passkeys / signed-in users add passkeys from settings and log in with them") {
		seeded(0);
		let key = passkey();
		let options = key_options();
		expect(options, "user.name", j_text("test"));
		expect(options, "excludeCredentials", j_array());
		let added = enroll(key, options, 201);
		has(added, json("{\"transports\":[\"internal\"],\"last_used_at\":null}"));
		expect(added, "public_key", 0);
		expect(key_login(key, 1, 200), "body.user.username", j_text("test"));
		let second = key_options();
		equal(project_values(j_get(second, "excludeCredentials"), "id"), one(j_get(key, "id")));
		enroll(passkey(), second, 201);
		count_is(get("/api/auth/passkeys"), 2);
		finish_case();
	}
	if begin_case("passkeys / adding a passkey rejects replays, foreign origins, other users' challenges and API keys") {
		seeded(0);
		let key = passkey();
		let first = key_options();
		enroll(key, first, 201);
		enroll(key, first, 400);
		enroll(key, key_options(), 409);
		enroll(replace(passkey(), "origin", j_text("https://evil.example")), key_options(), 400);
		let path = invite_path(invite_person("Invited", "invited"));
		let other = cookie_header(session_of(register_invite(path, passkey(), 200)));
		let stolen = attestation(passkey(), key_options());
		http("POST", "/api/auth/passkeys", stolen, other, 400);
		let api_key = create("/api/auth/api-keys", obj("name", j_text("k")));
		http("POST", "/api/auth/passkeys/options", j_object(), bearer(text_at(api_key, "key")), 403);
		http("POST", "/api/auth/passkeys/options", j_object(), anonymous(), 401);
		finish_case();
	}
	if begin_case("native / single-use passkey invites, replacement and prevention of accidental lockout") {
		setup();
		let guest = create("/api/users", json("{\"name\":\"Guest\",\"username\":\"guest\"}"));
		let old = invite_path(guest);
		let path = invite_path(guest);
		api("GET", old, 0, 404);
		expect(http("GET", path, 0, anonymous(), 200), "user.name", j_text("Guest"));
		let signup = register_invite(path, passkey(), 200);
		expect(signup, "body.user.id", j_number(2));
		api("GET", path, 0, 404);
		let auth = cookie_header(session_of(signup));
		http("POST", "/api/users/1/invite", j_object(), auth, 403);
		http("DELETE", "/api/auth/passkeys/1", 0, auth, 409);
		remove("/api/users/2/passkeys/1");
		session_check(session_of(signup), 401);
		finish_case();
	}
	if begin_case("native / import supports a passkey-only account and never transfers sessions, invitations or API keys") {
		let site = "https://pupler.example.test";
		let key = authenticator(-7, site, "pupler.example.test");
		let secret = enc_base64url(random_bytes(32), 32);
		let digest = h_sha_bytes(secret, m_len(secret));
		let token = m_cat("pupler_", secret);
		let hashed_key = h_sha_bytes(token, m_len(token));
		new_sql(sqlite_file());
		sql(h_cat(
			"INSERT INTO users (id,name,username,is_admin,created_at,updated_at) VALUES (9,'Passkey user','test',1,",
			"'2026-01-01T00:00:00Z','2026-01-01T00:00:00Z')"
		));
		let fields = h_cat3(text_at(key, "id"), "','", text_at(key, "public"));
		sql(h_cat3(
			"INSERT INTO passkeys (user_id,credential_id,public_key,counter,transports,created_at) VALUES (9,'",
			fields, "',1,'[]','2026-01-01T00:00:00Z')"
		));
		sql(h_cat3(
			"INSERT INTO user_sessions(user_id,token_hash,expires_at,created_at) VALUES (9,'", digest,
			"','2099-01-01T00:00:00Z','2026-01-01T00:00:00Z')"
		));
		sql(h_cat3(
			"INSERT INTO user_invites(user_id,token_hash,expires_at,created_at) VALUES (9,'", digest,
			"','2099-01-01T00:00:00Z','2026-01-01T00:00:00Z')"
		));
		sql(h_cat3(
			"INSERT INTO user_api_keys(user_id,name,key_hash,prefix,created_at) VALUES (9,'old','",
			hashed_key, "','pupler_','2026-01-01T00:00:00Z')"
		));
		close_sql();
		let path = temp("pupler.flexdb");
		success(convert(sqlite_file(), path, 0));
		launch(path, obj("PUBLIC_ORIGIN", j_text(site)), 0);
		session_check(m_cat("pupler_flex_session=", secret), 401);
		api("GET", m_cat("/api/auth/invites/", secret), 0, 404);
		http("GET", "/api/auth/session", 0, bearer(token), 401);
		key_login(key, 1, 401);
		expect(key_login(key, 2, 200), "body.user.id", j_number(9));
		finish_case();
	}
	return 0;
}
