import "../costs.flex";

// The two price examples are on the low side of a half-cent. They retain
// their sub-millionth digits across the actual product and rate conversion.
requires out > 0;
requires readable_bytes(out, 16);
requires writable_bytes(out, 16);
reads bytes(out, 16);
modifies bytes(out, 16);
ensures result == old(out);
ensures load64(out) == 1024999 && load64(out + 8) == 70000000000;
fn check_weighted_cost(out) {
	return cost_product(out, 419000, 2446300, 100000);
}

requires out > 0;
requires readable_bytes(out, 16);
requires writable_bytes(out, 16);
reads bytes(out, 16);
modifies bytes(out, 16);
ensures result == old(out);
ensures load64(out) == -194999 && load64(out + 8) == -13696500000;
fn check_converted_cost(out) {
	return cost_product(out, 419000, -530500, 87727);
}

// Every representable two-word amount cancels its own discount, including
// the last fractional digit, before any rounding or grouping.
requires out > 0;
requires readable_bytes(out, 16);
requires writable_bytes(out, 16);
reads bytes(out, 16);
modifies bytes(out, 16);
ensures result == old(out);
ensures load64(out) == 0 && load64(out + 8) == 0;
fn check_cost_cancel(out, micros, tail) {
	cost_write(out, micros, tail);
	return cost_add(out, -micros, -tail);
}

requires out > 0;
requires readable_bytes(out, 16);
requires writable_bytes(out, 16);
requires tail >= 100000000000 && tail < 200000000000;
reads bytes(out, 16);
modifies bytes(out, 16);
ensures result == old(out);
ensures load64(out) == 1 && load64(out + 8) == old(tail - 100000000000);
fn check_cost_carry(out, tail) {
	return cost_normalize(out, 0, tail);
}

requires out > 0;
requires readable_bytes(out, 16);
requires writable_bytes(out, 16);
requires tail > 0 && tail < 100000000000;
reads bytes(out, 16);
modifies bytes(out, 16);
ensures result == old(out);
ensures load64(out) == 0 && load64(out + 8) == old(100000000000 - tail);
fn check_cost_borrow(out, tail) {
	cost_write(out, 1, 0);
	return cost_add(out, 0, -tail);
}

requires out > 0;
requires readable_bytes(out, 16);
requires load64(out) == 9007199254740991 && !load64(out + 8);
requires tail > 0 && tail < 100000000000;
reads bytes(out, 16);
modifies nothing;
ensures result == 0;
fn check_cost_overflow(out, tail) {
	return cost_add(out, 0, tail);
}

// Half cents round away from zero. The tail cannot tip a value that is
// still strictly below the threshold.
requires tail >= 0 && tail < 100000000000;
reads nothing;
modifies nothing;
ensures result == 1;
fn check_cost_threshold(tail) {
	let pos = cost_round(4999, tail, 1, 10000);
	let neg = cost_round(-4999, -tail, 1, 10000);
	let tie = cost_round(5000, tail, 1, 10000);
	let credit = cost_round(-5000, -tail, 1, 10000);
	assert pos == 0 && neg == 0 && tie == 1 && credit == -1;
	return 1;
}

// These totals differ by one low digit and straddle the exact weekly
// average rounding threshold of 0.005 / 7.
reads nothing;
modifies nothing;
ensures result == 1;
fn check_weekly_threshold() {
	let below = cost_round(714, 28571428571, 700, 1000000);
	let above = cost_round(714, 28571428572, 700, 1000000);
	let credit = cost_round(-714, -28571428572, 700, 1000000);
	assert below == 0 && above == 1 && credit == -1;
	return 1;
}
