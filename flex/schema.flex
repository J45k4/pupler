// Table and field names match Pupler's SQLite data. Integer application IDs
// are independent of FlexDB row IDs so imports can retain gaps and large IDs.
// Decimal text is carried losslessly between JSON, forms and FlexDB.
fn pupler_schema() {
	define_table("ingredients", "id:int name:text default_unit:text? created_at:timestamp updated_at:timestamp");
	define_table("products", "id:int ingredient_id:int? name:text category:text barcode:text? default_unit:text? is_perishable:bool picture_file_id:int? created_at:timestamp updated_at:timestamp");
	define_table("product_links", "id:int product_id:int label:text url:text created_at:timestamp");

	define_table("groups", "id:int name:text created_at:timestamp updated_at:timestamp");
	define_table("receipts", "id:int group_id:int? store_name:text purchased_at:timestamp currency:text total_amount:decimal? picture_file_id:int? created_at:timestamp updated_at:timestamp");
	define_table("receipt_items", "id:int receipt_id:int product_id:int quantity:decimal unit:text unit_price:decimal? line_total:decimal? created_at:timestamp");

	define_table("inventory_containers", "id:int name:text parent_container_id:int? notes:text? created_at:timestamp updated_at:timestamp");
	define_table("inventory_items", "id:int name:text ingredient_id:int? product_id:int? receipt_item_id:int? container_id:int? quantity:decimal unit:text purchased_at:timestamp? expires_at:timestamp? consumed_at:timestamp? notes:text? created_at:timestamp updated_at:timestamp");
	define_table("inventory_item_images", "id:int inventory_item_id:int file_id:int created_at:timestamp");
	define_table("files", "id:int path:text content_type:text filename:text? size_bytes:int created_at:timestamp");

	define_table("recipes", "id:int name:text description:text? instructions:text? servings:int? is_active:bool created_at:timestamp updated_at:timestamp");
	define_table("recipe_images", "id:int recipe_id:int file_id:int created_at:timestamp");
	define_table("recipe_ingredients", "id:int recipe_id:int ingredient_id:int? product_id:int? name:text quantity:decimal unit:text is_optional:bool notes:text? created_at:timestamp");
	define_table("meal_plan_items", "id:int recipe_id:int planned_date:text meal_type:text servings:int status:text created_at:timestamp updated_at:timestamp");

	define_table("shoppinglists", "id:int name:text created_at:timestamp updated_at:timestamp");
	define_table("shopping_list_members", "shopping_list_id:int user_id:int role:text hidden:bool created_at:timestamp");
	define_table("shopping_list_items", "id:int shopping_list_id:int name:text ingredient_id:int? product_id:int? quantity:decimal unit:text removed_at:timestamp? done:bool source_recipe_id:int? notes:text? created_at:timestamp updated_at:timestamp");

	define_table("todo_lists", "id:int name:text created_at:timestamp updated_at:timestamp");
	define_table("todo_list_members", "todo_list_id:int user_id:int role:int hidden:bool created_at:timestamp");
	define_table("todos", "id:int todo_list_id:int title:text notes:text? status:int due_at:timestamp? completed_at:timestamp? created_at:timestamp updated_at:timestamp");

	define_table("users", "id:int name:text username:text? email:text? password_hash:text? is_admin:bool created_at:timestamp updated_at:timestamp");

	define_table("external_integrations", "id:int provider:int name:text status:int config_json:text credentials_encrypted_json:text created_at:timestamp updated_at:timestamp");

	define_table("oauth_clients", "id:text name:text redirect_uris:text created_at:timestamp");
	define_table("oauth_grants", "id:text client_id:text user_id:int scope:text resource:text created_at:timestamp last_used_at:timestamp? revoked_at:timestamp?");
	define_table("oauth_authorizations", "id:text client_id:text redirect_uri:text scope:text resource:text state:text challenge:text expires_at:timestamp user_id:int? session_hash:text? csrf_hash:text? code_hash:text? grant_id:text? consumed:bool");
	define_table("oauth_tokens", "hash:text grant_id:text kind:text expires_at:timestamp used_at:timestamp?");
	define_table("mcp_uploads", "id:text grant_id:text? token_hash:text filename:text content_type:text expires_at:timestamp path:text? size_bytes:int? consumed:bool");
	define_table("mcp_imports", "grant_id:text key:text payload_hash:text result_json:text");

	define_table("user_api_keys", "id:int user_id:int name:text key_hash:text prefix:text created_at:timestamp last_used_at:timestamp?");
	define_table("passkeys", "id:int user_id:int credential_id:text public_key:text counter:int transports:text? created_at:timestamp last_used_at:timestamp?");
	define_table("user_invites", "id:int user_id:int token_hash:text expires_at:timestamp created_at:timestamp");
	define_table("user_sessions", "id:int user_id:int token_hash:text expires_at:timestamp created_at:timestamp last_seen_at:timestamp? passkey_id:int?");

	define_table("clients", "id:int name:text color:text archived_at:timestamp? created_at:timestamp updated_at:timestamp");
	define_table("projects", "id:int client_id:int? name:text color:text archived_at:timestamp? created_at:timestamp updated_at:timestamp");
	define_table("time_quick_actions", "id:int user_id:int project_id:int? description:text");
	define_table("time_entries", "id:int user_id:int? project_id:int? description:text? started_at:timestamp ended_at:timestamp? created_at:timestamp updated_at:timestamp");

	define_table("import_schedules", "id:int integration_id:int type:int status:int name:text cadence:int timezone:text cursor_json:text? params_json:text next_run_at:timestamp? last_run_at:timestamp? last_job_id:int? created_at:timestamp updated_at:timestamp");
	define_table("jobs", "id:int schedule_id:int? integration_id:int? type:int status:int params_json:text cursor_json:text? total_rows:int processed_rows:int result_json:text? error_json:text? error_message:text? started_at:timestamp? finished_at:timestamp? created_at:timestamp updated_at:timestamp");
	define_table("clockify_project_links", "id:int integration_id:int project_id:int clockify_workspace_id:text clockify_project_id:text clockify_client_id:text? clockify_name:text clockify_client_name:text? last_seen_at:timestamp created_at:timestamp updated_at:timestamp");
	define_table("clockify_time_entry_links", "id:int integration_id:int time_entry_id:int clockify_workspace_id:text clockify_time_entry_id:text clockify_project_id:text? clockify_user_id:text? last_seen_at:timestamp created_at:timestamp updated_at:timestamp");

	define_table("location_points", "id:int name:text? notes:text? latitude:decimal longitude:decimal added_by:int track_id:int? sequence:int? recorded_at:timestamp? altitude:decimal? accuracy:decimal? created_at:timestamp updated_at:timestamp");
	define_table("tracks", "id:int name:text activity_type:text? notes:text? added_by:int created_at:timestamp updated_at:timestamp");
	return 1;
}
