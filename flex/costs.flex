import "amounts.flex";

// An unrounded spending amount occupies two words. One stores signed
// millionths, the other the remaining 11 digits (six from multiplication
// and five from currency conversion). Both words have the same sign.
fn cost_write(out, micros, tail) {
	store64(out, micros);
	store64(out + 8, tail);
	return out;
}

// Rates are 100000 for the original currency and 87727 for USD to EUR.
// Scale just the remainder so no intermediate exceeds a signed word.
fn cost_product(out, quantity, price, rate) {
	let q = money_magnitude(quantity);
	let p = money_magnitude(price);
	let small = money_low(q, p);
	let micros = money_micros(q, p, small);
	if micros == -9007199254740992 { return 0; }
	let part = ((micros % 100000) * 1000000 + small % 1000000) * rate;
	let high = micros / 100000 * rate + part / 100000000000;
	return cost_write(out, money_signed(quantity, price, high), money_signed(quantity, price, part % 100000000000));
}

// Carry at most one unit. Borrow a unit when a discount leaves the
// fractional part on the opposite side of zero from the whole part.
fn cost_normalize(out, high, low) {
	if low >= 100000000000 || (high < 0 && low > 0) {
		low = low - 100000000000;
		high = high + 1;
	} else if low <= -100000000000 || (high > 0 && low < 0) {
		low = low + 100000000000;
		high = high - 1;
	}
	let magnitude = money_magnitude(high);
	if magnitude > 9007199254740991 || (magnitude == 9007199254740991 && low) { return 0; }
	return cost_write(out, high, low);
}

fn cost_add(out, micros, tail) {
	return cost_normalize(out, load64(out) + micros, load64(out + 8) + tail);
}

// The divisor is even for both cents and averages. Once the multiplied
// tail has contributed its whole millionths, no smaller remainder can
// change which side of the midpoint the exact amount falls on.
fn cost_round(micros, tail, factor, divisor) {
	if factor == 1 { return round_div(micros, divisor); }
	let remainder = (micros % divisor) * factor + (tail * factor) / 100000000000;
	return micros / divisor * factor + round_div(remainder, divisor);
}
