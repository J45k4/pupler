fn round_div(n, divisor) {
	if n < 0 { return -((-n + divisor / 2) / divisor); }
	return (n + divisor / 2) / divisor;
}

// Inputs are signed millionths. The divisor is the number of millionths
// per target unit. The low part matters only at six decimal places.
fn money_round(micros, tail, divisor) {
	if divisor == 1 { return micros + (tail >= 500000); }
	return (micros + divisor / 2) / divisor;
}

fn money_magnitude(n) {
	if n < 0 { return -n; }
	return n;
}

fn money_signed(quantity, price, units) {
	if (quantity < 0) != (price < 0) { return -units; }
	return units;
}

fn money_low(quantity, price) {
	return (quantity % 1000000) * (price % 1000000);
}

// Split the operands at six decimal places. For magnitudes up to
// 2^53 - 1 the two partial products and their sum fit a signed word.
// Reject totals outside the same safe range as the JSON decimal parser.
fn money_micros(quantity, price, small) {
	let whole = quantity / 1000000;
	let fraction = quantity % 1000000;
	if whole && price > 9007199254740991 / whole { return -9007199254740992; }
	let micros = whole * price + fraction * (price / 1000000) + small / 1000000;
	let tail = small % 1000000;
	if micros > 9007199254740991 || (micros == 9007199254740991 && tail) { return -9007199254740992; }
	return micros;
}

fn money_product(quantity, price, divisor) {
	let q = money_magnitude(quantity);
	let p = money_magnitude(price);
	let small = money_low(q, p);
	let micros = money_micros(q, p, small);
	if micros == -9007199254740992 { return micros; }
	return money_signed(quantity, price, money_round(micros, small % 1000000, divisor));
}

// A zero request means use all remaining stock. A consumed row keeps
// its final quantity for restoration, but none is available to spend.
fn stock_available(quantity, consumed) {
	if consumed { return 0; }
	return quantity;
}

fn stock_remaining(available, requested) {
	if available <= 0 || requested < 0 { return -1; }
	if !requested || requested >= available { return 0; }
	return available - requested;
}
