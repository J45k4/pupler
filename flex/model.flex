import "core.flex";
import "schema.flex";

// Both native executables use this manifest. Parsing it requires no database.
global tables = 0;
global definitions = 0;
// Explicit REST allowlist. Only these fields may be supplied by a client.
// Ownership, timestamps, password hashes, files and jobs are managed separately.
global resources = 0;
global routes = 0;

fn columns(name) { return j_get(tables, name); }
fn optional(type) { return m_len(type) && load8(type + m_len(type) - 1) == 63; }
fn is_int(type) { return starts(type, "int") || starts(type, "bool"); }

fn define_table(name, definition) {
	j_add(definitions, name, j_text(definition));
	let fields = j_add(tables, name, j_object());
	let entry = first(split(definition, 32));
	while entry {
		let pair = first(split(j_value(entry), 58));
		let column = j_value(pair);
		let type = j_value(next(pair));
		j_add(fields, column, j_text(type));
		entry = next(entry);
	}
	return fields;
}

fn init_manifest() {
	tables = j_object();
	definitions = j_object();
	return pupler_schema();
}

fn resource_feature(name) {
	if contains_word("clients projects", name) { return name; }
	if contains_word("time_entries time_quick_actions", name) { return "time"; }
	if contains_word("shoppinglists shopping_list_items", name) { return "shopping_lists"; }
	if contains_word("todo_lists todos", name) { return "todos"; }
	if contains_word("ingredients products product_links", name) { return "products"; }
	if contains_word("groups receipts receipt_items", name) { return "receipts"; }
	if contains_word("inventory_containers inventory_items", name) { return "inventory"; }
	if contains_word("recipes recipe_ingredients meal_plan_items", name) { return "recipes"; }
	if contains_word("location_points tracks", name) { return "locations"; }
	return 0;
}

fn resource(name, path, guard, title, singular, writable) {
	let entry = j_add(resources, name, j_object());
	j_add(routes, path, j_text(name));
	j_add(entry, "path", j_text(path));
	j_add(entry, "guard", j_text(guard));
	if m_eq(guard, "login") {
		let feature = resource_feature(name);
		m_assert(feature, m_cat("Missing access rules for ", name));
		j_add(entry, "read", j_text(m_cat(feature, ":read")));
		j_add(entry, "write", j_text(m_cat(feature, ":write")));
	} else {
		j_add(entry, "read", j_text(""));
		j_add(entry, "write", j_text(""));
	}
	j_add(entry, "title", j_text(title));
	j_add(entry, "singular", j_text(singular));
	j_add(entry, "writable", j_text(writable));
	return entry;
}

fn init_resources() {
	resources = j_object();
	routes = j_object();
	resource("clients", "clients", "login", "Clients", "client", "name color archived_at");
	resource("projects", "projects", "login", "Projects", "project", "name client_id color archived_at");
	resource("time_entries", "time-entries", "login", "Time entries", "entry", "description project_id started_at ended_at user_id");
	resource("shoppinglists", "shopping-lists", "login", "Shopping lists", "list", "name hidden");
	resource("shopping_list_items", "shopping-list-items", "login", "Shopping items", "item", "name shopping_list_id quantity unit done removed notes product_id ingredient_id source_recipe_id");
	resource("todo_lists", "todo-lists", "login", "Todo lists", "list", "name hidden");
	resource("todos", "todos", "login", "Todos", "task", "title todo_list_id notes due_at status completed_at");
	resource("ingredients", "ingredients", "login", "Ingredients", "ingredient", "name default_unit");
	resource("products", "products", "login", "Products", "product", "name category barcode default_unit ingredient_id is_perishable");
	resource("product_links", "product-links", "login", "Product links", "link", "product_id label url");
	resource("groups", "groups", "login", "Receipt groups", "group", "name");
	resource("receipts", "receipts", "login", "Receipts", "receipt", "store_name purchased_at currency total_amount group_id");
	resource("receipt_items", "receipt-items", "login", "Receipt items", "line", "receipt_id product_id quantity unit unit_price line_total");
	resource("inventory_containers", "inventory-containers", "login", "Containers", "container", "name parent_container_id notes");
	resource("inventory_items", "inventory-items", "login", "Inventory", "item", "name quantity unit container_id product_id ingredient_id receipt_item_id purchased_at expires_at consumed_at notes");
	resource("recipes", "recipes", "login", "Recipes", "recipe", "name description servings instructions is_active");
	resource("recipe_ingredients", "recipe-ingredients", "login", "Recipe ingredients", "ingredient", "recipe_id name product_id ingredient_id quantity unit notes is_optional");
	resource("meal_plan_items", "meal-plan-items", "login", "Meal plan", "meal", "recipe_id planned_date meal_type servings status");
	resource("location_points", "location-points", "login", "Locations", "place", "name latitude longitude track_id sequence recorded_at altitude accuracy notes");
	j_add(routes, "locations", j_text("location_points"));
	resource("tracks", "tracks", "login", "Tracks", "track", "name activity_type notes");
	resource("users", "users", "admin-browser", "Users", "user", "name username email password is_admin");
	resource("external_integrations", "external-integrations", "admin-browser", "Integrations", "integration", "name status");
	resource("import_schedules", "import-schedules", "admin-browser", "Import schedules", "schedule", "name status");
	resource("jobs", "jobs", "admin-browser", "Jobs", "job", "");
	return 1;
}

fn resource_info(name, prop) { return j_string(j_get(resources, name), prop); }
fn route(name) { return m_cat("/", resource_info(name, "path")); }
// These user-entered inventory dates round-trip with the supplied offset.
// Compare the instants when filtering or sorting across time zones.
fn inventory_date(name, col) {
	return m_eq(name, "inventory_items") && contains_word("purchased_at expires_at consumed_at", col);
}
fn detail_route(name, id) { return m_cat(route(name), m_cat("/", m_int(id))); }

fn type_for(name, col) {
	if m_eq(col, "password") { return "text"; }
	if m_eq(col, "removed") || m_eq(col, "hidden") { return "bool"; }
	return j_string(columns(name), col);
}

fn reference(column) {
	if m_eq(column, "ingredient_id") { return "ingredients"; }
	if m_eq(column, "product_id") { return "products"; }
	if m_eq(column, "group_id") { return "groups"; }
	if m_eq(column, "receipt_id") { return "receipts"; }
	if m_eq(column, "receipt_item_id") { return "receipt_items"; }
	if m_eq(column, "container_id") || m_eq(column, "parent_container_id") { return "inventory_containers"; }
	if m_eq(column, "recipe_id") || m_eq(column, "source_recipe_id") { return "recipes"; }
	if m_eq(column, "client_id") { return "clients"; }
	if m_eq(column, "project_id") { return "projects"; }
	if m_eq(column, "user_id") || m_eq(column, "added_by") { return "users"; }
	if m_eq(column, "track_id") { return "tracks"; }
	if m_eq(column, "shopping_list_id") { return "shoppinglists"; }
	if m_eq(column, "todo_list_id") { return "todo_lists"; }
	if m_eq(column, "integration_id") { return "external_integrations"; }
	if m_eq(column, "schedule_id") { return "import_schedules"; }
	return 0;
}

fn is_list(name) { return m_eq(name, "shoppinglists") || m_eq(name, "todo_lists"); }
fn is_list_item(name) { return m_eq(name, "shopping_list_items") || m_eq(name, "todos"); }
fn shopping(name) { return m_eq(name, "shoppinglists") || m_eq(name, "shopping_list_items"); }
fn list_table(name) { if shopping(name) { return "shoppinglists"; } return "todo_lists"; }
fn item_table(name) { if shopping(name) { return "shopping_list_items"; } return "todos"; }
fn member_table(name) { if shopping(name) { return "shopping_list_members"; } return "todo_list_members"; }
fn list_key(name) { if shopping(name) { return "shopping_list_id"; } return "todo_list_id"; }
