import "../amounts.flex";

// One millionth is the smallest stock unit. Omitting a quantity spends
// the whole row. A full consumption keeps the stored quantity for undo.
requires q > 0 && q <= 9007199254740991;
requires n >= 0 && n <= 9007199254740991;
reads nothing;
modifies nothing;
ensures result >= 0 && result <= old(q);
ensures (result == 0) == old(n == 0 || n >= q);
ensures !old(n > 0 && n < q) || result == old(q - n);
fn check_stock(q, n) {
	let value = stock_available(q, 0);
	return stock_remaining(value, n);
}

// The previous contract gives this exact difference for every partial
// consumption. Prove the inverse for every word, including those cases.
reads nothing;
modifies nothing;
ensures result == old(q);
fn check_stock_restore(q, n) {
	let rest = q - n;
	return stock_available(rest + n, 0);
}

requires q > 0 && q <= 9007199254740991;
requires n >= 0;
reads nothing;
modifies nothing;
ensures result == old(q);
fn check_stock_full(q, n) {
	let after = stock_available(q, 1);
	assert after == 0;
	let next = stock_remaining(after, n);
	assert next == -1;
	return stock_available(q, 0);
}

// Express a unit price as whole currency units plus a remainder. A positive
// remainder rounds up exactly at half a target unit. For all four receipt
// precisions the target contains an even number of millionths, so even the
// largest sub-millionth tail below the threshold cannot change the decision.
reads nothing;
modifies nothing;
ensures result == 1;
fn check_receipt_rounding(bits, tail) {
	let r = bits & 1048575;
	if r < 1000000 {
		let zero = money_round(r, tail, 1000000);
		assert zero == (r >= 500000);
	}
	if r < 10000 {
		let two = money_round(r, tail, 10000);
		assert two == (r >= 5000);
	}
	if r < 1000 {
		let three = money_round(r, tail, 1000);
		assert three == (r >= 500);
	}
	if r < 100 {
		let four = money_round(r, tail, 100);
		assert four == (r >= 50);
	}
	return 1;
}

requires micros >= 0 && micros < 9007199254740991;
requires tail >= 0 && tail < 1000000;
reads nothing;
modifies nothing;
ensures result == old(micros + (tail >= 500000));
fn check_millionth_rounding(micros, tail) {
	return money_round(micros, tail, 1);
}

// The exact product is expressed in trillionths. Check the original
// counterexample family over all possible remainders for one EUR cent.
reads nothing;
modifies nothing;
ensures result >= -5000000000 && result <= 5000000000;
fn check_cent_error(rem, sub) {
	let micro = rem & 16383;
	let tail = sub & 1048575;
	if micro >= 10000 || tail >= 1000000 { return 0; }
	return (money_round(micro, tail, 10000) * 10000 - micro) * 1000000 - tail;
}

// An exact unit quantity with every six-place price from 1 to 1.065535.
// This checks the production multiplication as well as the final rounding.
reads nothing;
modifies nothing;
ensures result >= -5000 && result <= 5000;
fn check_unit_price(bits) {
	// Rounding 1.004950 to four decimals first would turn it into a
	// half-cent tie, incorrectly charging 101 cents for one unit.
	let below = money_product(1000000, 1004950, 10000);
	assert below == 100;
	let price = 1000000 + (bits & 65535);
	let total = money_product(1000000, price, 10000);
	return total * 10000 - price;
}

// The magnitude calculation receives identical inputs for opposite prices.
// For any representable magnitude their signed contributions cancel.
requires q >= -9007199254740991 && q <= 9007199254740991;
requires p >= 1 && p <= 9007199254740991;
requires units >= 0 && units <= 9007199254740991;
reads nothing;
modifies nothing;
ensures result == 0;
fn check_discount(q, p, units) {
	let base = money_magnitude(p);
	let discount = money_magnitude(-p);
	assert base == p && base == discount;
	return money_signed(q, p, units) + money_signed(q, -p, units);
}

// Exercise both complete products across 65,536 weights, including half ties.
reads nothing;
modifies nothing;
ensures result == 0;
fn check_weighted_discount(bits) {
	let quantity = (bits & 65535) + 2000000;
	return money_product(quantity, 500000, 10000) + money_product(quantity, -500000, 10000);
}
