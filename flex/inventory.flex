import "offline.flex";

// Build the hierarchy once. Fold counts from leaves up so even a deeply
// nested imported tree never consumes the call stack. The child and item
// arrays hold private row handles, never serialized by the API.
fn inventory_branch(index, id) {
	let branch = group_by(index, m_int(id));
	if !first(branch) {
		j_add(branch, "id", j_number(id));
		j_add(branch, "children", j_array());
		j_add(branch, "items", j_array());
		j_add(branch, "waiting", j_number(0));
		j_add(branch, "direct_count", j_number(0));
		j_add(branch, "item_count", j_number(0));
	}
	return branch;
}

fn inventory_mode() {
	let mode = web_get("mode");
	if !m_len(mode) { return "active"; }
	if !contains_word("active consumed all", mode) { return field_error("mode"); }
	return mode;
}

fn inventory_tree() {
	let mode = inventory_mode();
	let query = trim(web_get("q"));
	if !mode { return 0; }
	if utf8_length(query) > 200 { return field_error("q"); }
	let containers = sort_rows(select_rows("inventory_containers", 0), 1, 0, 1);
	let n = size_of(containers);
	let order = j_array();
	let index = buckets(order, n + 1);
	let root = inventory_branch(index, 0);
	let i = 0;
	while i < n && !problem {
		let raw = item_at(containers, i);
		let branch = inventory_branch(index, word(raw, 0));
		j_add(branch, "name", j_text(word(raw, 1)));
		j_add(branch, "parent_container_id", nullable_id(word(raw, 2)));
		j_add(branch, "notes", maybe_text(word(raw, 3)));
		i = i + 1;
	}
	let queue = j_array();
	let branch = next(root);
	while branch && !problem {
		let parent = group_by(index, m_int(j_integer(branch, "parent_container_id")));
		if !first(parent) { return fail(409, "Inventory has a missing parent container."); }
		j_add(j_get(parent, "children"), 0, j_new(7, branch));
		add_total(parent, "waiting", 1);
		branch = next(branch);
	}
	let items = sort_rows(select_rows("inventory_items", 0), 1, 0, 1);
	i = 0;
	while i < size_of(items) && !problem {
		let raw = item_at(items, i);
		let used = !!word(raw, 10);
		if (m_eq(mode, "all") || used == m_eq(mode, "consumed")) && (!m_len(query) || text_matches(word(raw, 1), query, 1)) {
			let parent = group_by(index, m_int(word(raw, 5)));
			if !first(parent) { return fail(409, "Inventory has an item with a missing container."); }
			j_add(j_get(parent, "items"), 0, j_new(7, raw));
			add_total(parent, "direct_count", 1);
			add_total(parent, "item_count", 1);
		}
		i = i + 1;
	}
	branch = next(root);
	while branch {
		if !j_integer(branch, "waiting") { j_add(queue, 0, j_new(7, branch)); }
		branch = next(branch);
	}
	let step = first(queue);
	let processed = 0;
	while step && !problem {
		branch = j_value(step);
		let parent = group_by(index, m_int(j_integer(branch, "parent_container_id")));
		add_total(parent, "item_count", j_integer(branch, "item_count"));
		if !add_total(parent, "waiting", -1) && parent != root { j_add(queue, 0, j_new(7, parent)); }
		processed = processed + 1;
		step = next(step);
	}
	if processed != n { return fail(409, "Inventory contains a container cycle."); }
	if problem { return 0; }
	return root;
}

fn inventory_summary() {
	if !check_params("view mode q") { return 0; }
	let root = inventory_tree();
	if !root { return 0; }
	let result = j_object();
	j_add(result, "mode", j_text(inventory_mode()));
	j_add(result, "item_count", j_number(j_integer(root, "item_count")));
	j_add(result, "unassigned_count", j_number(j_integer(root, "direct_count")));
	let containers = j_add(result, "containers", j_array());
	let branch = next(root);
	while branch {
		j_add(containers, 0, project_fields(branch, "id name parent_container_id direct_count item_count"));
		branch = next(branch);
	}
	return result;
}
