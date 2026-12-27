import "monolith/sync-policy.flex";
import "datetime/math.flex";

// Only a creation can introduce a temporary ID. PATCH, DELETE and stopping
// a timer refer to a record that must already exist.
fn retry_alias(local, id, creating) {
	if !local { return 1; }
	return !id && creating && mono_sync_local(local);
}

// Only a live, typed result may supply the ID of an earlier creation.
fn retry_resolved(local, actual, deleted) {
	if !mono_sync_local(local) || deleted || actual <= 0 || actual > 9007199254740991 { return 0; }
	return mono_sync_reference(0, 1, local, local, actual);
}

fn retry_revision(supplied, matches, based, target, previous) {
	return mono_sync_version(supplied, matches, based, target > 0 && target == previous);
}

// A switch receipt may identify a second row only when this transaction
// closed that timer at the new start and advanced its own version.
fn retry_stopped(previous, started, same_owner, joined, before, after) {
	return previous > 0 && started > 0 && previous != started && same_owner && joined &&
		dt_valid(before) && dt_valid(after) && before < after;
}

// The outer transaction may commit only after staging the receipt.
fn retry_commit(changed, staged, failed) {
	return changed && staged && !failed;
}
