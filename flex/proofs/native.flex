// Exercise the compiled policy and the scope adapters alongside
// the symbolic proofs. The reference uses individual membership decisions.
import "../scopes.flex";
import "../costs.flex";
import "../paging.flex";
import "../retries.flex";

fn check_set(grant, admin) {
	let effective = grant;
	if !admin { effective = grant % 65536; }
	if policy_effective(grant, admin) != effective { return 0; }
	let bit = 1;
	while bit <= 0x20000 {
		let team = bit;
		if bit == 0x400 { team = 0x10000; }
		if bit == 0x800 { team = 0x20000; }
		let personal_missing = bit;
		let team_missing = team;
		if effective & bit { personal_missing = 0; }
		if effective & team { personal_missing = 0; team_missing = 0; }
		if policy_missing(grant, bit, admin, 0) != personal_missing || policy_missing(grant, bit, admin, 1) != team_missing { return 0; }
		if policy_can(grant, bit, admin) != !personal_missing || policy_select(grant, bit, admin) != (effective & bit) { return 0; }
		bit = bit * 2;
	}
	return 1;
}

fn check_scopes() {
	init_scopes();
	let mark = m_mark();
	let grant = 0;
	while grant < 262144 {
		let names = scope_names(oauth_scopes(), grant);
		if scope_mask(names) != grant || !check_set(grant, 0) || !check_set(grant, 1) {
			m_die(m_cat("Unexpected permissions for bit set ", m_int(grant)));
		}
		grant = grant + 1;
		if grant % 256 == 0 { m_reset(mark); }
	}
	return grant;
}

// Cover every remainder of a cent for two four-place inputs. The signs
// have independent expected results, including the exact half-cent.
fn check_cent_remainders() {
	let cost = m_take(16);
	let credit = m_take(16);
	let i = 0;
	while i < 1000000 {
		let up = i >= 500000;
		if money_product(100, i * 100, 10000) != up || money_product(100, -i * 100, 10000) != -up {
			m_die(m_cat("Unexpected rounding for remainder ", m_int(i)));
		}
		if !cost_product(cost, 100, i * 100, 100000) || !cost_product(credit, 100, -i * 100, 100000) ||
			cost_round(load64(cost), load64(cost + 8), 1, 10000) != up ||
			cost_round(load64(credit), load64(credit + 8), 1, 10000) != -up ||
			!cost_add(cost, load64(credit), load64(credit + 8)) || load64(cost) || load64(cost + 8) {
			m_die(m_cat("Unexpected spending total for remainder ", m_int(i)));
		}
		i = i + 1;
	}
	return i * 2;
}

// Exercise the real libc conversions at both calendar boundaries and on
// either side of the Unix epoch, including every negative remainder.
fn check_second(base, prefix) {
	let mark = m_mark();
	let n = 0;
	while n < 1000 {
		let ms = base + n;
		let text = m_cat(prefix, m_cat(pad(n, 3), "Z"));
		if !valid_instant(ms) || instant(text) != ms || !m_eq(iso(ms), text) {
			m_die(m_cat("Unexpected instant at ", text));
		}
		n = n + 1;
	}
	m_reset(mark);
	return n;
}

fn check_calendar_instants() {
	let total = check_second(-62135596800000, "0001-01-01T00:00:00.");
	total = total + check_second(-1000, "1969-12-31T23:59:59.");
	total = total + check_second(0, "1970-01-01T00:00:00.");
	return total + check_second(253402300799000, "9999-12-31T23:59:59.");
}

fn check_history_keys() {
	let day = -719162;
	while day <= 2932896 {
		let offset = (day + 719162) % 54;
		let first = day * 86400000 + offset;
		let last = (day + 1) * 86400000 - 1;
		if page_time(page_day(first)) != first || page_time(page_day(last)) != last || page_day(first) >= page_day(last) {
			m_die(m_cat("Unexpected Julian cursor on day ", j_signed(day)));
		}
		day = day + 1;
	}
	return day + 719162;
}

// Eight sparse IDs in three tied time groups. Use the bit set itself
// as the oracle, including each possible starting offset and page size.
fn check_listing(page, mask, offset, limit) {
	let remaining = mask;
	let i = 8;
	let skip = offset;
	while i && skip {
		i = i - 1;
		if remaining & (1 << i) {
			remaining = remaining - (1 << i);
			skip = skip - 1;
		}
	}
	let before = 0;
	let before_id = 0;
	let more = 1;
	while more {
		page_init(page, offset, limit);
		offset = 0;
		more = 0;
		i = 8;
		let emitted = 0;
		while i && !more {
			i = i - 1;
			let bit = 1 << i;
			let id = 7 + 3 * i;
			let ms = i / 3 - 1;
			if (mask & bit) && page_older(ms, id, before, before_id) {
				let action = page_offer(page, ms, id);
				if action < 0 { more = 1; }
				if action > 0 {
					if !(remaining & bit) || remaining >= 2 * bit { return 0; }
					remaining = remaining - bit;
					emitted = emitted + 1;
				}
			}
		}
		if more != !!remaining || (more && emitted != limit) || emitted > limit { return 0; }
		before = page_time(page_day(page_last_time(page)));
		before_id = page_last_id(page);
	}
	return !remaining;
}

fn check_listings() {
	let page = m_take(32);
	let n = 0;
	let mask = 0;
	while mask < 256 {
		let offset = 0;
		while offset <= 8 {
			let limit = 1;
			while limit <= 8 {
				m_assert(check_listing(page, mask, offset, limit), "Unexpected page traversal");
				n = n + 1;
				limit = limit + 1;
			}
			offset = offset + 1;
		}
		mask = mask + 1;
	}
	return n;
}

// Exercise all slots, including the last usable slot of a generation.
// Reusing a consumed ticket must fail without changing its fingerprint.
fn check_ledger() {
	let ticket = m_take(96);
	let count = 0;
	let used = 0;
	while count < 10000 {
		let hash = count * 3 + 1;
		let bound = mono_sync_bind(ticket, count + 1, -count - 1, 1, hash);
		store64(bound + 88, mono_sync_action(1, 0, 0));
		let charge = mono_sync_charge(count, used, 1);
		m_assert(mono_sync_claim(ticket, 1, count, count, charge), "Cannot stage sync receipt");
		m_assert(!mono_sync_claim(ticket, 1, count, count, charge) && load64(ticket + 72) == hash, "Reused sync ticket");
		used = charge;
		count = count + 1;
	}
	m_assert(!mono_sync_room(count, used) && !mono_sync_room(0, 33292289), "Sync receipt bounds");
	m_assert(mono_sync_charge(9999, 33292288, 261888) == 33554432, "Final sync receipt");
	return count;
}

fn main() {
	m_print(1, m_cat("Native signed cent remainders: ", m_cat(m_int(check_cent_remainders()), "\n")));
	m_print(1, m_cat("Native signed ISO millisecond round trips: ", m_cat(m_int(check_calendar_instants()), "\n")));
	m_print(1, m_cat("Native days with Julian cursor checks: ", m_cat(m_int(check_history_keys()), "\n")));
	m_print(1, m_cat("Native filtered page traversals: ", m_cat(m_int(check_listings()), "\n")));
	m_print(1, m_cat("Native offline ledger slots: ", m_cat(m_int(check_ledger()), "\n")));
	let sets = check_scopes();
	m_print(1, m_cat("Native scope sets checked for both roles and audiences: ", m_cat(m_int(sets), "\n")));
	return 0;
}
