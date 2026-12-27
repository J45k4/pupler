import "core.flex";
import "auth/rate.flex";

global trusted_proxies = 0;
global rate_slots = 0;

fn address_text(family, bytes) {
	let value = m_take(48);
	return ffi_call(ffi_symbol(libc, "inet_ntop"), family, bytes, value, 48, 0, 0);
}

fn canonical_address(text) {
	let bytes = m_take(16);
	let parse = ffi_symbol(libc, "inet_pton");
	if ffi_call_i32(parse, 2, text, bytes, 0, 0, 0) == 1 { return address_text(2, bytes); }
	if ffi_call_i32(parse, 10, text, bytes, 0, 0, 0) == 1 { return address_text(10, bytes); }
	return 0;
}

fn init_limits() {
	trusted_proxies = j_object();
	let raw = h_getenv("TRUSTED_PROXY_IPS");
	if m_len(raw) > 8192 { return fail(400, "Too many proxy addresses."); }
	let part = first(split(raw, 44));
	while part {
		let value = trim(j_value(part));
		if m_len(value) {
			let address = canonical_address(value);
			if !address { return fail(400, "TRUSTED_PROXY_IPS must contain comma-separated IP addresses."); }
			put(trusted_proxies, address, boolean(1));
		}
		part = next(part);
	}
	rate_slots = auth_rate_table(512, 2);
	return 1;
}

// Only the registration and password rate limits use this value. The
// configured public origin is always independent of forwarding headers.
fn request_source() {
	let forwarded_for = web_request_header("x-forwarded-for");
	let addr = m_take(24);
	store64(addr, 16);
	if syscall(52, web_fd(), addr + 8, addr, 0, 0, 0) { return "unknown"; }
	let peer = address_text(2, addr + 12);
	if !peer { return "unknown"; }
	if !forwarded_for || !j_get(trusted_proxies, peer) { return peer; }
	let end = m_len(forwarded_for);
	while end > 0 {
		let start = end;
		while start && load8(forwarded_for + start - 1) != 44 { start = start - 1; }
		let candidate = canonical_address(trim(m_slice(forwarded_for + start, end - start)));
		if !candidate { return peer; }
		if !j_get(trusted_proxies, candidate) { return candidate; }
		end = start - 1;
	}
	return peer;
}

// Two independent counters per source, password failures and registrations.
fn request_rate() {
	return auth_rate_slot(rate_slots, request_source(), m_now(), 60000);
}
