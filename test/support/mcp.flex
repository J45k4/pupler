import "server.flex";

global mcp_token = 0;
global mcp_adapter = 0;
global client_offset = 0;

fn token_form(fields) { return form("/oauth/token", fields, 0); }
fn oauth_callback() { return "http://127.0.0.1:8080/return?keep=1"; }
fn oauth_state() { return "test &tok=é+#%"; }
fn oauth_resource() { return m_cat(base, "/mcp"); }
fn receipt_scopes() { return "receipts:read receipts:write products:read products:write"; }
fn register_client(uri, forward, types) {
	let input = pair("client_name", j_text("Test connector"), "redirect_uris", one(j_text(uri)));
	if types { add(input, "grant_types", types); }
	let headers = anonymous();
	if forward { add(headers, "X-Forwarded-For", j_text(forward)); }
	return request("POST", "/oauth/register", input, headers);
}
fn registration(types) {
	let registered = require_status(register_client(oauth_callback(), 0, types), 201);
	if types { expect(registered, "grant_types", types); }
	return registered;
}
fn challenge(verifier) {
	let hash = h_sha_bytes(verifier, m_len(verifier));
	return enc_base64url(h_unhex(hash), 32);
}
fn flow_params(client, scopes, verifier) {
	let values = json("{\"response_type\":\"code\",\"code_challenge_method\":\"S256\"}");
	add(values, "client_id", j_get(client, "client_id"));
	add(values, "redirect_uri", at(client, "redirect_uris.0"));
	add(values, "resource", j_text(oauth_resource()));
	add(values, "state", j_text(oauth_state()));
	add(values, "code_challenge", j_text(challenge(verifier)));
	if scopes { add(values, "scope", j_text(scopes)); }
	return values;
}
fn consent_start(params) {
	return request("GET", m_cat("/oauth/authorize?", encode_form(params)), 0, anonymous());
}
fn consent_prompt(location, session) {
	let headers = add(cookie_header(session), "Accept", j_text("application/json"));
	return request("GET", location, 0, headers);
}
fn pending_with(scopes, session, verifier, types) {
	if !verifier { verifier = enc_base64url(random_bytes(32), 32); }
	let params = flow_params(registration(types), scopes, verifier);
	let started = consent_start(params);
	require_status(started, 303);
	let location = header_of(started, "location");
	let consent = require_status(consent_prompt(location, session), 200);
	expect(consent, "request", j_text(param(location, "request")));
	expect(consent, "client_name", j_text("Test connector"));
	expect(consent, "redirect_uri", j_text(oauth_callback()));
	let redeem = pair("grant_type", j_text("authorization_code"), "code_verifier", j_text(verifier));
	add(redeem, "client_id", j_get(params, "client_id"));
	add(redeem, "resource", j_get(params, "resource"));
	add(redeem, "redirect_uri", j_get(params, "redirect_uri"));
	let approval = pair("request", j_get(consent, "request"), "csrf", j_get(consent, "csrf"));
	add(approval, "decision", j_text("allow"));
	let pending = pair("approval", approval, "redeem", redeem);
	add(pending, "params", params);
	add(pending, "location", j_text(location));
	add(pending, "scope", j_get(consent, "scope"));
	add(pending, "cookie", j_text(session));
	return pending;
}
fn pending_auth(scopes, session) { return pending_with(scopes, session, 0, 0); }
fn approval_fields(approval, scopes) {
	let fields = merge(approval, 0);
	if !m_len(scopes) { add(fields, "scope", j_text("")); }
	let value = j_first(j_split(scopes, 32));
	while value {
		add(fields, "scope", value);
		value = j_next(value);
	}
	return fields;
}
fn browser_auth(session) { return add(cookie_header(session), "Origin", j_text(base)); }
fn post_approval(approval, session, scopes) {
	return form("/oauth/authorize", approval_fields(approval, scopes), browser_auth(session));
}
fn approve(pending) {
	return post_approval(j_get(pending, "approval"), session_of(pending), text_at(pending, "scope"));
}
fn exchange_for(pending) {
	let approved = approve(pending);
	require_status(approved, 303);
	let url = header_of(approved, "location");
	str_eq(param(url, "state"), oauth_state());
	str_eq(param(url, "iss"), base);
	str_eq(param(url, "keep"), "1");
	let code = param(url, "code");
	check(m_len(code) > 0, "Missing authorization code");
	return replace(j_get(pending, "redeem"), "code", j_text(code));
}
fn redeem(pending) {
	let exchange = exchange_for(pending);
	let result = require_status(token_form(exchange), 200);
	let grant = replace(result, "client_id", j_get(exchange, "client_id"));
	return add(grant, "exchange", exchange);
}
fn authorize(scopes, session) { return redeem(pending_auth(scopes, session)); }
fn access(grant) { return text_at(grant, "access_token"); }
fn refresh_fields(grant) {
	let fields = pair("grant_type", j_text("refresh_token"), "client_id", j_get(grant, "client_id"));
	return add(fields, "refresh_token", j_get(grant, "refresh_token"));
}
fn grants(session) { return http("GET", "/api/auth/connections", 0, cookie_header(session), 200); }
fn connection_path(connection) { return m_cat("/api/auth/connections/", as_text(j_get(connection, "id"))); }

// This protocol client intentionally uses HTTP and JSON only. The optional
// official SDK test provides an independent consumer of the same transport.
fn rpc_headers(token) {
	let headers = bearer(token);
	add(headers, "Accept", j_text("application/json, text/event-stream"));
	return add(headers, "MCP-Protocol-Version", j_text("2025-11-25"));
}
fn rpc_message(method, params) {
	let msg = pair("jsonrpc", j_text("2.0"), "method", j_text(method));
	return add(msg, "params", params);
}
fn rpc(token, method, params) {
	let msg = add(rpc_message(method, params), "id", j_number(1));
	let reply = request("POST", "/mcp", msg, rpc_headers(token));
	operation = method;
	if code_of(reply) == 200 {
		expect(reply, "body.jsonrpc", j_text("2.0"));
		expect(reply, "body.id", j_number(1));
	}
	return reply;
}
// The optional SDK runner supplies a subprocess. Keep access tokens inside
// the fixture's pipes. The raw client still checks transport-level failures.
fn sdk_request(token, method, params) {
	if !external_client { external_client = spawn_test(mcp_adapter, 0, 0); }
	let msg = pair("url", j_text(oauth_resource()), "token", j_text(token));
	add(msg, "method", j_text(method));
	add(msg, "params", params);
	h_trigger(external_client, h_cat(j_encode(msg), "\n"));
	let end = net_now() + 12000;
	while net_now() < end {
		if h_pump(external_client, 3) { check(0, h_cat("SDK client exited: ", h_err(external_client))); }
		let line = h_out(external_client) + client_offset;
		let size = h_len(line);
		if size && load8(line + size - 1) == 10 {
			client_offset = client_offset + size;
			store64(checks + 8, load64(checks + 8) + 1);
			return json(line);
		}
	}
	return check(0, "MCP SDK client timed out");
}
fn initialize(token) {
	let params = json("{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"Pupler native tests\",\"version\":\"1\"}}");
	let data = require_status(rpc(token, "initialize", params), 200);
	expect(data, "result.protocolVersion", j_text("2025-11-25"));
	expect(data, "result.serverInfo.name", j_text("pupler"));
	kind_is(at(data, "result.capabilities.tools"), 4);
	http("POST", "/mcp", rpc_message("notifications/initialized", j_object()), rpc_headers(token), 202);
	if mcp_adapter { expect(sdk_request(token, "initialize", j_object()), "name", j_text("pupler")); }
	return j_get(data, "result");
}
fn list_tools(token) {
	let tools = at(require_status(rpc(token, "tools/list", j_object()), 200), "result.tools");
	if mcp_adapter {
		let advertised = j_get(sdk_request(token, "tools/list", j_object()), "tools");
		equal(project_values(advertised, "name"), project_values(tools, "name"));
		equal(project_values(advertised, "_meta.securitySchemes"), project_values(tools, "_meta.securitySchemes"));
		equal(project_values(advertised, "annotations"), project_values(tools, "annotations"));
	}
	return tools;
}
fn tool(token, name, args) {
	if !args { args = j_object(); }
	let reply = rpc(token, "tools/call", pair("name", j_text(name), "arguments", args));
	operation = m_cat("MCP ", name);
	return reply;
}
fn mcp_with(name, args, token) {
	let data = 0;
	if mcp_adapter {
		if !args { args = j_object(); }
		operation = m_cat("SDK ", name);
		data = sdk_request(token, "tools/call", pair("name", j_text(name), "arguments", args));
	} else { data = j_get(require_status(tool(token, name, args), 200), "result"); }
	let result = j_get(data, "structuredContent");
	if !result || j_value(j_get(data, "isError")) { check(0, show(at(data, "content.0.text"))); }
	kind_is(result, 4);
	return result;
}
fn mcp(name, args) { return mcp_with(name, args, mcp_token); }
fn rejected_result(token, name, args) {
	let data = require_status(tool(token, name, args), 200);
	expect(data, "result.isError", j_boolean(1));
	return j_get(data, "result");
}
fn rejected_with(name, args, token) { return text_at(rejected_result(token, name, args), "content.0.text"); }
fn rejected(name, args) { return rejected_with(name, args, mcp_token); }
fn forbidden(token, name, args, scope) {
	let reply = tool(token, name, args);
	let data = require_status(reply, 403);
	equal(data, pair("error", j_text("insufficient_scope"), "scope", j_text(scope)));
	check(h_has(header_of(reply, "www-authenticate"), h_cat3("scope=\"", scope, "\"")), "Missing scope challenge");
	return 1;
}
fn rest_get(path, session) { return http("GET", m_cat("/api/", path), 0, cookie_header(session), 200); }
fn connect_mcp(scopes) {
	let grant = authorize(scopes, cookie);
	mcp_token = access(grant);
	initialize(mcp_token);
	return grant;
}
fn new_key() { return h_hex(random_bytes(16), 16); }
fn receipt_input(key) {
	let fields = json("{\"store_name\":\"Test shop\",\"purchased_at\":\"2026-09-26T12:30:00Z\",\"currency\":\"EUR\",\"total_amount\":5}");
	let product = json("{\"name\":\"Milk\",\"category\":\"food\",\"default_unit\":\"pcs\",\"is_perishable\":true}");
	let line = json("{\"quantity\":2,\"unit\":\"pcs\",\"unit_price\":2.5,\"line_total\":5}");
	add(line, "new_product", product);
	add(fields, "lines", one(line));
	return add(fields, "idempotency_key", j_text(key));
}
fn flour_refs(other) {
	let ingredient = create("/api/ingredients", obj("name", j_text("Flour")));
	let different = create("/api/ingredients", obj("name", j_text(other)));
	let fields = json("{\"name\":\"Wheat flour\",\"category\":\"food\",\"is_perishable\":false}");
	let product = create("/api/products", add(fields, "ingredient_id", j_get(ingredient, "id")));
	let refs = pair("ingredientId", j_get(ingredient, "id"), "otherIngredientId", j_get(different, "id"));
	return add(refs, "productId", j_get(product, "id"));
}
fn tool_message(name, args) {
	let msg = rpc_message("tools/call", pair("name", j_text(name), "arguments", args));
	return add(msg, "id", j_number(1));
}
fn race_tool(token, name, args) {
	return race("POST", "/mcp", tool_message(name, args), rpc_headers(token), 2);
}
fn one_tool_winner(results) {
	let winner = 0;
	let reply = j_first(results);
	while reply {
		let data = require_status(reply, 200);
		if at(data, "result.structuredContent") {
			check(!winner, "More than one concurrent tool call succeeded");
			winner = at(data, "result.structuredContent");
		} else { expect(data, "result.isError", j_boolean(1)); }
		reply = j_next(reply);
	}
	check(winner, "No concurrent tool call succeeded");
	return winner;
}
fn private_visibility(token, method, id) {
	let members = j_get(mcp_with(method, obj("list_id", id), token), "members");
	kind_is(members, 3);
	let member = j_first(members);
	while member {
		expect(member, "hidden", 0);
		member = j_next(member);
	}
	return 1;
}

fn ping(token, status) { return require_status(rpc(token, "ping", j_object()), status); }

fn prepare_image(token) {
	return mcp_with("prepare_receipt_image_upload", json("{\"filename\":\"original.png\",\"content_type\":\"image/png\"}"), token);
}

fn scope_change(grant, scopes, session, status) {
	return http("PATCH", connection_path(grant), obj("scope", j_text(scopes)), cookie_header(session), status);
}
