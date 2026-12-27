import "core.flex";
import "policy.flex";
import "mcp/scopes.flex";

// Keep names on the wire and in FlexDB. Convert exact, space-separated
// words to the policy's bit set at the request boundary.
global scope_index = 0;
fn oauth_scopes() { return "receipts:read receipts:write products:read products:write inventory:read inventory:write shopping_lists:read shopping_lists:write todos:read todos:write time:read time:write projects:read projects:write clients:read clients:write time:read_all time:write_all"; }
fn scope_bit(name) { return j_integer(scope_index, name); }

fn init_scopes() {
	scope_index = mcp_scope_index(oauth_scopes());
	m_assert(scope_index && j_count(scope_index) == 18 && scope_bit("time:read") == 0x400 && scope_bit("time:write") == 0x800 &&
		scope_bit("time:read_all") == 0x10000 && scope_bit("time:write_all") == 0x20000, "OAuth scopes disagree with policy");
	return 1;
}

fn scope_mask(text) { return mcp_scope_mask(scope_index, text); }
fn scope_names(text, bits) { return mcp_scope_names(scope_index, text, bits); }

fn effective_scopes(scopes, is_admin) {
	return scope_names(scopes, policy_effective(scope_mask(scopes), is_admin));
}
