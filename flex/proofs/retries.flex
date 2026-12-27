import "../retries.flex";

reads nothing;
modifies nothing;
ensures result == old(!local || (!id && creating && local < 0 && local > -2147483648));
fn check_retry_alias(local, id, creating) {
	return retry_alias(local, id, creating);
}

reads nothing;
modifies nothing;
ensures (result > 0) == old(local >= -2147483647 && local < 0 && !deleted && actual > 0 && actual <= 9007199254740991);
ensures result == 0 || result == old(actual);
fn check_retry_resolved(local, actual, deleted) {
	return retry_resolved(local, actual, deleted);
}

reads nothing;
modifies nothing;
ensures result == old((!based && !supplied) || (supplied && matches && (!based || (target > 0 && target == previous))));
fn check_retry_revision(supplied, matches, based, target, previous) {
	return retry_revision(supplied, matches, based, target, previous);
}

// A secondary version must come from a different timer of the same
// owner, closed at the switch instant. The old version can precede 1970.
reads nothing;
modifies nothing;
ensures result == old(previous > 0 && started > 0 && previous != started && same_owner && joined &&
	before >= -62135596800000 && before < after && after <= 253402300799999);
fn check_retry_stopped(previous, started, same_owner, joined, before, after) {
	return retry_stopped(previous, started, same_owner, joined, before, after);
}

// Follow the exact stopped-row version through acknowledgement and the
// next write. A lost reply replays the saved revision even if current has
// changed. Neither the old version nor the new timer's version is needed.
requires previous > 0 && started > 0 && previous != started;
requires before >= -62135596800000 && before < after && after <= 253402300799999;
reads nothing;
modifies nothing;
ensures result == old(current == after);
fn check_switch_edit(previous, started, before, after, current, replay) {
	let recorded = retry_stopped(previous, started, 1, 1, before, after);
	assert recorded;
	let delivery = mono_sync_action(1, replay, 1);
	assert delivery == 0 || delivery == 1;
	let confirmed = mono_sync_ack(1, 1, 1, 200, recorded);
	let expected = before;
	if confirmed == 1 && mono_sync_rebase(0, 1, 0, previous, previous, expected == before) {
		expected = after;
	}
	assert expected == after;
	return retry_revision(1, expected == current, 0, previous, 0);
}

// Batch clients can refer to the switch receipt. The ID and version of
// the selected row must both agree, even when both clocks read the same.
requires previous > 0 && started > 0 && previous != started;
reads nothing;
modifies nothing;
ensures result == old((target == started && current == primary) || (target == previous && current == closed));
fn check_switch_dependency(previous, started, primary, closed, target, current) {
	if started == target { return retry_revision(1, primary == current, 1, target, started); }
	return retry_revision(1, closed == current, 1, target, previous);
}

reads nothing;
modifies nothing;
ensures result == old(changed && staged && !failed);
fn check_retry_commit(changed, staged, failed) {
	return retry_commit(changed, staged, failed);
}

// The action must allow a new write, the storage budget must admit it,
// and the receipt must stage before the app can accept the transaction.
reads nothing;
modifies nothing;
ensures !result || old(current && !recorded && changed && !failed && saved && count >= 0 && count < 10000);
ensures !result || old(used >= 0 && used <= 33292288 && size > 0 && size <= 261888);
fn check_retry_delivery(current, recorded, identical, changed, count, used, size, saved, failed) {
	let decision = mono_sync_action(current, recorded, identical);
	let charge = mono_sync_charge(count, used, size);
	let staged = mono_sync_can_stage(decision, current, count, count, charge) && saved;
	return retry_commit(changed, staged, failed);
}

// A committed receipt is still present on restart. A retired session
// cannot execute an old change even after generation cleanup.
reads nothing;
modifies nothing;
ensures result == 1;
fn check_retry_restart(committed, same, retired) {
	let active = !retired;
	let found = committed && active;
	let decision = mono_sync_action(active, found, same);
	assert (decision == 1) == (!committed && active);
	assert (decision == 0) == (active && committed && same);
	return 1;
}
