import "../intervals.flex";

// No nonnegative precondition. The parser sentinel is just below year 1.
reads nothing;
modifies nothing;
ensures result == old(ms >= -62135596800000 && ms <= 253402300799999);
fn check_valid_instant(ms) {
	let invalid = valid_instant(dt_invalid());
	let last = valid_instant(-1);
	assert !invalid && last;
	return valid_instant(ms);
}

reads nothing;
modifies nothing;
ensures result == old(start >= -62135596800000 && start < end && end <= 253402300799999);
fn check_valid_time_range(start, end) {
	return valid_time_range(start, end);
}

// A signed time entry is admitted on either side of the epoch. Dropping
// the negative part, or treating -1 as "absent", changes its duration.
requires start >= -62135596800000 && start < 0;
requires end >= 0 && end <= 253402300799999;
reads nothing;
modifies nothing;
ensures result == old(end - start);
fn check_epoch_interval(start, end) {
	let valid = valid_time_range(start, end);
	assert valid;
	let from = window_start(start);
	assert from == start;
	return dt_clip_ms(start, end, start, end);
}

reads nothing;
modifies nothing;
ensures result == old(start >= -62135596800000 && end < 253402300800000 && start < split && split < end);
fn check_split_allowed(start, split, end) {
	return split_allowed(start, split, end);
}

reads nothing;
modifies nothing;
ensures old(end <= start) || result == old(end - start);
ensures old(start < end) || result == 0;
fn check_elapsed_ms(start, end) {
	return elapsed_ms(start, end);
}

requires start < split && split < end;
reads nothing;
modifies nothing;
ensures result == 1;
fn check_halves(start, split, end) {
	let left = elapsed_ms(start, split);
	let right = elapsed_ms(split, end);
	assert left == split - start;
	assert right == end - split;
	return 1;
}

// Reconstruct the end from the start and the two differences above.
// This identity holds on all words, independent of the chosen epoch.
reads nothing;
modifies nothing;
ensures result == old(end);
fn check_partition(start, split, end) {
	let left = split - start;
	let right = end - split;
	let mid = start + left;
	assert mid == split;
	return mid + right;
}

// Replay every permitted split of the 8.064 second counterexample.
reads nothing;
modifies nothing;
ensures result == 8064;
fn check_split_duration(bits) {
	let cut = bits & 8191;
	if !split_allowed(0, cut, 8064) { return 8064; }
	return accumulate_ms(elapsed_ms(0, cut), elapsed_ms(cut, 8064));
}

// Move the cut before, through and beyond a fixed half-open window.
reads nothing;
modifies nothing;
ensures result == 1001;
fn check_split_window(bits) {
	let cut = (bits & 8191) + 1;
	let left = dt_clip_ms(0, cut, 3999, 5000);
	let right = dt_clip_ms(cut, 8193, 3999, 5000);
	return accumulate_ms(left, right);
}

requires total >= 0 && total <= 9007199254740991;
requires ms >= 0 && ms <= 315537897599999;
reads nothing;
modifies nothing;
ensures (result == -1) == old(total + ms > 9007199254740991);
ensures result == -1 || result == old(total + ms);
fn check_time_sum(total, ms) {
	return accumulate_ms(total, ms);
}

requires from >= -62135596800001 && from < 253402300800000;
reads nothing;
modifies nothing;
ensures result >= -62135596800000 && result < 253402300800000;
ensures old(from < -62135596800000) || result == old(from);
ensures old(from >= -62135596800000) || result == -62135596800000;
fn check_window_start(from) {
	return window_start(from);
}

requires previous >= -62135596800001 && previous < 253402300800000;
reads nothing;
modifies nothing;
ensures result == old(ms >= -62135596800000 && ms < 253402300800000 && (previous == -62135596800001 || (previous < ms && ms <= previous + 90000000)));
fn check_day_edge(previous, ms) {
	return day_edge(previous, ms);
}
