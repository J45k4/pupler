// Test-only, offline fixture. The caller stops the server and copies its
// temporary database here. Return only kinds and deadlines, never secrets.
import "../store.flex";

fn age_rows(name, delta) {
	let result = j_array();
	let rows = scan(name);
	let i = 0;
	while i < count(rows) && !problem {
		let raw = at(rows, i);
		let row = record(name, raw);
		let expires = timestamp(field(row, "expires_at"));
		let info = j_add(result, 0, j_object());
		j_add(info, "expires", j_number(expires));
		j_add(info, "issued", boolean(m_len(field(row, "code_hash"))));
		j_add(info, "kind", j_text(field(row, "kind")));
		put(row, "expires_at", j_text(iso(expires - delta)));
		save(name, raw, row);
		i = i + 1;
	}
	return result;
}

fn main(argc, argv) {
	if argc != 2 { return 1; }
	let minutes = m_number(load64(argv + 8));
	if minutes <= 0 || minutes > 43200 { return 1; }
	if !open_store("oauth-test-copy.flexdb") || !db_start(1) { return 1; }
	let out = j_object();
	j_add(out, "authorizations", age_rows("oauth_authorizations", minutes * 60000));
	j_add(out, "tokens", age_rows("oauth_tokens", minutes * 60000));
	j_add(out, "uploads", age_rows("mcp_uploads", minutes * 60000));
	if !db_end() { return 1; }
	m_print(1, j_encode(out));
	return 0;
}
