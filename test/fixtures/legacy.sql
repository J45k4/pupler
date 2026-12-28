-- Final pre-FlexDB SQLite schema, used only for importer test data.

-- CreateTable
CREATE TABLE "ingredients" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "name" TEXT NOT NULL,
    "default_unit" TEXT,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL
);

-- CreateTable
CREATE TABLE "products" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "ingredient_id" INTEGER,
    "name" TEXT NOT NULL,
    "category" TEXT NOT NULL,
    "barcode" TEXT,
    "default_unit" TEXT,
    "is_perishable" BOOLEAN NOT NULL,
    "picture_path" TEXT,
    "picture_content_type" TEXT,
    "picture_filename" TEXT,
    "picture_uploaded_at" TEXT,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL,
    CONSTRAINT "products_ingredient_id_fkey" FOREIGN KEY ("ingredient_id") REFERENCES "ingredients" ("id") ON DELETE SET NULL ON UPDATE CASCADE
);

-- CreateTable
CREATE TABLE "product_links" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "product_id" INTEGER NOT NULL,
    "label" TEXT NOT NULL,
    "url" TEXT NOT NULL,
    "created_at" TEXT NOT NULL,
    CONSTRAINT "product_links_product_id_fkey" FOREIGN KEY ("product_id") REFERENCES "products" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
);

-- CreateTable
CREATE TABLE "receipts" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "store_name" TEXT NOT NULL,
    "purchased_at" TEXT NOT NULL,
    "currency" TEXT NOT NULL,
    "total_amount" REAL,
    "picture_path" TEXT,
    "picture_content_type" TEXT,
    "picture_filename" TEXT,
    "picture_uploaded_at" TEXT,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL
);

-- CreateTable
CREATE TABLE "receipt_items" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "receipt_id" INTEGER NOT NULL,
    "product_id" INTEGER NOT NULL,
    "quantity" REAL NOT NULL,
    "unit" TEXT NOT NULL,
    "unit_price" REAL,
    "line_total" REAL,
    "created_at" TEXT NOT NULL,
    CONSTRAINT "receipt_items_receipt_id_fkey" FOREIGN KEY ("receipt_id") REFERENCES "receipts" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT "receipt_items_product_id_fkey" FOREIGN KEY ("product_id") REFERENCES "products" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
);

-- CreateTable
CREATE TABLE "inventory_containers" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "name" TEXT NOT NULL,
    "parent_container_id" INTEGER,
    "notes" TEXT,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL,
    CONSTRAINT "inventory_containers_parent_container_id_fkey" FOREIGN KEY ("parent_container_id") REFERENCES "inventory_containers" ("id") ON DELETE SET NULL ON UPDATE CASCADE
);

-- CreateTable
CREATE TABLE "inventory_items" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "name" TEXT NOT NULL,
    "ingredient_id" INTEGER,
    "product_id" INTEGER,
    "receipt_item_id" INTEGER,
    "container_id" INTEGER,
    "quantity" REAL NOT NULL,
    "unit" TEXT NOT NULL,
    "purchased_at" TEXT,
    "expires_at" TEXT,
    "consumed_at" TEXT,
    "notes" TEXT,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL,
    CONSTRAINT "inventory_items_ingredient_id_fkey" FOREIGN KEY ("ingredient_id") REFERENCES "ingredients" ("id") ON DELETE SET NULL ON UPDATE CASCADE,
    CONSTRAINT "inventory_items_product_id_fkey" FOREIGN KEY ("product_id") REFERENCES "products" ("id") ON DELETE SET NULL ON UPDATE CASCADE,
    CONSTRAINT "inventory_items_receipt_item_id_fkey" FOREIGN KEY ("receipt_item_id") REFERENCES "receipt_items" ("id") ON DELETE SET NULL ON UPDATE CASCADE,
    CONSTRAINT "inventory_items_container_id_fkey" FOREIGN KEY ("container_id") REFERENCES "inventory_containers" ("id") ON DELETE SET NULL ON UPDATE CASCADE
);

-- CreateTable
CREATE TABLE "recipes" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "name" TEXT NOT NULL,
    "description" TEXT,
    "instructions" TEXT,
    "servings" INTEGER,
    "is_active" BOOLEAN NOT NULL,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL
);

-- CreateTable
CREATE TABLE "recipe_images" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "recipe_id" INTEGER NOT NULL,
    "path" TEXT NOT NULL,
    "content_type" TEXT NOT NULL,
    "filename" TEXT,
    "created_at" TEXT NOT NULL,
    CONSTRAINT "recipe_images_recipe_id_fkey" FOREIGN KEY ("recipe_id") REFERENCES "recipes" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
);

-- CreateTable
CREATE TABLE "recipe_ingredients" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "recipe_id" INTEGER NOT NULL,
    "ingredient_id" INTEGER,
    "product_id" INTEGER,
    "name" TEXT NOT NULL,
    "quantity" REAL NOT NULL,
    "unit" TEXT NOT NULL,
    "is_optional" BOOLEAN NOT NULL,
    "notes" TEXT,
    "created_at" TEXT NOT NULL,
    CONSTRAINT "recipe_ingredients_recipe_id_fkey" FOREIGN KEY ("recipe_id") REFERENCES "recipes" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT "recipe_ingredients_ingredient_id_fkey" FOREIGN KEY ("ingredient_id") REFERENCES "ingredients" ("id") ON DELETE SET NULL ON UPDATE CASCADE,
    CONSTRAINT "recipe_ingredients_product_id_fkey" FOREIGN KEY ("product_id") REFERENCES "products" ("id") ON DELETE SET NULL ON UPDATE CASCADE
);

-- CreateTable
CREATE TABLE "meal_plan_items" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "recipe_id" INTEGER NOT NULL,
    "planned_date" TEXT NOT NULL,
    "meal_type" TEXT NOT NULL,
    "servings" INTEGER NOT NULL,
    "status" TEXT NOT NULL,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL,
    CONSTRAINT "meal_plan_items_recipe_id_fkey" FOREIGN KEY ("recipe_id") REFERENCES "recipes" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
);

-- CreateTable
CREATE TABLE "shopping_list_items" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "name" TEXT NOT NULL,
    "ingredient_id" INTEGER,
    "product_id" INTEGER,
    "quantity" REAL NOT NULL,
    "unit" TEXT NOT NULL,
    "done" BOOLEAN NOT NULL,
    "source_recipe_id" INTEGER,
    "notes" TEXT,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL,
    CONSTRAINT "shopping_list_items_ingredient_id_fkey" FOREIGN KEY ("ingredient_id") REFERENCES "ingredients" ("id") ON DELETE SET NULL ON UPDATE CASCADE,
    CONSTRAINT "shopping_list_items_product_id_fkey" FOREIGN KEY ("product_id") REFERENCES "products" ("id") ON DELETE SET NULL ON UPDATE CASCADE,
    CONSTRAINT "shopping_list_items_source_recipe_id_fkey" FOREIGN KEY ("source_recipe_id") REFERENCES "recipes" ("id") ON DELETE SET NULL ON UPDATE CASCADE
);

-- CreateIndex
CREATE UNIQUE INDEX "products_barcode_key" ON "products"("barcode");

-- CreateIndex
CREATE INDEX "idx_products_ingredient_id" ON "products"("ingredient_id");

-- CreateIndex
CREATE INDEX "idx_product_links_product_id" ON "product_links"("product_id");

-- CreateIndex
CREATE INDEX "idx_receipt_items_receipt_id" ON "receipt_items"("receipt_id");

-- CreateIndex
CREATE INDEX "idx_receipt_items_product_id" ON "receipt_items"("product_id");

-- CreateIndex
CREATE INDEX "idx_inventory_containers_parent_id" ON "inventory_containers"("parent_container_id");

-- CreateIndex
CREATE INDEX "idx_inventory_ingredient_id" ON "inventory_items"("ingredient_id");

-- CreateIndex
CREATE INDEX "idx_inventory_product_id" ON "inventory_items"("product_id");

-- CreateIndex
CREATE INDEX "idx_inventory_container_id" ON "inventory_items"("container_id");

-- CreateIndex
CREATE INDEX "idx_recipe_images_recipe_id" ON "recipe_images"("recipe_id");

-- CreateIndex
CREATE INDEX "idx_recipe_ingredients_recipe_id" ON "recipe_ingredients"("recipe_id");

-- CreateIndex
CREATE INDEX "idx_recipe_ingredients_ingredient_id" ON "recipe_ingredients"("ingredient_id");

-- CreateIndex
CREATE INDEX "idx_recipe_ingredients_product_id" ON "recipe_ingredients"("product_id");

-- CreateIndex
CREATE INDEX "idx_meal_plan_recipe_id" ON "meal_plan_items"("recipe_id");

-- CreateIndex
CREATE INDEX "idx_shopping_list_items_ingredient_id" ON "shopping_list_items"("ingredient_id");

-- CreateIndex
CREATE INDEX "idx_shopping_list_items_product_id" ON "shopping_list_items"("product_id");


-- CreateTable
CREATE TABLE "groups" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "name" TEXT NOT NULL,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL
);

-- RedefineTables
PRAGMA defer_foreign_keys=ON;
PRAGMA foreign_keys=OFF;
CREATE TABLE "new_receipts" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "group_id" INTEGER,
    "store_name" TEXT NOT NULL,
    "purchased_at" TEXT NOT NULL,
    "currency" TEXT NOT NULL,
    "total_amount" REAL,
    "picture_path" TEXT,
    "picture_content_type" TEXT,
    "picture_filename" TEXT,
    "picture_uploaded_at" TEXT,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL,
    CONSTRAINT "receipts_group_id_fkey" FOREIGN KEY ("group_id") REFERENCES "groups" ("id") ON DELETE SET NULL ON UPDATE CASCADE
);
INSERT INTO "new_receipts" ("created_at", "currency", "id", "picture_content_type", "picture_filename", "picture_path", "picture_uploaded_at", "purchased_at", "store_name", "total_amount", "updated_at") SELECT "created_at", "currency", "id", "picture_content_type", "picture_filename", "picture_path", "picture_uploaded_at", "purchased_at", "store_name", "total_amount", "updated_at" FROM "receipts";
DROP TABLE "receipts";
ALTER TABLE "new_receipts" RENAME TO "receipts";
CREATE INDEX "idx_receipts_group_id" ON "receipts"("group_id");
PRAGMA foreign_keys=ON;
PRAGMA defer_foreign_keys=OFF;

-- CreateIndex
CREATE UNIQUE INDEX "groups_name_key" ON "groups"("name");


CREATE TABLE "files" (
	"id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
	"path" TEXT NOT NULL,
	"content_type" TEXT NOT NULL,
	"filename" TEXT,
	"size_bytes" INTEGER NOT NULL,
	"created_at" TEXT NOT NULL
);

CREATE UNIQUE INDEX "files_path_key" ON "files"("path");

CREATE TABLE "inventory_item_images" (
	"id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
	"inventory_item_id" INTEGER NOT NULL,
	"file_id" INTEGER NOT NULL,
	"created_at" TEXT NOT NULL,
	CONSTRAINT "inventory_item_images_inventory_item_id_fkey" FOREIGN KEY ("inventory_item_id") REFERENCES "inventory_items" ("id") ON DELETE CASCADE ON UPDATE CASCADE,
	CONSTRAINT "inventory_item_images_file_id_fkey" FOREIGN KEY ("file_id") REFERENCES "files" ("id") ON DELETE CASCADE ON UPDATE CASCADE
);

CREATE INDEX "idx_inventory_item_images_inventory_item_id" ON "inventory_item_images"("inventory_item_id");
CREATE INDEX "idx_inventory_item_images_file_id" ON "inventory_item_images"("file_id");

ALTER TABLE "products" ADD COLUMN "picture_file_id" INTEGER REFERENCES "files"("id") ON DELETE SET NULL ON UPDATE CASCADE;
CREATE INDEX "idx_products_picture_file_id" ON "products"("picture_file_id");

INSERT OR IGNORE INTO "files" ("path", "content_type", "filename", "size_bytes", "created_at")
SELECT
	"picture_path",
	COALESCE("picture_content_type", 'application/octet-stream'),
	"picture_filename",
	0,
	COALESCE("picture_uploaded_at", "updated_at", "created_at")
FROM "products"
WHERE "picture_path" IS NOT NULL;

UPDATE "products"
SET "picture_file_id" = (
	SELECT "files"."id"
	FROM "files"
	WHERE "files"."path" = "products"."picture_path"
)
WHERE "picture_path" IS NOT NULL;

ALTER TABLE "receipts" ADD COLUMN "picture_file_id" INTEGER REFERENCES "files"("id") ON DELETE SET NULL ON UPDATE CASCADE;
CREATE INDEX "idx_receipts_picture_file_id" ON "receipts"("picture_file_id");

INSERT OR IGNORE INTO "files" ("path", "content_type", "filename", "size_bytes", "created_at")
SELECT
	"picture_path",
	COALESCE("picture_content_type", 'application/octet-stream'),
	"picture_filename",
	0,
	COALESCE("picture_uploaded_at", "updated_at", "created_at")
FROM "receipts"
WHERE "picture_path" IS NOT NULL;

UPDATE "receipts"
SET "picture_file_id" = (
	SELECT "files"."id"
	FROM "files"
	WHERE "files"."path" = "receipts"."picture_path"
)
WHERE "picture_path" IS NOT NULL;

INSERT OR IGNORE INTO "files" ("path", "content_type", "filename", "size_bytes", "created_at")
SELECT
	"path",
	COALESCE("content_type", 'application/octet-stream'),
	"filename",
	0,
	"created_at"
FROM "recipe_images"
WHERE "path" IS NOT NULL;

CREATE TABLE "recipe_images_new" (
	"id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
	"recipe_id" INTEGER NOT NULL,
	"file_id" INTEGER NOT NULL,
	"created_at" TEXT NOT NULL,
	CONSTRAINT "recipe_images_recipe_id_fkey" FOREIGN KEY ("recipe_id") REFERENCES "recipes" ("id") ON DELETE CASCADE ON UPDATE CASCADE,
	CONSTRAINT "recipe_images_file_id_fkey" FOREIGN KEY ("file_id") REFERENCES "files" ("id") ON DELETE CASCADE ON UPDATE CASCADE
);

INSERT INTO "recipe_images_new" ("id", "recipe_id", "file_id", "created_at")
SELECT
	"recipe_images"."id",
	"recipe_images"."recipe_id",
	"files"."id",
	"recipe_images"."created_at"
FROM "recipe_images"
JOIN "files" ON "files"."path" = "recipe_images"."path";

DROP TABLE "recipe_images";
ALTER TABLE "recipe_images_new" RENAME TO "recipe_images";

CREATE INDEX "idx_recipe_images_recipe_id" ON "recipe_images"("recipe_id");
CREATE INDEX "idx_recipe_images_file_id" ON "recipe_images"("file_id");


CREATE TABLE "todos" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "title" TEXT NOT NULL,
    "notes" TEXT,
    "status" INTEGER NOT NULL DEFAULT 1,
    "due_at" TEXT,
    "completed_at" TEXT,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL
);

CREATE INDEX "idx_todos_status" ON "todos"("status");
CREATE INDEX "idx_todos_due_at" ON "todos"("due_at");


CREATE TABLE "time_projects" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "name" TEXT NOT NULL,
    "color" TEXT NOT NULL,
    "archived_at" TEXT,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL
);

CREATE TABLE "time_entries" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "project_id" INTEGER NOT NULL,
    "description" TEXT,
    "started_at" TEXT NOT NULL,
    "ended_at" TEXT,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL,
    CONSTRAINT "time_entries_project_id_fkey" FOREIGN KEY ("project_id") REFERENCES "time_projects" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
);

CREATE INDEX "idx_time_projects_name" ON "time_projects"("name");
CREATE INDEX "idx_time_projects_archived_at" ON "time_projects"("archived_at");
CREATE INDEX "idx_time_entries_project_id" ON "time_entries"("project_id");
CREATE INDEX "idx_time_entries_started_at" ON "time_entries"("started_at");
CREATE INDEX "idx_time_entries_ended_at" ON "time_entries"("ended_at");


CREATE TABLE "new_time_entries" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "project_id" INTEGER,
    "description" TEXT,
    "started_at" TEXT NOT NULL,
    "ended_at" TEXT,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL,
    CONSTRAINT "time_entries_project_id_fkey" FOREIGN KEY ("project_id") REFERENCES "time_projects" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
);

INSERT INTO "new_time_entries" ("id", "project_id", "description", "started_at", "ended_at", "created_at", "updated_at")
SELECT "id", "project_id", "description", "started_at", "ended_at", "created_at", "updated_at"
FROM "time_entries";

DROP TABLE "time_entries";
ALTER TABLE "new_time_entries" RENAME TO "time_entries";

CREATE INDEX "idx_time_entries_project_id" ON "time_entries"("project_id");
CREATE INDEX "idx_time_entries_started_at" ON "time_entries"("started_at");
CREATE INDEX "idx_time_entries_ended_at" ON "time_entries"("ended_at");


CREATE TABLE "users" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "name" TEXT NOT NULL,
    "username" TEXT,
    "email" TEXT,
    "password_hash" TEXT,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL
);

CREATE UNIQUE INDEX "users_username_key" ON "users"("username");

CREATE TABLE "user_sessions" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "user_id" INTEGER NOT NULL,
    "token_hash" TEXT NOT NULL,
    "expires_at" TEXT NOT NULL,
    "created_at" TEXT NOT NULL,
    "last_seen_at" TEXT,
    CONSTRAINT "user_sessions_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users" ("id") ON DELETE CASCADE ON UPDATE CASCADE
);

CREATE UNIQUE INDEX "user_sessions_token_hash_key" ON "user_sessions"("token_hash");
CREATE INDEX "idx_user_sessions_user_id" ON "user_sessions"("user_id");
CREATE INDEX "idx_user_sessions_expires_at" ON "user_sessions"("expires_at");

ALTER TABLE "time_entries" ADD COLUMN "user_id" INTEGER REFERENCES "users" ("id") ON DELETE SET NULL ON UPDATE CASCADE;

CREATE INDEX "idx_time_entries_user_id" ON "time_entries"("user_id");


CREATE TABLE "clients" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "name" TEXT NOT NULL,
    "color" TEXT NOT NULL,
    "archived_at" TEXT,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL
);

CREATE INDEX "idx_clients_name" ON "clients"("name");
CREATE INDEX "idx_clients_archived_at" ON "clients"("archived_at");

ALTER TABLE "time_projects" RENAME TO "projects";

DROP INDEX IF EXISTS "idx_time_projects_name";
DROP INDEX IF EXISTS "idx_time_projects_archived_at";

ALTER TABLE "projects" ADD COLUMN "client_id" INTEGER REFERENCES "clients"("id") ON DELETE SET NULL ON UPDATE CASCADE;

CREATE INDEX "idx_projects_client_id" ON "projects"("client_id");
CREATE INDEX "idx_projects_name" ON "projects"("name");
CREATE INDEX "idx_projects_archived_at" ON "projects"("archived_at");


CREATE TABLE "external_integrations" (
	"id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
	"provider" INTEGER NOT NULL,
	"name" TEXT NOT NULL,
	"status" INTEGER NOT NULL DEFAULT 1,
	"config_json" TEXT NOT NULL,
	"credentials_encrypted_json" TEXT NOT NULL,
	"created_at" TEXT NOT NULL,
	"updated_at" TEXT NOT NULL
);

CREATE UNIQUE INDEX "external_integrations_provider_name_key" ON "external_integrations"("provider", "name");
CREATE INDEX "idx_external_integrations_provider" ON "external_integrations"("provider");
CREATE INDEX "idx_external_integrations_status" ON "external_integrations"("status");

CREATE TABLE "import_schedules" (
	"id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
	"integration_id" INTEGER NOT NULL,
	"type" INTEGER NOT NULL,
	"status" INTEGER NOT NULL DEFAULT 1,
	"name" TEXT NOT NULL,
	"cadence" INTEGER NOT NULL,
	"timezone" TEXT NOT NULL,
	"cursor_json" TEXT,
	"params_json" TEXT NOT NULL,
	"next_run_at" TEXT,
	"last_run_at" TEXT,
	"last_job_id" INTEGER,
	"created_at" TEXT NOT NULL,
	"updated_at" TEXT NOT NULL,
	CONSTRAINT "import_schedules_integration_id_fkey" FOREIGN KEY ("integration_id") REFERENCES "external_integrations" ("id") ON DELETE CASCADE ON UPDATE CASCADE
);

CREATE INDEX "idx_import_schedules_integration_id" ON "import_schedules"("integration_id");
CREATE INDEX "idx_import_schedules_type_status" ON "import_schedules"("type", "status");
CREATE INDEX "idx_import_schedules_next_run_at" ON "import_schedules"("next_run_at");

CREATE TABLE "jobs" (
	"id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
	"schedule_id" INTEGER,
	"integration_id" INTEGER,
	"type" INTEGER NOT NULL,
	"status" INTEGER NOT NULL DEFAULT 1,
	"params_json" TEXT NOT NULL,
	"cursor_json" TEXT,
	"total_rows" INTEGER NOT NULL DEFAULT 0,
	"processed_rows" INTEGER NOT NULL DEFAULT 0,
	"result_json" TEXT,
	"error_json" TEXT,
	"error_message" TEXT,
	"started_at" TEXT,
	"finished_at" TEXT,
	"created_at" TEXT NOT NULL,
	"updated_at" TEXT NOT NULL,
	CONSTRAINT "jobs_schedule_id_fkey" FOREIGN KEY ("schedule_id") REFERENCES "import_schedules" ("id") ON DELETE SET NULL ON UPDATE CASCADE,
	CONSTRAINT "jobs_integration_id_fkey" FOREIGN KEY ("integration_id") REFERENCES "external_integrations" ("id") ON DELETE SET NULL ON UPDATE CASCADE
);

CREATE INDEX "idx_jobs_schedule_id" ON "jobs"("schedule_id");
CREATE INDEX "idx_jobs_integration_id" ON "jobs"("integration_id");
CREATE INDEX "idx_jobs_type_status" ON "jobs"("type", "status");
CREATE INDEX "idx_jobs_created_at" ON "jobs"("created_at");

CREATE TABLE "clockify_project_links" (
	"id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
	"integration_id" INTEGER NOT NULL,
	"project_id" INTEGER NOT NULL,
	"clockify_workspace_id" TEXT NOT NULL,
	"clockify_project_id" TEXT NOT NULL,
	"clockify_client_id" TEXT,
	"clockify_name" TEXT NOT NULL,
	"clockify_client_name" TEXT,
	"last_seen_at" TEXT NOT NULL,
	"created_at" TEXT NOT NULL,
	"updated_at" TEXT NOT NULL,
	CONSTRAINT "clockify_project_links_integration_id_fkey" FOREIGN KEY ("integration_id") REFERENCES "external_integrations" ("id") ON DELETE CASCADE ON UPDATE CASCADE,
	CONSTRAINT "clockify_project_links_project_id_fkey" FOREIGN KEY ("project_id") REFERENCES "projects" ("id") ON DELETE CASCADE ON UPDATE CASCADE
);

CREATE UNIQUE INDEX "clockify_project_links_external_key" ON "clockify_project_links"("integration_id", "clockify_workspace_id", "clockify_project_id");
CREATE UNIQUE INDEX "clockify_project_links_project_key" ON "clockify_project_links"("integration_id", "project_id");
CREATE INDEX "idx_clockify_project_links_project_id" ON "clockify_project_links"("project_id");

CREATE TABLE "clockify_time_entry_links" (
	"id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
	"integration_id" INTEGER NOT NULL,
	"time_entry_id" INTEGER NOT NULL,
	"clockify_workspace_id" TEXT NOT NULL,
	"clockify_time_entry_id" TEXT NOT NULL,
	"clockify_project_id" TEXT,
	"clockify_user_id" TEXT,
	"last_seen_at" TEXT NOT NULL,
	"created_at" TEXT NOT NULL,
	"updated_at" TEXT NOT NULL,
	CONSTRAINT "clockify_time_entry_links_integration_id_fkey" FOREIGN KEY ("integration_id") REFERENCES "external_integrations" ("id") ON DELETE CASCADE ON UPDATE CASCADE,
	CONSTRAINT "clockify_time_entry_links_time_entry_id_fkey" FOREIGN KEY ("time_entry_id") REFERENCES "time_entries" ("id") ON DELETE CASCADE ON UPDATE CASCADE
);

CREATE UNIQUE INDEX "clockify_time_entry_links_external_key" ON "clockify_time_entry_links"("integration_id", "clockify_workspace_id", "clockify_time_entry_id");
CREATE UNIQUE INDEX "clockify_time_entry_links_time_entry_key" ON "clockify_time_entry_links"("integration_id", "time_entry_id");
CREATE INDEX "idx_clockify_time_entry_links_time_entry_id" ON "clockify_time_entry_links"("time_entry_id");


ALTER TABLE "users" ADD COLUMN "is_admin" BOOLEAN NOT NULL DEFAULT false;


CREATE TABLE "user_api_keys" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "user_id" INTEGER NOT NULL,
    "name" TEXT NOT NULL,
    "key_hash" TEXT NOT NULL,
    "prefix" TEXT NOT NULL,
    "created_at" TEXT NOT NULL,
    "last_used_at" TEXT,
    CONSTRAINT "user_api_keys_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users" ("id") ON DELETE CASCADE ON UPDATE CASCADE
);
CREATE UNIQUE INDEX "user_api_keys_key_hash_key" ON "user_api_keys"("key_hash");
CREATE INDEX "idx_user_api_keys_user_id" ON "user_api_keys"("user_id");


ALTER TABLE "shopping_list_items" ADD COLUMN "removed_at" TEXT;

CREATE TABLE "shoppinglists" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "name" TEXT NOT NULL,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL
);

INSERT INTO "shoppinglists" ("id", "name", "created_at", "updated_at")
VALUES (1, 'Shopping', strftime('%Y-%m-%dT%H:%M:%fZ', 'now'), strftime('%Y-%m-%dT%H:%M:%fZ', 'now'));

CREATE TABLE "new_shopping_list_items" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "shopping_list_id" INTEGER NOT NULL DEFAULT 1,
    "name" TEXT NOT NULL,
    "ingredient_id" INTEGER,
    "product_id" INTEGER,
    "quantity" REAL NOT NULL,
    "unit" TEXT NOT NULL,
    "removed_at" TEXT,
    "done" BOOLEAN NOT NULL,
    "source_recipe_id" INTEGER,
    "notes" TEXT,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL,
    CONSTRAINT "shopping_list_items_shopping_list_id_fkey" FOREIGN KEY ("shopping_list_id") REFERENCES "shoppinglists" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT "shopping_list_items_ingredient_id_fkey" FOREIGN KEY ("ingredient_id") REFERENCES "ingredients" ("id") ON DELETE SET NULL ON UPDATE CASCADE,
    CONSTRAINT "shopping_list_items_product_id_fkey" FOREIGN KEY ("product_id") REFERENCES "products" ("id") ON DELETE SET NULL ON UPDATE CASCADE,
    CONSTRAINT "shopping_list_items_source_recipe_id_fkey" FOREIGN KEY ("source_recipe_id") REFERENCES "recipes" ("id") ON DELETE SET NULL ON UPDATE CASCADE
);

INSERT INTO "new_shopping_list_items" ("id", "shopping_list_id", "name", "ingredient_id", "product_id", "quantity", "unit", "removed_at", "done", "source_recipe_id", "notes", "created_at", "updated_at")
SELECT "id", 1, "name", "ingredient_id", "product_id", "quantity", "unit", "removed_at", "done", "source_recipe_id", "notes", "created_at", "updated_at" FROM "shopping_list_items";

DROP TABLE "shopping_list_items";
ALTER TABLE "new_shopping_list_items" RENAME TO "shopping_list_items";

CREATE INDEX "idx_shopping_list_items_shopping_list_id" ON "shopping_list_items"("shopping_list_id");
CREATE INDEX "idx_shopping_list_items_ingredient_id" ON "shopping_list_items"("ingredient_id");
CREATE INDEX "idx_shopping_list_items_product_id" ON "shopping_list_items"("product_id");

CREATE TABLE "shopping_list_members" (
    "shopping_list_id" INTEGER NOT NULL,
    "user_id" INTEGER NOT NULL,
    "role" TEXT NOT NULL CHECK ("role" IN ('viewer', 'editor')),
    "created_at" TEXT NOT NULL,
    PRIMARY KEY ("shopping_list_id", "user_id"),
    CONSTRAINT "shopping_list_members_shopping_list_id_fkey" FOREIGN KEY ("shopping_list_id") REFERENCES "shoppinglists" ("id") ON DELETE CASCADE ON UPDATE CASCADE,
    CONSTRAINT "shopping_list_members_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users" ("id") ON DELETE CASCADE ON UPDATE CASCADE
);

CREATE INDEX "idx_shopping_list_members_user_id" ON "shopping_list_members"("user_id");

INSERT INTO "shopping_list_members" ("shopping_list_id", "user_id", "role", "created_at")
SELECT 1, "id", 'editor', strftime('%Y-%m-%dT%H:%M:%fZ', 'now') FROM "users";


CREATE TABLE "oauth_clients" (
    "id" TEXT NOT NULL PRIMARY KEY, "name" TEXT NOT NULL, "redirect_uris" TEXT NOT NULL, "created_at" TEXT NOT NULL
);
CREATE TABLE "oauth_grants" (
    "id" TEXT NOT NULL PRIMARY KEY, "client_id" TEXT NOT NULL, "user_id" INTEGER NOT NULL,
    "scope" TEXT NOT NULL, "resource" TEXT NOT NULL, "created_at" TEXT NOT NULL, "last_used_at" TEXT, "revoked_at" TEXT,
    FOREIGN KEY ("client_id") REFERENCES "oauth_clients"("id") ON DELETE CASCADE ON UPDATE CASCADE,
    FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE ON UPDATE CASCADE
);
CREATE INDEX "oauth_grants_user_id_idx" ON "oauth_grants"("user_id");
CREATE TABLE "oauth_authorizations" (
    "id" TEXT NOT NULL PRIMARY KEY, "client_id" TEXT NOT NULL, "redirect_uri" TEXT NOT NULL,
    "scope" TEXT NOT NULL, "resource" TEXT NOT NULL, "state" TEXT NOT NULL, "challenge" TEXT NOT NULL,
    "expires_at" TEXT NOT NULL, "user_id" INTEGER, "session_hash" TEXT, "csrf_hash" TEXT,
    "code_hash" TEXT, "grant_id" TEXT, "consumed" BOOLEAN NOT NULL DEFAULT false
);
CREATE UNIQUE INDEX "oauth_authorizations_code_hash_key" ON "oauth_authorizations"("code_hash");
CREATE INDEX "oauth_authorizations_expires_at_idx" ON "oauth_authorizations"("expires_at");
CREATE TABLE "oauth_tokens" (
    "hash" TEXT NOT NULL PRIMARY KEY, "grant_id" TEXT NOT NULL, "kind" TEXT NOT NULL, "expires_at" TEXT NOT NULL, "used_at" TEXT,
    FOREIGN KEY ("grant_id") REFERENCES "oauth_grants"("id") ON DELETE CASCADE ON UPDATE CASCADE
);
CREATE INDEX "oauth_tokens_grant_id_idx" ON "oauth_tokens"("grant_id");
CREATE TABLE "mcp_uploads" (
    "id" TEXT NOT NULL PRIMARY KEY, "grant_id" TEXT, "token_hash" TEXT NOT NULL,
    "filename" TEXT NOT NULL, "content_type" TEXT NOT NULL, "expires_at" TEXT NOT NULL,
    "path" TEXT, "size_bytes" INTEGER, "consumed" BOOLEAN NOT NULL DEFAULT false,
    FOREIGN KEY ("grant_id") REFERENCES "oauth_grants"("id") ON DELETE SET NULL ON UPDATE CASCADE
);
CREATE UNIQUE INDEX "mcp_uploads_token_hash_key" ON "mcp_uploads"("token_hash");
CREATE INDEX "mcp_uploads_expires_at_idx" ON "mcp_uploads"("expires_at");
CREATE TABLE "mcp_imports" (
    "grant_id" TEXT NOT NULL, "key" TEXT NOT NULL, "payload_hash" TEXT NOT NULL, "result_json" TEXT NOT NULL,
    PRIMARY KEY ("grant_id", "key"),
    FOREIGN KEY ("grant_id") REFERENCES "oauth_grants"("id") ON DELETE CASCADE ON UPDATE CASCADE
);


CREATE TABLE "passkeys" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "user_id" INTEGER NOT NULL,
    "credential_id" TEXT NOT NULL,
    "public_key" TEXT NOT NULL,
    "counter" INTEGER NOT NULL DEFAULT 0,
    "transports" TEXT,
    "created_at" TEXT NOT NULL,
    "last_used_at" TEXT,
    CONSTRAINT "passkeys_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users" ("id") ON DELETE CASCADE ON UPDATE CASCADE
);
CREATE UNIQUE INDEX "passkeys_credential_id_key" ON "passkeys"("credential_id");
CREATE INDEX "idx_passkeys_user_id" ON "passkeys"("user_id");
CREATE TABLE "user_invites" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "user_id" INTEGER NOT NULL,
    "token_hash" TEXT NOT NULL,
    "expires_at" TEXT NOT NULL,
    "created_at" TEXT NOT NULL,
    CONSTRAINT "user_invites_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users" ("id") ON DELETE CASCADE ON UPDATE CASCADE
);
CREATE UNIQUE INDEX "user_invites_token_hash_key" ON "user_invites"("token_hash");
CREATE INDEX "idx_user_invites_user_id" ON "user_invites"("user_id");
ALTER TABLE "user_sessions" ADD COLUMN "passkey_id" INTEGER REFERENCES "passkeys" ("id") ON DELETE CASCADE ON UPDATE CASCADE;
CREATE INDEX "idx_user_sessions_passkey_id" ON "user_sessions"("passkey_id");


CREATE TABLE "tracks" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "name" TEXT NOT NULL,
    "activity_type" TEXT,
    "notes" TEXT,
    "added_by" INTEGER NOT NULL,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL,
    FOREIGN KEY ("added_by") REFERENCES "users"("id") ON DELETE RESTRICT ON UPDATE CASCADE
);
CREATE INDEX "idx_tracks_added_by" ON "tracks"("added_by");
CREATE TABLE "location_points" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "name" TEXT,
    "notes" TEXT,
    "latitude" REAL NOT NULL CHECK ("latitude" BETWEEN -90 AND 90),
    "longitude" REAL NOT NULL CHECK ("longitude" BETWEEN -180 AND 180),
    "added_by" INTEGER NOT NULL,
    "track_id" INTEGER,
    "sequence" INTEGER CHECK ("sequence" IS NULL OR "sequence" >= 0),
    "recorded_at" TEXT,
    "altitude" REAL,
    "accuracy" REAL CHECK ("accuracy" IS NULL OR "accuracy" >= 0),
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL,
    CHECK ("track_id" IS NULL OR "sequence" IS NOT NULL),
    FOREIGN KEY ("added_by") REFERENCES "users"("id") ON DELETE RESTRICT ON UPDATE CASCADE,
    FOREIGN KEY ("track_id") REFERENCES "tracks"("id") ON DELETE SET NULL ON UPDATE CASCADE
);
CREATE INDEX "idx_location_points_added_by" ON "location_points"("added_by");
CREATE UNIQUE INDEX "location_points_track_sequence_key" ON "location_points"("track_id", "sequence");


ALTER TABLE "shopping_list_members" ADD COLUMN "hidden" BOOLEAN NOT NULL DEFAULT false;


CREATE TABLE "todo_lists" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "name" TEXT NOT NULL,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL
);

INSERT INTO "todo_lists" ("id", "name", "created_at", "updated_at")
VALUES (1, 'General', strftime('%Y-%m-%dT%H:%M:%fZ', 'now'), strftime('%Y-%m-%dT%H:%M:%fZ', 'now'));

CREATE TABLE "todo_list_members" (
    "todo_list_id" INTEGER NOT NULL,
    "user_id" INTEGER NOT NULL,
    "role" INTEGER NOT NULL CHECK (typeof("role") = 'integer' AND "role" IN (1, 2)),
    "hidden" BOOLEAN NOT NULL DEFAULT false,
    "created_at" TEXT NOT NULL,
    PRIMARY KEY ("todo_list_id", "user_id"),
    CONSTRAINT "todo_list_members_todo_list_id_fkey" FOREIGN KEY ("todo_list_id") REFERENCES "todo_lists" ("id") ON DELETE CASCADE ON UPDATE CASCADE,
    CONSTRAINT "todo_list_members_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users" ("id") ON DELETE CASCADE ON UPDATE CASCADE
);

CREATE INDEX "idx_todo_list_members_user_id" ON "todo_list_members"("user_id");

INSERT INTO "todo_list_members" ("todo_list_id", "user_id", "role", "created_at")
SELECT 1, "id", 2, strftime('%Y-%m-%dT%H:%M:%fZ', 'now') FROM "users";

CREATE TABLE "new_todos" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "todo_list_id" INTEGER NOT NULL DEFAULT 1,
    "title" TEXT NOT NULL,
    "notes" TEXT,
    "status" INTEGER NOT NULL DEFAULT 1,
    "due_at" TEXT,
    "completed_at" TEXT,
    "created_at" TEXT NOT NULL,
    "updated_at" TEXT NOT NULL,
    CONSTRAINT "todos_todo_list_id_fkey" FOREIGN KEY ("todo_list_id") REFERENCES "todo_lists" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
);

INSERT INTO "new_todos" ("id", "todo_list_id", "title", "notes", "status", "due_at", "completed_at", "created_at", "updated_at")
SELECT "id", 1, "title", "notes", "status", "due_at", "completed_at", "created_at", "updated_at" FROM "todos";

DROP TABLE "todos";
ALTER TABLE "new_todos" RENAME TO "todos";
CREATE INDEX "idx_todos_todo_list_id" ON "todos"("todo_list_id");
CREATE INDEX "idx_todos_status" ON "todos"("status");
CREATE INDEX "idx_todos_due_at" ON "todos"("due_at");


CREATE TABLE "time_quick_actions" (
    "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
    "user_id" INTEGER NOT NULL,
    "project_id" INTEGER,
    "description" TEXT NOT NULL,
    CONSTRAINT "time_quick_actions_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users" ("id") ON DELETE CASCADE ON UPDATE CASCADE,
    CONSTRAINT "time_quick_actions_project_id_fkey" FOREIGN KEY ("project_id") REFERENCES "projects" ("id") ON DELETE CASCADE ON UPDATE CASCADE
);

CREATE UNIQUE INDEX "time_quick_actions_user_project_description_key" ON "time_quick_actions" ("user_id", COALESCE("project_id", 0), "description");
CREATE INDEX "idx_time_quick_actions_project_id" ON "time_quick_actions" ("project_id");
