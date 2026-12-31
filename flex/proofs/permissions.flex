// Check the actual server functions. The FlexDB schema extension cannot
// parse inline contracts, so these proof roots import the policy directly.
import "../policy.flex";

reads nothing;
modifies nothing;
ensures result == old(actor > 0 && (owner == actor || is_admin == 1));
fn check_time_visible(actor, owner, is_admin) {
	return policy_time_visible(actor, owner, is_admin);
}

reads nothing;
modifies nothing;
ensures result == old(allowed && actor > 0 && member == actor && list > 0 && member_list == list &&
	required >= 1 && required <= rank && rank <= 4);
fn check_list(actor, list, member, member_list, rank, required, allowed) {
	return policy_list(actor, list, member, member_list, rank, required, allowed);
}

reads nothing;
modifies nothing;
ensures old(actor > 0 && all > 0) || result == 0;
ensures !old(actor > 0 && all > 0 && is_admin == 1) || result == old(all);
ensures old(is_admin == 1) || !(result & 0x30000);
ensures old(is_admin == 1) || (result & ~old(grants)) == 0;
ensures old(is_admin == 1 || (grants >= 0 && !(grants & ~all))) || result == 0;
ensures !old(actor > 0 && all > 0 && is_admin != 1 && grants >= 0 && !(grants & ~all)) || result == old(grants & ~0x30000);
fn check_account(actor, is_admin, grants, all) {
	return policy_account(actor, is_admin, grants, all);
}

reads nothing;
modifies nothing;
ensures result == old(eligible && fields == 1 && state >= 1 && state <= 2);
fn check_toggle(eligible, fields, state) {
	return policy_toggle(eligible, fields, state);
}

reads nothing;
modifies nothing;
ensures result == old(actor > 0 && (actor == owner || is_admin == 1 || (shared && !edit)));
fn check_location(actor, owner, is_admin, shared, edit) {
	return policy_location(actor, owner, is_admin, shared, edit);
}

reads nothing;
modifies nothing;
ensures result == old(can_write && actor > 0 && (actor == owner || is_admin == 1));
fn check_project_move(actor, owner, is_admin, can_write) {
	return policy_project_move(actor, owner, is_admin, can_write);
}

reads nothing;
modifies nothing;
ensures (result & ~old(account)) == 0 && (result & ~old(grant)) == 0;
ensures old(is_admin) == 1 || !(result & 0x30000);
ensures !old(grant < 0 || grant > 0x3ffff || account < 0) || result == 0;
ensures !old(grant >= 0 && grant <= 0x3ffff && account >= 0 && is_admin == 1) || result == old(grant & account);
ensures !old(grant >= 0 && grant <= 0x3ffff && account >= 0 && is_admin != 1) || result == old(grant & account & 0xffff);
fn check_delegated(grant, account, is_admin) {
	return policy_delegated(grant, account, is_admin);
}

reads nothing;
modifies nothing;
ensures result == old(session && actor > 0 && actor == owner && !revoked);
fn check_connection(session, actor, owner, revoked) {
	return policy_connection(session, actor, owner, revoked);
}

reads nothing;
modifies nothing;
ensures (result == 2) == old(checked > 0 && now >= checked && now - checked < 300000 &&
	installed >= 0 && latest > installed);
ensures (result == 1) == old(checked > 0 && now >= checked && now - checked < 300000 &&
	latest >= 0 && latest <= installed);
fn check_update_offer(checked, now, installed, latest) {
	return policy_update_offer(checked, now, installed, latest);
}

reads nothing;
modifies nothing;
ensures (result == 202) == old(actor > 0 && session && !api_key && is_admin == 1 &&
	enabled && same_origin && !busy && offer == 2 && confirmed);
fn check_update_start(actor, session, api_key, is_admin, enabled, same_origin, busy, offer, confirmed) {
	return policy_update_start(actor, session, api_key, is_admin, enabled, same_origin, busy, offer, confirmed);
}

reads nothing;
modifies nothing;
ensures result == old(actor > 0 && actor == owner && same_client);
fn check_retry_client(actor, owner, same_client) {
	return policy_retry_client(actor, owner, same_client);
}

reads nothing;
modifies nothing;
ensures result == old(deletion == 1 || (snapshot == 1 && current == 1));
fn check_retry_result(deletion, snapshot, current) {
	return policy_retry_result(deletion, snapshot, current);
}

reads nothing;
modifies nothing;
ensures result == old(live && active && can_write && !consumed && !uploaded);
fn check_upload(live, active, can_write, consumed, uploaded) {
	return policy_upload(live, active, can_write, consumed, uploaded);
}

reads nothing;
modifies nothing;
ensures result == old(live && same_grant && !consumed && uploaded);
fn check_pending_image(live, same_grant, consumed, uploaded) {
	return policy_pending_image(live, same_grant, consumed, uploaded);
}

spec fn spec_effective(grant, is_admin) {
	if grant & ~0x3ffff { return 0; }
	if is_admin != 1 { return grant & ~0x30000; }
	return grant;
}

reads nothing;
modifies nothing;
ensures (result & ~old(grant)) == 0;
ensures (result & ~0x3ffff) == 0;
ensures old(is_admin) == 1 || (result & 0x30000) == 0;
ensures (old(grant) & ~0x3ffff) == 0 || result == 0;
ensures (old(grant) & ~0x3ffff) != 0 || (result & 0xffff) == (old(grant) & 0xffff);
ensures old(is_admin) != 1 || (old(grant) & ~0x3ffff) != 0 || result == old(grant);
fn check_effective(grant, is_admin) {
	return policy_effective(grant, is_admin);
}

reads nothing;
modifies nothing;
ensures result == 0 || result == old(selection);
ensures (result & ~old(offered)) == 0;
ensures (result & ~0x3ffff) == 0;
ensures old(is_admin) == 1 || (result & 0x30000) == 0;
ensures (result != 0) == old(selection != 0 && (selection & offered) == selection && (offered & ~0x3ffff) == 0 &&
	(is_admin == 1 || !(selection & 0x30000)));
fn check_select(offered, selection, is_admin) {
	return policy_select(offered, selection, is_admin);
}

reads nothing;
modifies nothing;
ensures (!result) == old(actor > 0 && !all_users && (!specified || target == actor));
fn check_team_target(actor, specified, target, all_users) {
	return policy_team_target(actor, specified, target, all_users);
}

reads nothing;
modifies nothing;
ensures (result & ~0x30c00) == old(required & ~0x30c00 & ~spec_effective(grant, is_admin));
ensures !!(result & 0x400) == old(!team && (required & 0x400) && !(spec_effective(grant, is_admin) & 0x10400));
ensures !!(result & 0x800) == old(!team && (required & 0x800) && !(spec_effective(grant, is_admin) & 0x20800));
ensures !!(result & 0x10000) == old(((required & 0x10000) || (team && (required & 0x400))) && !(spec_effective(grant, is_admin) & 0x10000));
ensures !!(result & 0x20000) == old(((required & 0x20000) || (team && (required & 0x800))) && !(spec_effective(grant, is_admin) & 0x20000));
fn check_missing(grant, required, is_admin, team) {
	return policy_missing(grant, required, is_admin, team);
}

reads nothing;
modifies nothing;
ensures result == old(required && (required & ~spec_effective(grant, is_admin) &
	~((spec_effective(grant, is_admin) & 0x30000) >> 6)) == 0);
fn check_can(grant, required, is_admin) {
	return policy_can(grant, required, is_admin);
}

reads nothing;
modifies nothing;
ensures !result || old(primary >= 0 && primary <= 0x3ffff && (!!account != !!primary));
ensures !result || old((primary & 0xc00) == 0 && count == 1) ||
	old((primary & 0xc00) != 0 && count == 2 && (alternate & ~0x30c00) == (primary & ~0x30c00) &&
		!(alternate & 0xc00) && !!(alternate & 0x10000) == !!(primary & 0x10400) &&
		!!(alternate & 0x20000) == !!(primary & 0x20800));
fn check_registration(primary, count, alternate, account) {
	return policy_registration(primary, count, alternate, account);
}
