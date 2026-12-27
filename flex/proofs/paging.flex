import "../paging.flex";

// Encode and decode every signed residue of the 54 ms period. The full
// calendar and the signed integer bounds are checked in invariants.smt2.
reads nothing;
modifies nothing;
ensures result == 1;
fn check_cursor_after_epoch(bits) {
	let r = bits & 15;
	let t0 = page_time(page_day(r));
	assert t0 == r;
	let t1 = page_time(page_day(r + 16));
	assert t1 == r + 16;
	let t2 = page_time(page_day(r + 32));
	assert t2 == r + 32;
	let t3 = page_time(page_day(r + 48));
	assert t3 == r + 48;
	return 1;
}

reads nothing;
modifies nothing;
ensures result == 1;
fn check_cursor_before_epoch(bits) {
	// Enumerate -63 through 0 in four ascending blocks. Subtracting a
	// constant keeps the input nibble visible to the word verifier.
	let r = bits & 15;
	let t0 = page_time(page_day(r - 15));
	assert t0 == r - 15;
	let t1 = page_time(page_day(r - 31));
	assert t1 == r - 31;
	let t2 = page_time(page_day(r - 47));
	assert t2 == r - 47;
	let t3 = page_time(page_day(r - 63));
	assert t3 == r - 63;
	return 1;
}

reads nothing;
modifies nothing;
ensures result == old(ms >= -62135596800000 && ms < 253402300800000 && id > 0 && (!before_id || ms < before || (ms == before && id < before_id)));
fn check_cursor_eligible(ms, id, before, before_id) {
	return page_older(ms, id, before, before_id);
}

requires id > 0 && before_id > 0;
reads nothing;
modifies nothing;
ensures result == old(id < before_id);
fn check_cursor_tie(ms, id, before_id) {
	let self = page_older(ms, id, ms, id);
	assert !self;
	return page_older(0, id, 0, before_id);
}

requires page > 0;
requires readable_bytes(page, 32);
requires writable_bytes(page, 32);
reads bytes(page, 32);
modifies bytes(page, 32);
ensures result == old(page);
ensures load64(page) == old(offset);
ensures load64(page + 8) == old(limit);
ensures load64(page + 16) == 0 && load64(page + 24) == 0;
fn check_cursor_init(page, offset, limit) {
	return page_init(page, offset, limit);
}

requires page > 0;
requires readable_bytes(page, 8);
requires writable_bytes(page, 8);
requires load64(page) > 0;
reads bytes(page, 8);
modifies bytes(page, 8);
ensures result == 0;
ensures load64(page) == old(load64(page) - 1);
fn check_cursor_skip(page, ms, id) {
	return page_offer(page, ms, id);
}

// Even the first match beyond the limit cannot overwrite the last key.
requires page > 0;
requires readable_bytes(page, 16);
requires !load64(page) && !load64(page + 8);
reads bytes(page, 16);
modifies nothing;
ensures result == -1;
fn check_cursor_full(page, ms, id) {
	return page_offer(page, ms, id);
}

requires page > 0;
requires readable_bytes(page, 32);
requires writable_bytes(page + 8, 24);
requires !load64(page) && load64(page + 8) > 0;
reads bytes(page, 32);
modifies bytes(page + 8, 24);
ensures result == 1;
ensures load64(page + 8) == old(load64(page + 8) - 1);
ensures load64(page + 16) == old(ms) && load64(page + 24) == old(id);
fn check_cursor_emit(page, ms, id) {
	let result = page_offer(page, ms, id);
	let last = page_last_time(page);
	let key = page_last_id(page);
	assert last == ms && key == id;
	return result;
}

requires offset >= 0 && offset <= 1000000;
requires returned >= 0 && returned <= 100000;
requires !more || returned > 0;
reads nothing;
modifies nothing;
ensures (result == 0) == !old(more);
ensures !old(more) || (result > old(offset) && result == old(offset + returned));
fn check_cursor_next(offset, returned, more) {
	return page_next_offset(offset, returned, more);
}

requires total >= 0 && total <= 1000000;
requires offset >= 0 && offset <= 1000000;
requires limit > 0 && limit <= 100000;
reads nothing;
modifies nothing;
ensures old(total >= offset + limit) || result == old(total);
ensures old(total < offset + limit) || result == old(offset + limit);
ensures (result > old(offset)) == old(offset < total);
fn check_offset_slice(total, offset, limit) {
	return page_stop(total, offset, limit);
}

requires day >= -719162 && day <= 2932896;
reads nothing;
modifies nothing;
ensures (result == -62135596800001) == old(day == 2932896);
ensures old(day == 2932896) || (result == old(day + 1) && result <= 2932896);
fn check_calendar_step(day) {
	return page_next_day(day);
}

// The day loop and its continuation use exactly the same predicate.
// No cursor can be published after the calendar's final day.
requires day >= -719162 && day <= 2932896;
reads nothing;
modifies nothing;
ensures result == old(day < 2932896 && from < to && midnight < to);
fn check_calendar_more(day, from, to, midnight) {
	let following = page_next_day(day);
	let end = to;
	if following != dt_invalid() { end = midnight; }
	return page_days_left(from, to, end);
}
