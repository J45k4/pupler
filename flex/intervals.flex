import "datetime/math.flex";

// Shared by the SQLite importer and REST writes. Only the calendar bounds
// distinguish a valid signed instant from the parser's failure sentinel.
fn valid_instant(ms) { return dt_valid(ms); }

fn valid_time_range(start, end) {
	return valid_instant(start) && valid_instant(end) && start < end;
}

// All boundaries and totals stay in milliseconds until the response is built.
fn split_allowed(start, split, end) {
	return dt_valid(start) && dt_valid(end) && start < split && split < end;
}

fn elapsed_ms(start, end) {
	if end <= start { return 0; }
	return end - start;
}

fn accumulate_ms(total, ms) {
	if total < 0 || ms < 0 || total > 9007199254740991 - ms { return -1; }
	return total + ms;
}

// An omitted lower bound is outside the calendar. -1 is a real instant,
// one millisecond before 1970, and must survive unchanged.
fn window_start(from) {
	if from == dt_invalid() { return dt_invalid() + 1; }
	return from;
}

fn day_edge(previous, ms) {
	return dt_valid(ms) && (previous == dt_invalid() || (previous < ms && ms - previous <= 90000000));
}
