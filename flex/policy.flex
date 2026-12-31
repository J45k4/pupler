// Pure decisions shared by the server and proofs/permissions.flex.

import "oauth/policy.flex";
import "monolith/permission-policy.flex";
import "monolith/sync-policy.flex";

fn policy_time_visible(actor, owner, is_admin) {
	return web_require_owner(actor, owner) || web_require_admin(actor, is_admin);
}

// Scope names are decoded before entering the policy. Only the admin flag
// can grant team time, even if a stored profile contains those bits.
fn policy_account(actor, is_admin, grants, all) {
	if !web_require_login(actor) || all <= 0 { return 0; }
	if is_admin == 1 { return all; }
	if grants < 0 || (grants & ~all) { return 0; }
	return grants & ~0x30000;
}

// Both wire formats normalize to viewer, contributor, editor and manager.
// The account must also allow the operation, including for a list manager.
fn policy_list(actor, list, member, member_list, rank, required, allowed) {
	return allowed && web_require_acl(actor, list, member, member_list, rank, required, 4);
}

// Normalize an explicit toggle to 1 (open) or 2 (done). Zero means that
// the request did not specify a valid toggle.
fn policy_toggle(eligible, fields, state) {
	return eligible && fields == 1 && (state == 1 || state == 2);
}

fn policy_location(actor, owner, is_admin, shared, edit) {
	if !edit && shared { return web_require_login(actor); }
	return web_require_admin(actor, is_admin) || web_require_owner(actor, owner);
}

fn policy_delegated(grant, account, is_admin) {
	if account < 0 { return 0; }
	return policy_effective(grant, is_admin) & account;
}

fn policy_project_move(actor, owner, is_admin, can_write_time) {
	return can_write_time && policy_time_visible(actor, owner, is_admin);
}

fn policy_connection(session, actor, owner, revoked) {
	return session && !revoked && web_require_owner(actor, owner);
}

// A release check is either unusable (0), current (1) or offers an upgrade (2).
// Times are monotonic milliseconds and invalid versions are negative.
fn policy_update_offer(checked, now, installed, latest) {
	if checked <= 0 || now < checked || now - checked >= 300000 { return 0; }
	if installed < 0 || latest < 0 { return 0; }
	if latest > installed { return 2; }
	return 1;
}

fn policy_update_start(actor, session, api_key, is_admin, enabled, same_origin, busy, offer, confirmed) {
	if !auth_session(actor, session, api_key, 1, is_admin) { return 403; }
	if !enabled { return 409; }
	if !same_origin { return 403; }
	if busy || offer != 2 { return 409; }
	if !confirmed { return 403; }
	return 202;
}

fn policy_retry_client(actor, owner, same_client) {
	return mono_sync_owner(actor, owner, same_client);
}

// A deletion receipt only carries the ID and success flag. Record snapshots
// require permission to see both the stored version and the current row.
fn policy_retry_result(deletion, snapshot, current) {
	return mono_sync_readable(deletion, snapshot, current);
}

// An upload URL allows a single PUT. Claiming or reading the resulting
// picture additionally requires the same authenticated grant.
fn policy_upload(live, active, can_write, consumed, uploaded) {
	if consumed || uploaded { return 0; }
	return live && active && can_write;
}

fn policy_pending_image(live, same_grant, consumed, uploaded) {
	return live && same_grant && !consumed && uploaded;
}

// Bits 0..15 are ordinary read/write pairs in oauth_scopes() order. Personal
// time uses bits 10/11. Only time has team equivalents, at bits 16/17.
// The server checks this mapping at startup. An invalid scope set is -1.
fn policy_effective(grant, is_admin) {
	if grant < 0 || grant > 0x3ffff { return 0; }
	if is_admin == 1 { return grant; }
	return grant & 0xffff;
}

// Consent, explicit grant edits and refresh scope requests are all-or-nothing.
// A team scope can satisfy a personal tool call, never a different consent.
fn policy_select(offered, selection, is_admin) {
	return mcp_select(policy_effective(offered, is_admin), selection);
}

// Explicit null (unassigned), another person and aggregate reports are team
// targets. Omitting user_id means the authenticated account, even for admins.
fn policy_team_target(actor, specified, target, all_users) {
	return actor <= 0 || all_users || (specified && target != actor);
}

// Only team time permissions imply personal ones. They never imply
// other permissions or permit granting a different scope at consent.
fn policy_audience(grant, is_admin, team) {
	let available = policy_effective(grant, is_admin);
	if team { return available; }
	return available | ((available & 0x30000) >> 6);
}

fn policy_team_scopes(required) {
	return (required & ~0xc00) | ((required & 0xc00) << 6);
}

// Each time tool advertises its primary and team schemes. Require the
// complete matching scheme, including any non-time permissions.
fn policy_registration(primary, count, alternate, account) {
	if primary < 0 || primary > 0x3ffff || (!!account == !!primary) { return 0; }
	let team = policy_team_scopes(primary);
	if team == primary { return count == 1; }
	return count == 2 && team == alternate;
}

fn policy_missing(grant, required, is_admin, team) {
	let available = policy_audience(grant, is_admin, team);
	if team { required = policy_team_scopes(required); }
	return mcp_missing_bits(available, required);
}

// Unlike the public get_account catalog entry, a dynamic permission check
// must always name a real scope. A failed name lookup returns zero.
fn policy_can(grant, required, is_admin) {
	return web_require_scope(policy_audience(grant, is_admin, 0), required);
}
