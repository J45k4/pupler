import "amounts.flex";
import "datetime/math.flex";

// The public cursor uses Julian days with nine decimal places. There are
// exactly 625 nanodays per 54 ms. Both products fit a signed 64-bit word
// across the supported calendar and the JSON parser's numeric range.
fn page_day(ms) {
	return 2440587500000000 + round_div(ms * 625, 54);
}

fn page_time(day) {
	return round_div((day - 2440587500000000) * 54, 625);
}

// A zero ID marks the beginning. An ID-only listing uses time zero for
// both keys so that it has the same strict tie breaker as history.
fn page_older(ms, id, before_ms, before_id) {
	return dt_valid(ms) && id > 0 && (!before_id || ms < before_ms || (ms == before_ms && id < before_id));
}

// Only offer eligible rows, in descending key order. Preserve the final
// emitted key until a further match confirms there is another page.
fn page_init(page, offset, limit) {
	store64(page, offset);
	store64(page + 8, limit);
	store64(page + 16, 0);
	store64(page + 24, 0);
	return page;
}

fn page_offer(page, ms, id) {
	let skip = load64(page);
	if skip {
		store64(page, skip - 1);
		return 0;
	}
	let room = load64(page + 8);
	if !room { return -1; }
	store64(page + 8, room - 1);
	store64(page + 16, ms);
	store64(page + 24, id);
	return 1;
}

fn page_last_time(page) { return load64(page + 16); }
fn page_last_id(page) { return load64(page + 24); }

fn page_next_offset(offset, returned, more) {
	if !more { return 0; }
	return offset + returned;
}

// A plain offset page is the half-open slice [offset, stop).
fn page_stop(total, offset, limit) {
	return dt_earlier(total, offset + limit);
}

// A report may end on the final supported date. There is then no next
// midnight to resolve. Its last window ends at the requested instant.
fn page_next_day(day) {
	if !dt_valid_day(day + 1) { return dt_invalid(); }
	return day + 1;
}

fn page_days_left(from, to, start) {
	return from < to && start < to;
}
