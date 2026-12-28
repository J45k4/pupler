import "http.flex";
import "http/server.flex";

// A private HTTP peer, driven by the test. Keeping the response pending
// lets a case exercise a second request at a deterministic point in time.
global peer = 0;
global peer_url = 0;
fn open_peer() {
	let port = free_port();
	peer = http_server_listen(m_number(port), 4194304, 8388608, 20000);
	check(peer, "Cannot start loopback fixture");
	peer_url = localhost(port);
	return peer_url;
}
fn peer_next(ms) {
	let code = http_server_next(peer);
	if !code {
		check(http_server_poll(peer, ms), "Error polling loopback fixture");
		code = http_server_next(peer);
	}
	if !code { return 0; }
	check(code == 200, "Invalid loopback request headers");
	code = http_server_receive(peer);
	if !code { return 0; }
	check(code == 200, "Invalid loopback request body");
	return http_server_request(peer);
}
fn peer_data(req) { return h_slice(http_server_body(peer), http_request_length(req)); }
fn respond(code, type, text) {
	let conn = http_server_current(peer);
	let ok = http_send_bytes(http_connection_fd(conn), 0, code, type, text, m_len(text), "Cache-Control: no-store\r\n");
	http_connection_close(conn);
	return check(ok, "Failed sending loopback response");
}
fn respond_json(body) { return respond(200, "application/json", j_encode(body)); }

fn await_peer(pending) {
	let deadline = net_now() + 10000;
	while net_now() < deadline {
		if pending {
			let state = http_client_step(pending);
			if state < 0 { check(0, http_client_error(pending)); }
			if state { check(0, m_cat("Unexpected early response ", m_int(http_client_status(pending)))); }
		}
		let req = peer_next(2);
		if req { return req; }
	}
	return check(0, "Loopback fixture did not receive a request");
}
