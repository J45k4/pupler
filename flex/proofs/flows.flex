import "permissions.flex";
import "amounts.flex";
import "costs.flex";
import "intervals.flex";
import "paging.flex";
import "retries.flex";

// Each root composes production decisions. State passed to the next step
// represents the flags read back after a successful transaction. The native
// HTTP suite exercises those writes, including rollback, replay and restart.

// A cached entry may describe its previous owner. Re-check the caller's
// current authority over both versions before returning that snapshot.
reads nothing;
modifies nothing;
ensures result == old(actor > 0 && actor == origin && same_client &&
	(is_admin == 1 || (snapshot_owner == actor && current_owner == actor)));
fn retry_time_access(actor, origin, same_client, is_admin, snapshot_owner, current_owner) {
	if !policy_retry_client(actor, origin, same_client) { return 0; }
	let snapshot = policy_time_visible(actor, snapshot_owner, is_admin);
	let current = policy_time_visible(actor, current_owner, is_admin);
	return policy_retry_result(0, snapshot, current);
}

// Without a live pending request, its browser session and explicit consent,
// no selection can become a grant. Even on success the intersection of the
// offer, the form and the current role is a hard ceiling.
reads nothing;
modifies nothing;
ensures !result || old(now >= 0 && expires > now && !issued && !consumed && local_resource);
ensures !result || old(actor > 0 && actor == owner && session && !api_key && same_origin && same_session && csrf_ok && registered && allow);
ensures !result || (result == old(selection) && (result & ~old(offered)) == 0);
ensures old(is_admin) == 1 || !(result & 0x30000);
fn consent_ceiling(now, expires, consumed, issued, local_resource, actor, owner, session, api_key, same_origin, same_session,
	csrf_ok, registered, allow, offered, selection, is_admin) {
	let phase = oauth_phase(auth_live(now, expires), consumed, issued, local_resource);
	if !auth_browser(actor, session, api_key, same_origin) { return 0; }
	let bound = oauth_consent_bound(phase, actor, owner, same_session, csrf_ok, registered);
	if oauth_decision(bound, allow, !allow) != 2 { return 0; }
	return policy_select(offered, selection, is_admin);
}

// A replay only revokes the grant when it is still live and properly bound.
// Revocation blocks every way to issue, rotate or use its credentials.
reads nothing;
modifies nothing;
ensures result == 1;
fn refresh_replay(owner, exists, local_resource, revoked, live, matching_client, specified, matching_resource) {
	let active = oauth_active_grant(owner, exists, local_resource, revoked);
	let fresh = oauth_refresh(live, 1, active, matching_client, specified, matching_resource, 0);
	let reuse = oauth_refresh(live, 1, active, matching_client, specified, matching_resource, 1);
	assert fresh == 0 || fresh == 1;
	assert reuse == -fresh;
	if reuse == -1 {
		let remaining = oauth_active_grant(owner, exists, local_resource, 1);
		let access = oauth_bearer(1, 1, remaining);
		let refresh = oauth_refresh(1, 1, remaining, 1, 0, 1, 0);
		let exchange = oauth_exchange(2, remaining, owner, owner, 1, 1, 1, 1, 1);
		let upload = policy_upload(1, remaining, 1, 0, 0);
		let edit = policy_connection(1, owner, owner, 1);
		assert !access && !refresh && !exchange && !upload && !edit;
	}
	return 1;
}

reads nothing;
modifies nothing;
ensures result == 1;
fn one_use_upload(live, active, can_write, consumed, uploaded, same_grant) {
	let put = policy_upload(live, active, can_write, consumed, uploaded);
	let claim = policy_pending_image(live, same_grant, consumed, uploaded);
	assert !(put && claim);
	if put {
		let second = policy_upload(live, active, can_write, consumed, 1);
		let staged = policy_pending_image(live, same_grant, consumed, 1);
		assert !second && staged == !!same_grant;
	}
	let second_put = policy_upload(live, active, can_write, 1, uploaded);
	let second_claim = policy_pending_image(live, same_grant, 1, uploaded);
	assert !second_put && !second_claim;
	return 1;
}

// Checking a tool's required scopes one by one is equivalent to requiring
// the whole set. This holds for arbitrary pairs of sets, so it composes.
reads nothing;
modifies nothing;
ensures result == 0;
fn compound_requirements(grant, a, b, is_admin, team) {
	let first = policy_missing(grant, a, is_admin, team);
	let second = policy_missing(grant, b, is_admin, team);
	return (first | second) ^ policy_missing(grant, a | b, is_admin, team);
}

// Toggle any write bits. No read requirement can change. Check the reverse
// as well, including team scope substitution and compound requirements.
requires (grant & ~0x3ffff) == 0;
reads nothing;
modifies nothing;
ensures result == 0;
fn independent_read_write(grant, changes, required, is_admin, team) {
	let before = policy_missing(grant, required, is_admin, team);
	let writes = policy_missing(grant ^ (changes & 0x2aaaa), required, is_admin, team);
	let reads_changed = policy_missing(grant ^ (changes & 0x15555), required, is_admin, team);
	return ((before ^ writes) & 0x15555) | ((before ^ reads_changed) & 0x2aaaa);
}

// Removing any combination of permissions and/or demoting the owner cannot
// turn an unmet requirement into an allowed one.
requires (grant & ~0x3ffff) == 0;
reads nothing;
modifies nothing;
ensures result == 0;
fn narrowing_never_expands(grant, keep, required, is_admin, demote, team) {
	let before = policy_missing(grant, required, is_admin, team);
	let after = policy_missing(grant & keep, required, is_admin == 1 && !demote, team);
	return before & ~after;
}

// Only personal targets have the personal bit as an alternative. Every
// other target requires both the team bit and a live administrator role.
reads nothing;
modifies nothing;
ensures result == old((grant & ~0x3ffff) == 0 &&
	((is_admin == 1 && ((write && (grant & 0x20000)) || (!write && (grant & 0x10000)))) ||
	(actor > 0 && !all_users && (!specified || target == actor) && ((write && (grant & 0x800)) || (!write && (grant & 0x400))))));
fn time_audience(grant, is_admin, actor, specified, target, all_users, write) {
	let team = policy_team_target(actor, specified, target, all_users);
	let required = 0x400;
	if write { required = 0x800; }
	return !policy_missing(grant, required, is_admin, team);
}

// Model permissions as a set of usable tool requirements. For a team
// target remove both personal time bits before adding the team alternatives.
spec fn usable_permissions(grant, is_admin, team) {
	let bits = spec_effective(grant, is_admin);
	if team { bits = bits & ~0xc00; }
	if bits & 0x10000 { bits = bits | 0x400; }
	if bits & 0x20000 { bits = bits | 0x800; }
	return bits;
}

// Even a zero-scope operation such as get_account needs a live bearer and
// grant. For every other operation the whole required set must be usable.
reads nothing;
modifies nothing;
ensures result == old(now >= 0 && now < expires && access && owner > 0 && exists && local_resource && !revoked &&
	(required & ~usable_permissions(grant, is_admin, all_users || (specified && target != owner))) == 0);
fn bearer_authority(now, expires, access, owner, exists, local_resource, revoked, grant, is_admin, required, specified, target, all_users) {
	let active = oauth_active_grant(owner, exists, local_resource, revoked);
	if !oauth_bearer(auth_live(now, expires), access, active) { return 0; }
	let team = policy_team_target(owner, specified, target, all_users);
	return !policy_missing(grant, required, is_admin, team);
}

// The SDK's alternatives must agree with the independent missing-scope
// calculation for every grant, caller role, registered tool and audience.
reads nothing;
modifies nothing;
ensures result == 1;
fn catalog_authority(grant, primary, count, alternate, account, is_admin, team) {
	if !policy_registration(primary, count, alternate, account) { return 1; }
	let available = policy_audience(grant, is_admin, team);
	let first = mcp_allows(available, primary, account);
	let second = count == 2 && mcp_allows(available, alternate, account);
	let permitted = first || second;
	if team && count == 2 { permitted = second; }
	let missing = policy_missing(grant, primary, is_admin, team);
	assert permitted == !missing;
	return 1;
}
